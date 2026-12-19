import AppKit
import Observation

enum PreviewMode: String, CaseIterable, Identifiable {
    case original, processed, encoded
    var id: String { rawValue }
    var label: String {
        switch self {
        case .original: "Original"
        case .processed: "Processed"
        case .encoded: "Encoded AAC"
        }
    }
}

enum PlaybackState: Equatable { case stopped, playing, paused }

enum PlaybackScope: Equatable { case selection, entireSource }

enum InspectorTab: String, CaseIterable, Identifiable {
    case info, processing, analysis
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
    var alert: AlertItem?

    private(set) var rules: SelectionRules?
    private(set) var selection = RingtoneSelection(start: 0, end: 0)
    var fades = FadeSettings() { didSet { if fades != oldValue { invalidateRender() } } }
    var processing = ProcessingSettings() { didSet { if processing != oldValue { invalidateRender() } } }
    var encoding = EncodingSettings() { didSet { if encoding != oldValue { invalidateEncodedPreview() } } }

    // MARK: Waveform view
    private(set) var framesPerPoint: Double = 1
    private(set) var visibleStart: Double = 0
    private(set) var viewWidth: Double = 0
    private(set) var rawWindow: RawSampleWindow?
    static let minimumFramesPerPoint = 1.0 / 16

    // MARK: Playback
    private(set) var playheadFrame: Int64 = 0
    private(set) var playbackState: PlaybackState = .stopped
    private(set) var playbackScope: PlaybackScope = .selection
    var loopSelection = false
    var previewMode: PreviewMode = .original { didSet { if previewMode != oldValue { stop() } } }
    var volume: Double = 0.8 { didSet { playback.volume = Float(volume) } }
    var nudgeStep: NudgeStep = .tenMilliseconds
    private(set) var isPreparingPreview = false
    @ObservationIgnored private var playStartFrame: Int64 = 0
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
    @ObservationIgnored private var encodedPreview: (key: String, url: URL)?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var rawTask: Task<Void, Never>?

    // MARK: Chrome
    var showInspector = true
    var inspectorTab: InspectorTab = .info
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
        Self.purgePreviewDirectory()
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
        loadTask = Task { await load(url) }
    }

    func load(_ url: URL) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let info = try await importer.importAudio(at: url)
            try Task.checkCancellation()
            install(info)
            preferences.addRecent(url)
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
        renderTask?.cancel()
        analysisTask?.cancel()
        rawTask?.cancel()
        invalidateEncodedPreview()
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
        loadTask?.cancel()
        renderTask?.cancel()
        analysisTask?.cancel()
        invalidateEncodedPreview()
        source = nil
        waveform = nil
        rules = nil
        decodedSelection = nil
        processedResult = nil
        originalMetrics = nil
        processedMetrics = nil
        rawWindow = nil
    }

    // MARK: - Selection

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
        return String(format: "Processed peak reaches %@. The output will clip; lower the gain or enable the limiter.",
                      AudioFormatting.decibels(DSP.linearToDB(Double(result.peak)), unit: "dBFS"))
    }

    private func invalidateRender() {
        invalidateEncodedPreview()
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
                if self.inspectorTab == .analysis && self.showInspector { self.runAnalysis() }
                else { self.originalMetrics = nil; self.processedMetrics = nil }
            } catch {
                self.isRendering = false
            }
        }
    }

    private func originalAudio(for selection: RingtoneSelection, url: URL) async throws -> PCMAudio {
        if let cached = decodedSelection, cached.0 == selection { return cached.1 }
        let audio = try await processor.decode(url: url, selection: selection)
        decodedSelection = (selection, audio)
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
            playback.resume()
            playbackState = .playing
            startPlayheadUpdates()
        case .stopped:
            if previewMode == .original && !loopSelection {
                playEntireSource(from: playheadFrame)
            } else {
                playSelection()
            }
        }
    }

    func playSelection(from frame: Int64? = nil) {
        guard let source else { return }
        let begin = frame.map { min(max($0, selection.start), selection.end - 1) } ?? selection.start
        playbackScope = .selection
        playStartFrame = begin
        switch previewMode {
        case .original:
            if loopSelection {
                Task { await playBufferPreview(original: true, from: begin) }
            } else {
                perform { try self.playback.playSource(url: source.url, from: begin, to: self.selection.end) }
            }
        case .processed:
            Task { await playBufferPreview(original: false, from: begin) }
        case .encoded:
            Task { await playEncodedPreview() }
        }
    }

    func playEntireSource(from frame: Int64? = nil) {
        guard let source else { return }
        var begin = frame ?? playheadFrame
        if begin >= totalFrames - 1 { begin = 0 }
        playbackScope = .entireSource
        playStartFrame = begin
        perform { try self.playback.playSource(url: source.url, from: begin, to: source.frameCount) }
    }

    func restartSelection() {
        stop()
        playSelection()
    }

    func stop() {
        let wasActive = playbackState != .stopped
        playback.stop()
        playbackState = .stopped
        stopPlayheadUpdates()
        if wasActive { playheadFrame = playStartFrame }
    }

    func toggleLoop() {
        loopSelection.toggle()
        if playbackState != .stopped && playbackScope == .selection {
            stop()
            playSelection()
        }
    }

    func seek(to frame: Int64) {
        guard let rules else { return }
        let target = rules.clampFrame(frame)
        playheadFrame = target
        guard playbackState == .playing else {
            if playbackState == .paused { stop(); playheadFrame = target }
            return
        }
        switch playbackScope {
        case .entireSource:
            playEntireSource(from: target)
        case .selection:
            if target >= selection.start && target < selection.end && previewMode != .encoded {
                playSelection(from: target)
            } else {
                stop()
                playheadFrame = target
            }
        }
    }

    func movePlayhead(bySeconds seconds: Double) {
        seek(to: playheadFrame + TimeCode.frames(fromSeconds: seconds, sampleRate: sampleRate))
    }

    private func playBufferPreview(original: Bool, from begin: Int64) async {
        guard let source else { return }
        isPreparingPreview = true
        defer { isPreparingPreview = false }
        do {
            var audio: PCMAudio
            if original {
                audio = try await originalAudio(for: selection, url: source.url)
            } else if let ready = processedResult, !isRendering, ready.audio.frameCount == Int(selection.length) {
                audio = ready.audio
            } else {
                let decoded = try await originalAudio(for: selection, url: source.url)
                let result = await processor.process(decoded, settings: processing, fades: fades)
                processedResult = result
                audio = result.audio
            }
            let offset = Int(begin - selection.start)
            let loops = loopSelection && offset == 0
            if offset > 0 && offset < audio.frameCount {
                audio = PCMAudio(channels: audio.channels.map { Array($0[offset...]) }, sampleRate: audio.sampleRate)
            }
            let timelineStart = selection.start + Int64(offset)
            perform { try self.playback.playBuffer(audio, timelineStart: timelineStart, timelineSampleRate: source.sampleRate, loops: loops) }
        } catch {
            alert = AlertItem(title: "Preview Failed", message: error.localizedDescription)
        }
    }

    private func playEncodedPreview() async {
        guard let source else { return }
        isPreparingPreview = true
        defer { isPreparingPreview = false }
        do {
            let url = try await encodedPreviewURL(source: source)
            perform {
                try self.playback.playEncoded(url: url, timelineStart: self.selection.start,
                                              timelineFrames: self.selection.length, loops: self.loopSelection)
            }
        } catch {
            alert = AlertItem(title: "Encoded Preview Failed", message: error.localizedDescription)
        }
    }

    /// Encodes the current ringtone to a temporary .m4r with the current export settings (cached until anything changes).
    func encodedPreviewURL(source: AudioSourceInfo) async throws -> URL {
        let key = "\(selection)|\(fades)|\(processing)|\(encoding)"
        if let cached = encodedPreview, cached.key == key, FileManager.default.fileExists(atPath: cached.url.path) {
            return cached.url
        }
        invalidateEncodedPreview()
        let resolved = try encoder.resolve(encoding, sourceSampleRate: source.sampleRate, sourceChannels: source.channelCount)
        let decoded = try await originalAudio(for: selection, url: source.url)
        let processed = await processor.process(decoded, settings: processing, fades: fades)
        let dir = Self.previewDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("preview-\(UUID().uuidString).m4r")
        do {
            _ = try await encoder.encode(processed.audio, as: resolved, to: url, tags: nil) { _ in }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        encodedPreview = (key, url)
        return url
    }

    private func invalidateEncodedPreview() {
        if let preview = encodedPreview {
            if playbackState != .stopped && previewMode == .encoded { stop() }
            try? FileManager.default.removeItem(at: preview.url)
            encodedPreview = nil
        }
    }

    static var previewDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("RingtoneStudio-Preview", isDirectory: true)
    }

    static func purgePreviewDirectory() {
        try? FileManager.default.removeItem(at: previewDirectory)
    }

    func playExportedFile(_ url: URL) {
        stop()
        playbackScope = .selection
        playStartFrame = selection.start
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
        playheadFrame = playbackScope == .selection ? selection.start : playStartFrame
    }

    private func startPlayheadUpdates() {
        playheadTask?.cancel()
        playheadTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let frame = self.playback.currentTimelineFrame() {
                    self.playheadFrame = frame
                    self.followPlayhead()
                }
                try? await Task.sleep(for: .milliseconds(33))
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
        if wasFit { fitToWindow() } else { setZoom(framesPerPoint: framesPerPoint, start: visibleStart) }
    }

    func fitToWindow() {
        guard totalFrames > 0, viewWidth > 0 else { return }
        setZoom(framesPerPoint: maximumFramesPerPoint, start: 0)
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
        stop()
        Self.purgePreviewDirectory()
    }
}

enum TimeField { case start, end, duration }
