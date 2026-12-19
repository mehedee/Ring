import AVFoundation

protocol AudioImporting: Sendable {
    func importAudio(at url: URL) async throws -> AudioSourceInfo
}

/// Validates a file before it enters the editor. The source file is only ever opened for reading.
struct AudioImportService: AudioImporting {
    static let supportedExtensions: Set<String> = ["mp3", "wav", "wave", "m4a", "aac", "adts", "alac", "flac", "aif", "aiff", "aifc", "caf", "mp4", "m4b"]

    var metadata: any AudioMetadataProviding = AudioMetadataService()

    func importAudio(at url: URL) async throws -> AudioSourceInfo {
        let name = url.lastPathComponent
        try Self.checkFile(url)

        // DRM check uses AVFoundation's asset model (FairPlay-protected iTunes purchases etc.).
        let asset = AVURLAsset(url: url)
        if (try? await asset.load(.hasProtectedContent)) == true {
            throw AudioError.drmProtected(name)
        }

        let info = try await metadata.readInfo(for: url)
        guard info.frameCount > 0, info.sampleRate > 0, info.channelCount > 0 else {
            throw AudioError.corrupted(name, detail: "No decodable audio was found.")
        }
        let rules = SelectionRules(sampleRate: info.sampleRate, totalFrames: info.frameCount)
        guard rules.canProduceRingtone else {
            throw AudioError.tooShort(name, seconds: info.duration)
        }
        try await Self.probeDecode(url: url)
        return info
    }

    static func checkFile(_ url: URL) throws {
        let name = url.lastPathComponent
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw AudioError.fileNotFound(name)
        }
        guard fm.isReadableFile(atPath: url.path) else { throw AudioError.unreadable(name) }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { throw AudioError.emptyFile(name) }
    }

    /// Decodes the first and last second to catch truncated or damaged files early.
    @concurrent
    static func probeDecode(url: URL) async throws {
        let name = url.lastPathComponent
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            let chunk = AVAudioFrameCount(min(Int64(format.sampleRate), file.length))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
                throw AudioError.decodingFailed("Could not allocate a decode buffer.")
            }
            try file.read(into: buffer, frameCount: chunk)
            if file.length > Int64(chunk) {
                file.framePosition = file.length - Int64(chunk)
                try file.read(into: buffer, frameCount: chunk)
            }
        } catch let error as AudioError {
            throw error
        } catch {
            throw AudioError.corrupted(name, detail: "Decoding failed (\(error.localizedDescription)).")
        }
    }
}
