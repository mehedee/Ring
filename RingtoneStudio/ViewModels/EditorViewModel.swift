import AppKit
import Observation

/// What the listener hears. Both play only the selected clip.
enum PreviewMode: String, CaseIterable, Identifiable {
    case processed, original
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum PlaybackState: Equatable { case stopped, playing, paused }

enum InspectorTab: String, CaseIterable, Identifiable {
    case sound, details
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

struct AlertItem: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

/// UI state for the single editing window. All mutation happens on the main actor;
/// decoding, waveform generation, processing, analysis and encoding run in background tasks.
@MainActor
@Observable
final class EditorViewModel {
    // MARK: Dependencies
    @ObservationIgnored let preferences: PreferencesStore
    @ObservationIgnored private let importer: any AudioImporting
    @ObservationIgnored private let waveforms: any WaveformProviding
    @ObservationIgnored private let processor: any AudioProcessing
    @ObservationIgnored private let analyzer: any AudioAnalyzing
    @ObservationIgnored let encoder: any AudioEncoding
    @ObservationIgnored let exporter: any RingtoneExporting
    @ObservationIgnored private let playback: any AudioPlaying

    // MARK: Document
    private(set) var source: AudioSourceInfo?
    private(set) var waveform: WaveformData?
    private(set) var waveformProgress: Double = 0
    private(set) var isImporting = false
    private(set) var clipSuggestions: [ClipSuggestion]?
    private(set) var clipRequest = ClipRequest()
    private(set) var suggestionFailure: String?
    private(set) var isFindingSuggestions = false
    @ObservationIgnored private var songAnalysis: SongAnalysis?
    @ObservationIgnored private var suggestionTask: Task<Void, Never>?
    var alert: AlertItem?

    private(set) var rules: SelectionRules?
    private(set) var selection = RingtoneSelection(start: 0, end: 0)
    var fades = FadeSettings() { didSet { if fades != oldValue { invalidateRender() } } }
    var processing = ProcessingSettings() { didSet { if processing != oldValue { invalidateRender() } } }
    var encoding = EncodingSettings()

    // MARK: Waveform view
    private(set) var framesPerPoint: Double = 1
    private(set) var visibleStart: Double = 0
    private(set) var viewWidth: Double = 0
    private(set) var rawWindow: RawSampleWindow?
    /// Changes when the view should glide to the clip instead of jumping.
    private(set) var framingID = 0
    @ObservationIgnored private var isClipFramed = false
    static let minimumFramesPerPoint = 1.0 / 16

    // MARK: Playback
    private(set) var playheadFrame: Int64 = 0
    private(set) var playbackState: PlaybackState = .stopped
    var loopSelection = false
    var previewMode: PreviewMode = .processed { didSet { if previewMode != oldValue { switchPreview() } } }
    var volume: Double = 0.8 { didSet { playback.volume = Float(volume) } }
    var nudgeStep: NudgeStep = .hundredMilliseconds
    private(set) var isPreparingPreview = false
    /// The settings behind the processed audio that is playing, so a change is heard without pressing Play again.
    @ObservationIgnored private var playingSettings: RenderSettings?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var playheadTask: Task<Void, Never>?

    // MARK: Processing / analysis
    private(set) var processedResult: ProcessingResult?
    private(set) var isRendering = false
    private(set) var originalMetrics: AudioMetrics?
    private(set) var processedMetrics: AudioMetrics?
    private(set) var isAnalyzing = false
    @ObservationIgnored private var decodedSelection: (RingtoneSelection, PCMAudio)?
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var downloadedDirectory: URL?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var rawTask: Task<Void, Never>?

    // MARK: Chrome
    var showInspector = false
    var inspectorTab: InspectorTab = .sound
    var isExportPresented = false

    init(preferences: PreferencesStore,
         importer: any AudioImporting = AudioImportService(),
         waveforms: any WaveformProviding = WaveformService(),
         processor: any AudioProcessing = AudioProcessingService(),
         analyzer: any AudioAnalyzing = AudioAnalysisService(),
         encoder: any AudioEncoding = AudioEncodingService(),
         exporter: any RingtoneExporting = RingtoneExportService(),
         playback: (any AudioPlaying)? = nil) {
        self.preferences = preferences
        self.importer = importer
        self.waveforms = waveforms
        self.processor = processor
        self.analyzer = analyzer
        self.encoder = encoder
        self.exporter = exporter
        self.playback = playback ?? AudioPlaybackService()
        applyDefaultsFromPreferences()
        self.playback.volume = Float(volume)
        self.playback.onFinished = { [weak self] in self?.playbackFinished() }
    }

    var hasDocument: Bool { source != nil }
    var sampleRate: Double { source?.sampleRate ?? 44100 }
    var totalFrames: Int64 { source?.frameCount ?? 0 }

    // MARK: - Import

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose an audio file (MP3, WAV, M4A, AAC, ALAC, FLAC or AIFF)."
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        loadTask?.cancel()
        stop()
        loadTask = Task { await load(url, suggestClipsOnImport: true) }
    }

    /// Pass ownership of a freshly downloaded source to the normal import path.
    func openDownloaded(_ url: URL, directory: URL) {
        loadTask?.cancel()
        loadTask = Task { await load(url, managedDirectory: directory, suggestClipsOnImport: true) }
    }

    func load(_ url: URL, managedDirectory: URL? = nil, suggestClipsOnImport: Bool = false) async {
        var adopted = false
        isImporting = true
        defer {
            isImporting = false
            if !adopted, let managedDirectory { YouTubeImportService.releaseDownload(managedDirectory) }
        }
        do {
            let info = try await importer.importAudio(at: url)
            try Task.checkCancellation()
            install(info)
            removeDownloadedSource()
            downloadedDirectory = managedDirectory
            adopted = true
            if managedDirectory == nil { preferences.addRecent(url) }
            if suggestClipsOnImport, preferences.suggestClips { findClipSuggestions(selectBest: preferences.startOnBestPick) }
            waveformProgress = 0
            let data = try await waveforms.waveform(for: url) { [weak self] fraction in
                Task { @MainActor in self?.waveformProgress = fraction }
            }
            try Task.checkCancellation()
            guard source?.url == url else { return }
            waveform = data
            waveformProgress = 1
        } catch is CancellationError {
            return
        } catch {
            alert = AlertItem(title: "Couldn’t Open Audio", message: error.localizedDescription)
        }
    }

    /// Resets all per-document state for a newly imported file and releases the previous one.
    private func install(_ info: AudioSourceInfo) {
        stop()
        resetClipSuggestions()
        renderTask?.cancel()
        analysisTask?.cancel()
        rawTask?.cancel()
        decodedSelection = nil
        processedResult = nil
        originalMetrics = nil
        processedMetrics = nil
        rawWindow = nil
        waveform = nil
        source = info
        let rules = SelectionRules(sampleRate: info.sampleRate, totalFrames: info.frameCount)
        self.rules = rules
        selection = rules.defaultSelection(preferredDuration: preferences.defaultDuration)
        playheadFrame = selection.start
        applyDefaultsFromPreferences()
        showInspector = preferences.showInspectorOnOpen
        fitToWindow()
        invalidateRender()
    }

    private func applyDefaultsFromPreferences() {
        fades = preferences.defaultFades
        processing = .preset(preferences.processingPreset)
        encoding = preferences.defaultEncoding
    }

    func closeDocument() {
        stop()
        resetClipSuggestions()
        loadTask?.cancel()
        renderTask?.cancel()
        analysisTask?.cancel()
        source = nil
        removeDownloadedSource()
        waveform = nil
        rules = nil
        decodedSelection = nil
        processedResult = nil
        originalMetrics = nil
        processedMetrics = nil
        rawWindow = nil
    }

    private func removeDownloadedSource() {
        if let downloadedDirectory {
            YouTubeImportService.releaseDownload(downloadedDirectory)
            self.downloadedDirectory = nil
        }
    }

    /// Measures the song once, then answers the request from those measurements.
    /// The clip is only changed when it is still the untouched starting one, or when the listener asked for another.
    func findClipSuggestions(_ request: ClipRequest = ClipRequest(), selectBest: Bool = false) {
        findClipSuggestions(selectBest: selectBest) { request }
    }

    /// Finds clips from a description such as "something calmer, about 15 seconds".
    func findClipSuggestions(describedAs text: String) {
        findClipSuggestions(selectBest: true) { await ClipSuggestionService().interpret(text) }
    }

    private func findClipSuggestions(selectBest: Bool, request: @escaping @Sendable () async -> ClipRequest) {
        guard let source, let rules else { return }
        suggestionTask?.cancel()
        let untouched = selection
        isFindingSuggestions = true
        suggestionFailure = nil
        suggestionTask = Task { [weak self, songAnalysis, length = preferences.defaultDuration] in
            do {
                let service = ClipSuggestionService()
                let request = await request()
                let analysis = if let songAnalysis { songAnalysis } else { try await service.analyze(source) }
                let clips = try await service.clips(for: request, in: analysis, source: source, rules: rules, defaultLength: length)
                try Task.checkCancellation()
                guard let self else { return }
                self.songAnalysis = analysis
                self.clipRequest = request
                self.clipSuggestions = clips
                if selectBest, self.selection == untouched, !self.isPlaying, let best = clips.first { self.select(best) }
            } catch {
                guard !Task.isCancelled else { return }
                self?.suggestionFailure = error.localizedDescription
            }
            self?.isFindingSuggestions = false
            self?.suggestionTask = nil
        }
    }

    private func resetClipSuggestions() {
        suggestionTask?.cancel()
        suggestionTask = nil
        songAnalysis = nil
        clipRequest = ClipRequest()
        clipSuggestions = nil
        suggestionFailure = nil
        isFindingSuggestions = false
    }

    // MARK: - Selection

    func playSuggestedClip(_ clip: ClipSuggestion) {
        guard select(clip) else { return }
        playSelection()
    }

    @discardableResult
    private func select(_ clip: ClipSuggestion) -> Bool {
        guard rules?.isValid(clip.selection) == true else { return false }
        stop()
        updateSelection(clip.selection)
        playheadFrame = clip.selection.start
        frameSelection()
        return true
    }

    func setSelectionStart(_ frame: Int64) {
        guard let rules else { return }
        updateSelection(rules.settingStart(frame, in: selection))
    }

    func setSelectionEnd(_ frame: Int64) {
        guard let rules else { return }
        updateSelection(rules.settingEnd(frame, in: selection))
    }

    func setSelectionLength(_ frames: Int64) {
        guard let rules else { return }
        updateSelection(rules.settingLength(frames, in: selection))
    }

    func moveSelection(toStart frame: Int64) {
        guard let rules else { return }
        updateSelection(rules.moving(selection, toStart: frame))
    }

    func selectSpan(_ a: Int64, _ b: Int64) {
        guard let rules else { return }
        updateSelection(rules.spanning(a, b))
    }

    func nudgeStart(by direction: Int64) {
        setSelectionStart(selection.start + direction * stepFrames)
    }

    func nudgeEnd(by direction: Int64) {
        setSelectionEnd(selection.end + direction * stepFrames)
    }

    func nudgeLength(by direction: Int64) {
        setSelectionLength(selection.length + direction * stepFrames)
    }

    var stepFrames: Int64 { TimeCode.frames(fromMilliseconds: nudgeStep.milliseconds, sampleRate: sampleRate) }

    func setStartAtPlayhead() { setSelectionStart(playheadFrame) }
    func setEndAtPlayhead() { setSelectionEnd(playheadFrame) }

    /// Applies a millisecond value typed into a time field. Returns `false` if it was rejected outright.
    @discardableResult
    func applyTypedTime(_ text: String, field: TimeField) -> Bool {
        guard let ms = TimeCode.parseMilliseconds(text) else { return false }
        let frames = TimeCode.frames(fromMilliseconds: ms, sampleRate: sampleRate)
        switch field {
        case .start: setSelectionStart(frames)
        case .end: setSelectionEnd(frames)
        case .duration: setSelectionLength(frames)
        }
        return true
    }

    private func updateSelection(_ new: RingtoneSelection) {
        guard new != selection else { return }
        selection = new
        // Audio that is playing keeps its place. Otherwise Play starts at the beginning of the new clip.
        if !isPlaying {
            stop()
            playheadFrame = new.start
        }
        invalidateRender()
    }

    // MARK: - Fades / processing

    func applyPreset(_ preset: ProcessingPreset) {
        var next = ProcessingSettings.preset(preset)
        if preset == .custom {
            // Custom starts from the current settings so tweaks are not lost.
            next = processing
            next.preset = .custom
        }
        processing = next
    }

    /// Any manual edit of a processing parameter turns the preset into Custom,
    /// so Original Fidelity always means "no processing".
    func editProcessing(_ change: (inout ProcessingSettings) -> Void) {
        var next = processing
        change(&next)
        if next != processing {
            next.preset = .custom
            processing = next
        }
    }

    var maximumFadeDuration: Double {
        min(FadeSettings.maximumDuration, Double(selection.length) / sampleRate)
    }

    var clippingWarning: String? {
        guard let result = processedResult, result.peak >= 1 else { return nil }
        return String(format: "Processed peak reaches %@. The ringtone may crackle. Turn on Louder on iPhone, or lower the gain.",
                      AudioFormatting.decibels(DSP.linearToDB(Double(result.peak)), unit: "dBFS"))
    }

    private struct RenderSettings: Equatable {
        let selection: RingtoneSelection, fades: FadeSettings, processing: ProcessingSettings
    }

    private var renderSettings: RenderSettings { RenderSettings(selection: selection, fades: fades, processing: processing) }

    private func invalidateRender() {
        cancelPendingPreview()
        renderTask?.cancel()
        guard let source else { return }
        let selection = selection, fades = fades, processing = processing
        isRendering = true
        renderTask = Task { [weak self, processor] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            do {
                let original = try await self.originalAudio(for: selection, url: source.url)
                guard !Task.isCancelled else { return }
                let result = await processor.process(original, settings: processing, fades: fades)
                guard !Task.isCancelled else { return }
                self.processedResult = result
                self.isRendering = false
                if self.inspectorTab == .details && self.showInspector { self.runAnalysis() }
                else { self.originalMetrics = nil; self.processedMetrics = nil }
                if self.isPlaying, let playing = self.playingSettings, playing != self.renderSettings {
                    self.playSelection(from: self.playheadFrame)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.processedResult = nil
                self.isRendering = false
            }
        }
    }

    private func originalAudio(for selection: RingtoneSelection, url: URL) async throws -> PCMAudio {
        if let cached = decodedSelection, cached.0 == selection { return cached.1 }
        let audio = try await processor.decode(url: url, selection: selection)
        try Task.checkCancellation()
        if source?.url == url { decodedSelection = (selection, audio) }
        return audio
    }

    // MARK: - Analysis

    func runAnalysis() {
        analysisTask?.cancel()
        guard let source else { return }
        let selection = selection
        isAnalyzing = true
        analysisTask = Task { [weak self, analyzer] in
            guard let self else { return }
            do {
                let original = try await self.originalAudio(for: selection, url: source.url)
                let originalMetrics = await analyzer.analyze(original)
                guard !Task.isCancelled else { return }
                var processedMetrics: AudioMetrics?
                if let processed = self.processedResult?.audio, processed.frameCount == original.frameCount {
                    processedMetrics = await analyzer.analyze(processed)
                }
                guard !Task.isCancelled else { return }
                self.originalMetrics = originalMetrics
                self.processedMetrics = processedMetrics
            } catch {
                self.alert = AlertItem(title: "Analysis Failed", message: error.localizedDescription)
            }
            self.isAnalyzing = false
        }
    }

    // MARK: - Playback

    var isPlaying: Bool { playbackState == .playing }

    func togglePlayPause() {
        switch playbackState {
        case .playing:
            playback.pause()
            playbackState = .paused
            stopPlayheadUpdates()
        case .paused:
            if let playing = playingSettings, playing != renderSettings { return playSelection(from: playheadFrame) }
            playback.resume()
            playbackState = .playing
            startPlayheadUpdates()
        case .stopped:
            playSelection(from: playheadFrame)
        }
    }

    /// Plays the clip from `frame`, or from its start when `frame` is outside the clip.
    func playSelection(from frame: Int64? = nil) {
        guard let source else { return }
        cancelPendingPreview()
        let begin = frame.flatMap { $0 >= selection.start && $0 < selection.end - 1 ? $0 : nil } ?? selection.start
        if previewMode == .original {
            playingSettings = renderSettings
            perform { try self.playback.playSource(url: source.url, from: begin, to: self.selection.end) }
        } else {
            previewTask = Task { await playProcessed(from: begin) }
        }
    }

    /// Switching what you hear keeps your place in the clip.
    private func switchPreview() {
        let frame = playheadFrame
        if isPlaying {
            playSelection(from: frame)
        } else {
            stop()
            playheadFrame = frame
        }
    }

    func restartSelection() {
        stop()
        playSelection()
    }

    private func cancelPendingPreview() {
        previewTask?.cancel()
        previewTask = nil
        isPreparingPreview = false
    }

    func stop() {
        cancelPendingPreview()
        let wasActive = playbackState != .stopped
        playingSettings = nil
        playback.stop()
        playbackState = .stopped
        stopPlayheadUpdates()
        if wasActive { playheadFrame = selection.start }
    }

    func toggleLoop() { loopSelection.toggle() }

    func seek(to frame: Int64) {
        guard let rules else { return }
        let target = rules.clampFrame(frame)
        playheadFrame = target
        guard playbackState == .playing else {
            if playbackState == .paused { stop(); playheadFrame = target }
            return
        }
        if target >= selection.start && target < selection.end {
            playSelection(from: target)
        } else {
            stop()
            playheadFrame = target
        }
    }

    func movePlayhead(bySeconds seconds: Double) {
        seek(to: playheadFrame + TimeCode.frames(fromSeconds: seconds, sampleRate: sampleRate))
    }

    private func playProcessed(from begin: Int64) async {
        guard let source else { return }
        isPreparingPreview = true
        defer { if !Task.isCancelled { isPreparingPreview = false; previewTask = nil } }
        let settings = renderSettings
        do {
            var audio: PCMAudio
            if let ready = processedResult, !isRendering {
                audio = ready.audio
            } else {
                let decoded = try await originalAudio(for: settings.selection, url: source.url)
                try Task.checkCancellation()
                audio = await processor.process(decoded, settings: settings.processing, fades: settings.fades).audio
            }
            try Task.checkCancellation()
            let offset = Int(begin - settings.selection.start)
            if offset > 0 && offset < audio.frameCount {
                audio = PCMAudio(channels: audio.channels.map { Array($0[offset...]) }, sampleRate: audio.sampleRate)
            }
            perform { try self.playback.playBuffer(audio, timelineStart: begin, timelineSampleRate: source.sampleRate, loops: false) }
            playingSettings = settings
        } catch {
            guard !Task.isCancelled else { return }
            alert = AlertItem(title: "Preview Failed", message: error.localizedDescription)
        }
    }

    /// Clear regenerable data while retaining the active source and any export.
    func clearCache() async throws {
        try await waveforms.clearCache()
        try YouTubeImportService.clearInactiveDownloads()
    }

    /// What `clearCache` would free, in bytes.
    func cacheSize() async -> Int64 {
        let downloads = (try? YouTubeImportService.inactiveDownloads()) ?? []
        return await waveforms.cacheSize() + FileManager.default.allocatedSize(of: downloads)
    }

    /// Called when the export sheet closes after a successful export.
    /// A downloaded song is closed with its file. Songs opened from disk stay open and are never touched.
    func cleanUpAfterExport() async {
        guard preferences.cleanUpAfterExport else { return }
        if downloadedDirectory != nil { closeDocument() }
        do {
            try await clearCache()
        } catch {
            alert = AlertItem(title: "Couldn’t Clean Up", message: "The ringtone was saved, but some temporary files remain. \(error.localizedDescription)")
        }
    }

    func playExportedFile(_ url: URL) {
        stop()
        perform {
            try self.playback.playEncoded(url: url, timelineStart: self.selection.start, timelineFrames: self.selection.length, loops: false)
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            playbackState = playback.isPlaying ? .playing : .stopped
            if playbackState == .playing { startPlayheadUpdates() }
        } catch {
            playbackState = .stopped
            alert = AlertItem(title: "Playback Failed", message: error.localizedDescription)
        }
    }

    private func playbackFinished() {
        playbackState = .stopped
        stopPlayheadUpdates()
        playheadFrame = selection.start
        if loopSelection && !isExportPresented { playSelection() }
    }

    /// The exact position for the moving playhead, read once per screen refresh.
    var livePlayhead: Int64 { isPlaying ? playback.currentTimelineFrame() ?? playheadFrame : playheadFrame }

    private func startPlayheadUpdates() {
        playheadTask?.cancel()
        playheadTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let frame = self.playback.currentTimelineFrame() {
                    self.playheadFrame = frame
                    self.followPlayhead()
                }
                // Only the clock and scrolling need this; the waveform reads `livePlayhead` itself.
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func stopPlayheadUpdates() {
        playheadTask?.cancel()
        playheadTask = nil
    }

    // MARK: - Zoom & scroll

    var visibleFrames: Double { framesPerPoint * max(viewWidth, 1) }
    var maximumFramesPerPoint: Double { max(Double(totalFrames) / max(viewWidth, 1), Self.minimumFramesPerPoint) }
    var isZoomedToFit: Bool { framesPerPoint >= maximumFramesPerPoint * 0.999 }

    func viewWidthChanged(_ width: Double) {
        guard width > 0, abs(width - viewWidth) > 0.5 else { return }
        let wasFit = viewWidth == 0 || isZoomedToFit
        viewWidth = width
        if wasFit { fitToWindow() } else if isClipFramed { showClip() } else { setZoom(framesPerPoint: framesPerPoint, start: visibleStart) }
    }

    func fitToWindow() {
        guard totalFrames > 0, viewWidth > 0 else { return }
        setZoom(framesPerPoint: maximumFramesPerPoint, start: 0)
    }

    /// Shows the clip with a little of the song on each side.
    func frameSelection() {
        framingID += 1
        showClip()
    }

    private func showClip() {
        guard totalFrames > 0, viewWidth > 0 else { return }
        let margin = Double(selection.length) * 0.16
        let fpp = min((Double(selection.length) + 2 * margin) / viewWidth, maximumFramesPerPoint)
        setZoom(framesPerPoint: fpp, start: Double(selection.start) - margin)
        isClipFramed = true
    }

    func zoomIn() { zoom(by: 0.5, anchor: zoomAnchor) }
    func zoomOut() { zoom(by: 2, anchor: zoomAnchor) }

    /// Zooms keeping `anchor` (a frame) at the same screen position.
    func zoom(by factor: Double, anchor: Double) {
        guard totalFrames > 0 else { return }
        let newFPP = min(max(framesPerPoint * factor, Self.minimumFramesPerPoint), maximumFramesPerPoint)
        let anchorX = (anchor - visibleStart) / framesPerPoint
        setZoom(framesPerPoint: newFPP, start: anchor - anchorX * newFPP)
    }

    func scroll(byPoints points: Double) {
        setZoom(framesPerPoint: framesPerPoint, start: visibleStart + points * framesPerPoint)
    }

    func scroll(toStart frame: Double) {
        setZoom(framesPerPoint: framesPerPoint, start: frame)
    }

    private var zoomAnchor: Double {
        let p = Double(playheadFrame)
        if p >= visibleStart && p <= visibleStart + visibleFrames { return p }
        return visibleStart + visibleFrames / 2
    }

    private func setZoom(framesPerPoint fpp: Double, start: Double) {
        framesPerPoint = fpp
        isClipFramed = false
        let maxStart = max(0, Double(totalFrames) - visibleFrames)
        visibleStart = min(max(0, start), maxStart)
        updateRawWindow()
    }

    private func followPlayhead() {
        guard !isZoomedToFit else { return }
        let p = Double(playheadFrame)
        if p < visibleStart || p > visibleStart + visibleFrames * 0.95 {
            setZoom(framesPerPoint: framesPerPoint, start: p - visibleFrames * 0.05)
        }
    }

    /// Loads individual samples when zoomed in beyond the envelope resolution.
    private func updateRawWindow() {
        guard let source, framesPerPoint < Double(WaveformData.baseBucket) else {
            if rawWindow != nil { rawWindow = nil }
            return
        }
        let first = Int64(visibleStart)
        let last = Int64(visibleStart + visibleFrames) + 1
        if let raw = rawWindow, raw.startFrame <= first, raw.endFrame >= min(last, totalFrames) { return }
        let span = Int64(visibleFrames)
        let start = max(0, first - span)
        let count = Int(min(span * 3 + 2, totalFrames - start))
        rawTask?.cancel()
        rawTask = Task { [weak self, waveforms] in
            guard let window = try? await waveforms.rawSamples(for: source.url, from: start, count: count),
                  !Task.isCancelled, let self, self.source?.url == source.url else { return }
            self.rawWindow = window
        }
    }

    // MARK: - Export

    func presentExport() {
        guard hasDocument else { return }
        stop()
        isExportPresented = true
    }

    func makeExportRequest(ringtoneName: String, fileName: String, destination: URL, encoding: EncodingSettings) -> ExportRequest? {
        guard let source else { return nil }
        return ExportRequest(sourceURL: source.url, sourceInfo: source, selection: selection, fades: fades,
                             processing: processing, encoding: encoding, ringtoneName: ringtoneName,
                             fileName: fileName, destination: destination)
    }

    func applicationWillTerminate() {
        loadTask?.cancel()
        resetClipSuggestions()
        stop()
        removeDownloadedSource()
    }
}

enum TimeField { case start, end, duration }
