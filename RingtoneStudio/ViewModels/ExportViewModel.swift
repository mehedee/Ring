import AppKit
import Observation

/// State for the export sheet: configuration, progress, cancellation and the result summary.
@MainActor
@Observable
final class ExportViewModel {
    enum Phase: Equatable {
        case editing
        case exporting(stage: ExportStage, fraction: Double)
        case finished(ExportResult)
        case failed(String)
    }

    @ObservationIgnored private let editor: EditorViewModel
    @ObservationIgnored private var task: Task<Void, Never>?

    var ringtoneName: String
    var fileName: String
    var destination: URL
    var encoding: EncodingSettings
    private(set) var phase: Phase = .editing

    init(editor: EditorViewModel) {
        self.editor = editor
        let stem = editor.source.map { ($0.fileName as NSString).deletingPathExtension } ?? "Ringtone"
        ringtoneName = stem
        destination = editor.preferences.exportDirectory
        encoding = editor.encoding
        fileName = RingtoneExportService.uniqueFileName(base: stem, in: editor.preferences.exportDirectory)
    }

    var sourceInfo: AudioSourceInfo? { editor.source }
    var selectionDuration: Double { Double(editor.selection.length) / editor.sampleRate }

    var outputChannels: Int { encoding.channels.outputChannels(source: sourceInfo?.channelCount ?? 2) }

    /// Rates offered: automatic plus every encoder-supported rate at or below the source (no upsampling).
    var sampleRateOptions: [SampleRateOption] {
        let source = sourceInfo?.sampleRate ?? 48000
        return [.automatic] + AudioEncodingService.supportedSampleRates().filter { $0 <= source && $0 >= 22050 }.map { .fixed($0) }
    }

    var effectiveSampleRate: Double {
        switch encoding.sampleRate {
        case .fixed(let r): return r
        case .automatic:
            return AudioEncodingService.automaticSampleRate(source: sourceInfo?.sampleRate ?? 44100,
                                                            supported: AudioEncodingService.supportedSampleRates())
        }
    }

    var supportedBitrates: [Int] {
        AudioEncodingService.supportedBitrates(sampleRate: effectiveSampleRate, channels: outputChannels)
            .filter { $0 >= 64_000 }
    }

    /// Validation message for the current configuration, or `nil` when it can be encoded.
    var configurationIssue: String? {
        guard let info = sourceInfo else { return "No audio loaded." }
        do {
            _ = try editor.encoder.resolve(encoding, sourceSampleRate: info.sampleRate, sourceChannels: info.channelCount)
        } catch {
            return error.localizedDescription
        }
        guard RingtoneExportService.sanitizedFileName(fileName) != nil else { return AudioError.invalidFileName.errorDescription }
        return nil
    }

    var finalFileName: String? { RingtoneExportService.sanitizedFileName(fileName) }

    var fileExists: Bool {
        guard let name = finalFileName else { return false }
        return FileManager.default.fileExists(atPath: destination.appendingPathComponent(name).path)
    }

    var estimatedSize: String {
        let bitrate = encoding.profile.bitrate ?? encoding.bitrate
        return "≈ " + AudioFormatting.bytes(AudioAnalysisService.estimatedAudioBytes(bitrate: bitrate, duration: selectionDuration))
    }

    func selectProfile(_ profile: EncodingProfile) {
        encoding.profile = profile
        if let bitrate = profile.bitrate { encoding.bitrate = bitrate }
    }

    func useUniqueName() {
        fileName = RingtoneExportService.uniqueFileName(base: (fileName as NSString).deletingPathExtension, in: destination)
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = destination
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { destination = url }
    }

    var isExporting: Bool {
        if case .exporting = phase { return true }
        return false
    }

    func start() {
        guard !isExporting,
              let request = editor.makeExportRequest(ringtoneName: ringtoneName, fileName: fileName,
                                                     destination: destination, encoding: encoding) else { return }
        phase = .exporting(stage: .rendering, fraction: 0)
        let exporter = editor.exporter
        let report: @Sendable (ExportStage, Double) -> Void = { [weak self] stage, fraction in
            Task { @MainActor in
                guard let self, self.isExporting else { return }
                self.phase = .exporting(stage: stage, fraction: fraction)
            }
        }
        task = Task { [weak self] in
            do {
                let result = try await exporter.export(request, progress: report)
                self?.phase = .finished(result)
                self?.editor.encoding = request.encoding
            } catch AudioError.cancelled {
                self?.phase = .editing
            } catch is CancellationError {
                self?.phase = .editing
            } catch {
                self?.phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Returns to the configuration form for another export, proposing a fresh non-conflicting name.
    func backToEditing() {
        editor.stop()
        phase = .editing
        useUniqueName()
    }

    func reveal(_ result: ExportResult) {
        NSWorkspace.shared.activateFileViewerSelecting([result.url])
    }

    func play(_ result: ExportResult) {
        editor.playExportedFile(result.url)
    }

    func stopPlayback() {
        editor.stop()
    }
}
