import Foundation

struct ExportRequest: Sendable, Equatable {
    var sourceURL: URL
    var sourceInfo: AudioSourceInfo
    var selection: RingtoneSelection
    var fades: FadeSettings
    var processing: ProcessingSettings
    var encoding: EncodingSettings
    var ringtoneName: String
    var fileName: String
    var destination: URL
}

struct ExportResult: Sendable, Equatable {
    var url: URL
    var fileSize: Int64
    var duration: Double
    var expectedDuration: Double
    var codec: String
    var sampleRate: Double
    var channels: Int
    var averageBitrate: Int
    var targetBitrate: Int
    var profileName: String
    var encoderPath: EncodeReport.Path
    var codecQuality: UInt32?
    var primingFrames: Int32
    var remainderFrames: Int32
    var notes: [String]
}

enum ExportStage: String, Sendable {
    case rendering = "Rendering audio"
    case encoding = "Encoding AAC"
    case validating = "Validating"
}

protocol RingtoneExporting: Sendable {
    func export(_ request: ExportRequest, progress: @Sendable @escaping (ExportStage, Double) -> Void) async throws -> ExportResult
}

/// Orchestrates decode → process → encode → validate → atomic move.
///
/// The encoder writes a hidden temp file next to the destination; the final name is only
/// created by a non-overwriting move after validation passes. The temp file is removed on
/// success, failure and cancellation.
struct RingtoneExportService: RingtoneExporting {
    var processing: any AudioProcessing = AudioProcessingService()
    var encoder: any AudioEncoding = AudioEncodingService()

    /// Allowed difference between selection and exported duration (rounding during resampling).
    static let durationTolerance = 0.001

    static func sanitizedFileName(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".m4r") { name = String(name.dropLast(4)) }
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 240 else { return nil }
        return name + ".m4r"
    }

    /// First non-existing `Name.m4r`, `Name 2.m4r`, … in `directory`.
    static func uniqueFileName(base: String, in directory: URL) -> String {
        let stem = base.lowercased().hasSuffix(".m4r") ? String(base.dropLast(4)) : base
        var candidate = stem + ".m4r"
        var index = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            candidate = "\(stem) \(index).m4r"
            index += 1
        }
        return candidate
    }

    static func temporaryURL(in directory: URL) -> URL {
        directory.appendingPathComponent(".RingtoneStudio-\(UUID().uuidString).m4r.partial")
    }

    func export(_ request: ExportRequest, progress: @Sendable @escaping (ExportStage, Double) -> Void) async throws -> ExportResult {
        guard let fileName = Self.sanitizedFileName(request.fileName) else { throw AudioError.invalidFileName }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: request.destination.path, isDirectory: &isDir), isDir.boolValue,
              fm.isWritableFile(atPath: request.destination.path) else {
            throw AudioError.destinationNotWritable(request.destination.path)
        }
        let finalURL = request.destination.appendingPathComponent(fileName)
        guard !fm.fileExists(atPath: finalURL.path) else { throw AudioError.fileExists(fileName) }

        let resolved = try encoder.resolve(request.encoding, sourceSampleRate: request.sourceInfo.sampleRate,
                                           sourceChannels: request.sourceInfo.channelCount)

        progress(.rendering, 0)
        let decoded = try await processing.decode(url: request.sourceURL, selection: request.selection)
        try checkCancelled()
        let processed = await processing.process(decoded, settings: request.processing, fades: request.fades)
        try checkCancelled()
        progress(.rendering, 1)

        let tempURL = Self.temporaryURL(in: request.destination)
        defer { try? fm.removeItem(at: tempURL) }

        let tags = RingtoneTags(title: request.ringtoneName.isEmpty ? (fileName as NSString).deletingPathExtension : request.ringtoneName,
                                artist: request.sourceInfo.artist)
        let report = try await encoder.encode(processed.audio, as: resolved, to: tempURL, tags: tags) { fraction in
            progress(.encoding, fraction)
        }
        try checkCancelled()

        progress(.validating, 0)
        let info = try encoder.inspect(tempURL)
        let expected = Double(request.selection.length) / request.sourceInfo.sampleRate
        try Self.validate(info, expectedDuration: expected, resolved: resolved)
        try checkCancelled()

        do {
            // moveItem fails if the destination exists, so a file that appeared meanwhile is never overwritten.
            try fm.moveItem(at: tempURL, to: finalURL)
        } catch {
            if fm.fileExists(atPath: finalURL.path) { throw AudioError.fileExists(fileName) }
            throw AudioError.destinationNotWritable(request.destination.path)
        }
        progress(.validating, 1)

        let profileName = request.encoding.profile == .custom
            ? "Custom (\(AudioFormatting.bitrate(resolved.bitrate)))" : request.encoding.profile.displayName
        return ExportResult(
            url: finalURL, fileSize: (try? finalURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? info.fileSize,
            duration: info.duration, expectedDuration: expected, codec: info.isAACLC ? "MPEG-4 AAC-LC" : info.codecName,
            sampleRate: info.sampleRate, channels: info.channels, averageBitrate: info.averageBitrate,
            targetBitrate: resolved.bitrate, profileName: profileName, encoderPath: report.path,
            codecQuality: report.codecQuality, primingFrames: info.primingFrames, remainderFrames: info.remainderFrames,
            notes: processed.notes)
    }

    static func validate(_ info: EncodedFileInfo, expectedDuration: Double, resolved: ResolvedEncoding) throws {
        guard info.isAACLC else { throw AudioError.validationFailed("Codec is \(info.codecName), expected AAC-LC.") }
        guard info.sampleRate == resolved.sampleRate else {
            throw AudioError.validationFailed("Sample rate is \(info.sampleRate) Hz, expected \(resolved.sampleRate) Hz.")
        }
        guard info.channels == resolved.channels else {
            throw AudioError.validationFailed("Channel count is \(info.channels), expected \(resolved.channels).")
        }
        guard abs(info.duration - expectedDuration) <= durationTolerance else {
            throw AudioError.validationFailed(String(format: "Duration is %.4f s, expected %.4f s (priming %d, remainder %d frames).",
                                                     info.duration, expectedDuration, info.primingFrames, info.remainderFrames))
        }
        guard info.audioDataBytes > 0 else { throw AudioError.validationFailed("The file contains no audio data.") }
    }

    private func checkCancelled() throws {
        if Task.isCancelled { throw AudioError.cancelled }
    }
}
