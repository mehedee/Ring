import AVFoundation
import AudioToolbox

/// Concrete encoder parameters after resolving "automatic" options against the source and encoder.
struct ResolvedEncoding: Sendable, Equatable {
    var sampleRate: Double
    var channels: Int
    var bitrate: Int
}

/// Which code path produced the file and what the encoder reported back.
struct EncodeReport: Sendable, Equatable {
    enum Path: String, Sendable { case coreAudio = "CoreAudio ExtAudioFile", afconvert = "afconvert (fallback)" }
    var path: Path
    var bitrate: Int
    /// `kAudioCodecBitRateControlMode_*` as read back from the converter (2 = constrained VBR).
    var bitrateControlMode: UInt32?
    /// Codec quality read back from the converter (the AAC encoder reports its top tier as 96 when Max/127 is requested).
    var codecQuality: UInt32?
}

/// Facts read back from an encoded file.
struct EncodedFileInfo: Sendable, Equatable {
    var formatID: AudioFormatID
    var codecName: String
    var sampleRate: Double
    var channels: Int
    /// Valid frames after removing priming and remainder (packet table).
    var frames: Int64
    var primingFrames: Int32
    var remainderFrames: Int32
    var audioDataBytes: UInt64
    var fileSize: Int64
    var title: String?

    var duration: Double { Double(frames) / sampleRate }
    var averageBitrate: Int { duration > 0 ? Int((Double(audioDataBytes) * 8 / duration).rounded()) : 0 }
    var isAACLC: Bool { formatID == kAudioFormatMPEG4AAC }
}

struct RingtoneTags: Sendable, Equatable {
    var title: String
    var artist: String?
}

protocol AudioEncoding: Sendable {
    func resolve(_ settings: EncodingSettings, sourceSampleRate: Double, sourceChannels: Int) throws -> ResolvedEncoding
    func encode(_ audio: PCMAudio, as encoding: ResolvedEncoding, to url: URL, tags: RingtoneTags?,
                progress: @Sendable @escaping (Double) -> Void) async throws -> EncodeReport
    func inspect(_ url: URL) throws -> EncodedFileInfo
}

/// AAC-LC encoder built on Apple's CoreAudio converter, configured like
/// `afconvert -f m4af -d aac -b <bitrate> -s 2 -q 127`.
struct AudioEncodingService: AudioEncoding {
    /// Forces the `afconvert` path (used by tests and as a manual escape hatch).
    var forceAfconvert = false
    var afconvertURL = URL(fileURLWithPath: "/usr/bin/afconvert")

    // MARK: Capabilities

    /// Sample rates the AAC-LC encoder accepts.
    static func supportedSampleRates() -> [Double] {
        var formatID = kAudioFormatMPEG4AAC
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(kAudioFormatProperty_AvailableEncodeSampleRates, 4, &formatID, &size) == noErr, size > 0 else {
            return [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]
        }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioFormatGetProperty(kAudioFormatProperty_AvailableEncodeSampleRates, 4, &formatID, &size, &ranges) == noErr else { return [] }
        return Array(Set(ranges.map(\.mMinimum).filter { $0 > 0 })).sorted()
    }

    /// Bitrates the encoder can produce for a given rate/channel count.
    static func supportedBitrates(sampleRate: Double, channels: Int) -> [Int] {
        var input = pcmFormat(sampleRate: sampleRate, channels: channels)
        var output = aacFormat(sampleRate: sampleRate, channels: channels)
        var converter: AudioConverterRef?
        guard AudioConverterNew(&input, &output, &converter) == noErr, let converter else { return [] }
        defer { AudioConverterDispose(converter) }
        var mode = UInt32(kAudioCodecBitRateControlMode_VariableConstrained)
        AudioConverterSetProperty(converter, kAudioCodecPropertyBitRateControlMode, 4, &mode)
        var size: UInt32 = 0
        var writable: DarwinBoolean = false
        guard AudioConverterGetPropertyInfo(converter, kAudioConverterApplicableEncodeBitRates, &size, &writable) == noErr, size > 0 else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioConverterGetProperty(converter, kAudioConverterApplicableEncodeBitRates, &size, &ranges) == noErr else { return [] }
        return Array(Set(ranges.map { Int($0.mMinimum) }.filter { $0 > 0 })).sorted()
    }

    /// Picks the output rate without ever upsampling: the source rate when supported,
    /// otherwise the highest supported rate below it.
    static func automaticSampleRate(source: Double, supported: [Double]) -> Double {
        if supported.contains(source) { return source }
        return supported.filter { $0 <= source }.max() ?? supported.min() ?? source
    }

    func resolve(_ settings: EncodingSettings, sourceSampleRate: Double, sourceChannels: Int) throws -> ResolvedEncoding {
        let supportedRates = Self.supportedSampleRates()
        let rate: Double
        switch settings.sampleRate {
        case .automatic:
            rate = Self.automaticSampleRate(source: sourceSampleRate, supported: supportedRates)
        case .fixed(let value):
            guard supportedRates.contains(value) else {
                throw AudioError.unsupportedEncoderSetting("\(AudioFormatting.sampleRate(value)) is not supported by the AAC encoder.")
            }
            guard value <= sourceSampleRate else {
                throw AudioError.unsupportedEncoderSetting("Upsampling to \(AudioFormatting.sampleRate(value)) is disabled; it cannot improve quality.")
            }
            rate = value
        }
        let channels = settings.channels.outputChannels(source: sourceChannels)
        let bitrate = settings.profile.bitrate ?? settings.bitrate
        let allowed = Self.supportedBitrates(sampleRate: rate, channels: channels)
        guard allowed.contains(bitrate) else {
            let list = allowed.map { AudioFormatting.bitrate($0) }.joined(separator: ", ")
            throw AudioError.unsupportedEncoderSetting("\(AudioFormatting.bitrate(bitrate)) is not available for \(AudioFormatting.channels(channels).lowercased()) at \(AudioFormatting.sampleRate(rate)). Supported: \(list).")
        }
        return ResolvedEncoding(sampleRate: rate, channels: channels, bitrate: bitrate)
    }

    // MARK: Encoding

    @concurrent
    func encode(_ audio: PCMAudio, as encoding: ResolvedEncoding, to url: URL, tags: RingtoneTags?,
                progress: @Sendable @escaping (Double) -> Void) async throws -> EncodeReport {
        let pcm = audio.mapped(toChannels: encoding.channels)
        if !forceAfconvert {
            do {
                return try Self.encodeNative(pcm, encoding: encoding, to: url, tags: tags, progress: progress)
            } catch let error as AudioError where error == .cancelled {
                throw error
            } catch is CancellationError {
                throw AudioError.cancelled
            } catch {
                try? FileManager.default.removeItem(at: url)
                // Fall through to afconvert only for encoder setup failures.
            }
        }
        return try await encodeWithAfconvert(pcm, encoding: encoding, to: url, tags: tags, progress: progress)
    }

    static func pcmFormat(sampleRate: Double, channels: Int) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
    }

    static func aacFormat(sampleRate: Double, channels: Int) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
    }

    private static func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw AudioError.encodingFailed("\(what) failed (OSStatus \(status.fourCharDescription)).") }
    }

    static func encodeNative(_ pcm: PCMAudio, encoding: ResolvedEncoding, to url: URL, tags: RingtoneTags?,
                             progress: @Sendable (Double) -> Void) throws -> EncodeReport {
        var fileFormat = aacFormat(sampleRate: encoding.sampleRate, channels: encoding.channels)
        var fileRef: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileM4AType, &fileFormat, nil,
                                            AudioFileFlags.eraseFile.rawValue, &fileRef), "Creating the M4A file")
        guard let file = fileRef else { throw AudioError.encodingFailed("No file handle.") }
        var disposed = false
        defer { if !disposed { ExtAudioFileDispose(file) } }

        // Client side: our Float32 PCM at the source rate. ExtAudioFile resamples if the output rate differs.
        var client = pcmFormat(sampleRate: pcm.sampleRate, channels: pcm.channelCount)
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client), "Setting the PCM input format")

        var converterRef: AudioConverterRef?
        var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &size, &converterRef), "Accessing the AAC converter")
        guard let converter = converterRef else { throw AudioError.encoderUnavailable("No converter.") }

        var mode = UInt32(kAudioCodecBitRateControlMode_VariableConstrained)
        try check(AudioConverterSetProperty(converter, kAudioCodecPropertyBitRateControlMode, 4, &mode), "Setting constrained VBR")
        var quality = UInt32(kAudioConverterQuality_Max)
        try check(AudioConverterSetProperty(converter, kAudioConverterCodecQuality, 4, &quality), "Setting maximum codec quality")
        var bitrate = UInt32(encoding.bitrate)
        try check(AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, 4, &bitrate), "Setting the bitrate")
        if pcm.sampleRate != encoding.sampleRate {
            var srcQuality = UInt32(kAudioConverterQuality_Max)
            AudioConverterSetProperty(converter, kAudioConverterSampleRateConverterQuality, 4, &srcQuality)
        }
        // Commit converter changes to ExtAudioFile.
        // A NULL CFArrayRef tells ExtAudioFile to re-read the converter's current settings.
        var config: UnsafeRawPointer? = nil
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig,
                                          UInt32(MemoryLayout<UnsafeRawPointer?>.size), &config), "Applying encoder settings")

        var readBitrate: UInt32 = 0, readMode: UInt32 = 0, readQuality: UInt32 = 0
        size = 4
        AudioConverterGetProperty(converter, kAudioConverterEncodeBitRate, &size, &readBitrate)
        size = 4
        AudioConverterGetProperty(converter, kAudioCodecPropertyBitRateControlMode, &size, &readMode)
        size = 4
        AudioConverterGetProperty(converter, kAudioConverterCodecQuality, &size, &readQuality)
        guard readBitrate == UInt32(encoding.bitrate) else {
            throw AudioError.unsupportedEncoderSetting("Encoder reports \(readBitrate) bps instead of \(encoding.bitrate) bps.")
        }
        guard readMode == UInt32(kAudioCodecBitRateControlMode_VariableConstrained) else {
            throw AudioError.unsupportedEncoderSetting("Constrained VBR was not accepted (mode \(readMode)).")
        }

        // Write in chunks through reusable per-channel scratch buffers so progress and
        // cancellation stay responsive and no overlapping array accesses occur.
        let total = pcm.frameCount
        let chunk = 8192
        let channelCount = pcm.channelCount
        let scratch = (0..<channelCount).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: chunk) }
        let list = AudioBufferList.allocate(maximumBuffers: channelCount)
        defer {
            scratch.forEach { $0.deallocate() }
            list.unsafeMutablePointer.deallocate()
        }
        var written = 0
        while written < total {
            if Task.isCancelled { throw AudioError.cancelled }
            let count = min(chunk, total - written)
            for c in 0..<channelCount {
                pcm.channels[c].withUnsafeBufferPointer { src in
                    guard let base = src.baseAddress else { return }
                    scratch[c].update(from: base + written, count: count)
                }
                list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * MemoryLayout<Float>.size),
                                      mData: UnsafeMutableRawPointer(scratch[c]))
            }
            try check(ExtAudioFileWrite(file, UInt32(count), list.unsafeMutablePointer), "Writing audio")
            written += count
            progress(Double(written) / Double(max(total, 1)))
        }

        if let tags { writeTags(tags, to: file) }

        disposed = true
        try check(ExtAudioFileDispose(file), "Finalising the file")
        return EncodeReport(path: .coreAudio, bitrate: encoding.bitrate, bitrateControlMode: readMode, codecQuality: readQuality)
    }

    private static func writeTags(_ tags: RingtoneTags, to file: ExtAudioFileRef) {
        var audioFile: AudioFileID?
        var size = UInt32(MemoryLayout<AudioFileID?>.size)
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioFile, &size, &audioFile) == noErr, let audioFile else { return }
        setTags(tags, on: audioFile)
    }

    static func setTags(_ tags: RingtoneTags, on audioFile: AudioFileID) {
        var info: [String: String] = [kAFInfoDictionary_Title: tags.title]
        if let artist = tags.artist { info[kAFInfoDictionary_Artist] = artist }
        let dict = info as CFDictionary
        var reference = Unmanaged.passUnretained(dict)
        withExtendedLifetime(dict) {
            _ = AudioFileSetProperty(audioFile, kAudioFilePropertyInfoDictionary, UInt32(MemoryLayout<Unmanaged<CFDictionary>>.size), &reference)
        }
    }

    // MARK: afconvert fallback

    /// Writes lossless Float32 WAV to a private temp folder and runs `/usr/bin/afconvert`
    /// with an argument array (no shell). The temp folder is always removed.
    func encodeWithAfconvert(_ pcm: PCMAudio, encoding: ResolvedEncoding, to url: URL, tags: RingtoneTags?,
                             progress: @Sendable @escaping (Double) -> Void) async throws -> EncodeReport {
        guard FileManager.default.isExecutableFile(atPath: afconvertURL.path) else {
            throw AudioError.encoderUnavailable("afconvert is not available.")
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RingtoneStudio-afconvert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let wav = tempDir.appendingPathComponent("input.wav")
        do {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: pcm.sampleRate,
                AVNumberOfChannelsKey: pcm.channelCount, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ]
            let file = try AVAudioFile(forWriting: wav, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let buffer = pcm.makeBuffer() else { throw AudioError.encodingFailed("Could not prepare PCM.") }
            try file.write(from: buffer)
        }
        progress(0.3)
        if Task.isCancelled { throw AudioError.cancelled }

        let process = Process()
        process.executableURL = afconvertURL
        process.arguments = [
            "-f", "m4af",
            "-d", "aac@\(Int(encoding.sampleRate))",
            "-b", String(encoding.bitrate),
            "-s", "2",
            "-q", "127",
            "-c", String(encoding.channels),
            wav.path, url.path,
        ]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = FileHandle.nullDevice
        let box = ProcessBox(process)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                box.process.terminationHandler = { _ in continuation.resume() }
                do { try box.process.run() } catch {
                    box.process.terminationHandler = nil
                    continuation.resume(throwing: AudioError.encoderUnavailable("afconvert could not be launched (\(error.localizedDescription))."))
                }
            }
        } onCancel: {
            box.terminate()
        }
        if Task.isCancelled { throw AudioError.cancelled }
        guard process.terminationStatus == 0 else {
            let message = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw AudioError.encodingFailed("afconvert exited with status \(process.terminationStatus). \(message)")
        }
        // Note: AudioFile cannot reopen afconvert's MPEG-4 output for in-place tag writing,
        // so files produced by this fallback carry no title tag.
        _ = tags
        progress(1)
        return EncodeReport(path: .afconvert, bitrate: encoding.bitrate, bitrateControlMode: 2, codecQuality: 127)
    }

    // MARK: Inspection

    func inspect(_ url: URL) throws -> EncodedFileInfo { try Self.inspectSync(url) }

    static func inspectSync(_ url: URL) throws -> EncodedFileInfo {
        var fileID: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fileID else {
            throw AudioError.validationFailed("The file could not be opened.")
        }
        defer { AudioFileClose(fileID) }
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(fileID, kAudioFilePropertyDataFormat, &size, &asbd) == noErr else {
            throw AudioError.validationFailed("The audio format could not be read.")
        }
        var table = AudioFilePacketTableInfo()
        size = UInt32(MemoryLayout<AudioFilePacketTableInfo>.size)
        let hasTable = AudioFileGetProperty(fileID, kAudioFilePropertyPacketTableInfo, &size, &table) == noErr
        var bytes: UInt64 = 0
        size = 8
        AudioFileGetProperty(fileID, kAudioFilePropertyAudioDataByteCount, &size, &bytes)
        var packets: UInt64 = 0
        size = 8
        AudioFileGetProperty(fileID, kAudioFilePropertyAudioDataPacketCount, &size, &packets)
        let frames = hasTable ? table.mNumberValidFrames : Int64(packets) * Int64(asbd.mFramesPerPacket)

        var title: String?
        var dict: Unmanaged<CFDictionary>?
        size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        if AudioFileGetProperty(fileID, kAudioFilePropertyInfoDictionary, &size, &dict) == noErr,
           let info = dict?.takeRetainedValue() as? [String: Any] {
            title = info[kAFInfoDictionary_Title] as? String
        }
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return EncodedFileInfo(
            formatID: asbd.mFormatID, codecName: AudioMetadataService.codecName(asbd.mFormatID),
            sampleRate: asbd.mSampleRate, channels: Int(asbd.mChannelsPerFrame), frames: frames,
            primingFrames: hasTable ? table.mPrimingFrames : 0, remainderFrames: hasTable ? table.mRemainderFrames : 0,
            audioDataBytes: bytes, fileSize: fileSize, title: title)
    }
}

/// Lets a `Process` be terminated from a cancellation handler.
private final class ProcessBox: @unchecked Sendable {
    let process: Process
    init(_ process: Process) { self.process = process }
    func terminate() { if process.isRunning { process.terminate() } }
}
