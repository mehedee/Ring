import AVFoundation
import AudioToolbox

protocol AudioMetadataProviding: Sendable {
    func readInfo(for url: URL) async throws -> AudioSourceInfo
}

/// Reads container/codec facts with AudioToolbox and the exact decodable length with AVFoundation.
struct AudioMetadataService: AudioMetadataProviding {
    @concurrent
    func readInfo(for url: URL) async throws -> AudioSourceInfo {
        try Self.readInfoSync(url: url)
    }

    static func readInfoSync(url: URL) throws -> AudioSourceInfo {
        let name = url.lastPathComponent
        var fileID: AudioFileID?
        let status = AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID)
        guard status == noErr, let fileID else {
            // A known audio extension that cannot be parsed is damaged rather than unsupported.
            if AudioImportService.supportedExtensions.contains(url.pathExtension.lowercased()) {
                throw AudioError.corrupted(name, detail: "macOS could not read its audio data (\(status.fourCharDescription)).")
            }
            throw AudioError.unsupportedFormat(name)
        }
        defer { AudioFileClose(fileID) }

        var asbd = AudioStreamBasicDescription()
        guard getProperty(fileID, kAudioFilePropertyDataFormat, &asbd) == noErr else {
            throw AudioError.corrupted(name, detail: "The audio format header could not be read.")
        }
        var fileType: AudioFileTypeID = 0
        _ = getProperty(fileID, kAudioFilePropertyFileFormat, &fileType)
        var dataBytes: UInt64 = 0
        let hasDataBytes = getProperty(fileID, kAudioFilePropertyAudioDataByteCount, &dataBytes) == noErr

        // Exact decodable length (honours priming/remainder packet-table info).
        let avFile: AVAudioFile
        do {
            avFile = try AVAudioFile(forReading: url)
        } catch {
            throw AudioError.corrupted(name, detail: "macOS could not decode it (\(error.localizedDescription)).")
        }
        let frames = avFile.length
        let sampleRate = avFile.fileFormat.sampleRate > 0 ? avFile.fileFormat.sampleRate : asbd.mSampleRate
        let channels = Int(avFile.fileFormat.channelCount)

        let codec = codecName(asbd.mFormatID)
        let lossless = [kAudioFormatLinearPCM, kAudioFormatAppleLossless, kAudioFormatFLAC].contains(asbd.mFormatID)
        let duration = frames > 0 ? Double(frames) / sampleRate : 0

        var bitrate: Int?
        if hasDataBytes, duration > 0 {
            bitrate = Int((Double(dataBytes) * 8 / duration).rounded())
        }

        var isVBR: Bool?
        if asbd.mFormatID == kAudioFormatMPEGLayer3 {
            isVBR = scanMP3IsVBR(fileID)
        }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let (title, artist) = readTags(fileID)

        return AudioSourceInfo(
            url: url,
            fileName: name,
            containerFormat: containerName(fileType),
            codec: codec,
            isLossless: lossless,
            sampleRate: sampleRate,
            channelCount: channels,
            frameCount: frames,
            fileSize: size,
            bitrate: bitrate,
            isVariableBitrate: isVBR,
            bitDepth: lossless ? sourceBitDepth(asbd) : nil,
            title: title,
            artist: artist
        )
    }

    // MARK: - Helpers

    private static func getProperty<T: BitwiseCopyable>(_ file: AudioFileID, _ id: AudioFilePropertyID, _ value: inout T) -> OSStatus {
        var size = UInt32(MemoryLayout<T>.size)
        return AudioFileGetProperty(file, id, &size, &value)
    }

    static func codecName(_ id: AudioFormatID) -> String {
        switch id {
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatMPEGLayer2: "MPEG Layer 2"
        case kAudioFormatMPEG4AAC: "AAC-LC"
        case kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: "HE-AAC"
        case kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD: "AAC-LD/ELD"
        case kAudioFormatAppleLossless: "ALAC"
        case kAudioFormatFLAC: "FLAC"
        case kAudioFormatLinearPCM: "Linear PCM"
        case kAudioFormatOpus: "Opus"
        case kAudioFormatAC3: "AC-3"
        case kAudioFormatEnhancedAC3: "E-AC-3"
        default: fourCC(id)
        }
    }

    static func containerName(_ type: AudioFileTypeID) -> String {
        switch type {
        case kAudioFileMP3Type: "MPEG Layer 3"
        case kAudioFileWAVEType, kAudioFileRF64Type, kAudioFileBW64Type: "WAVE"
        case kAudioFileAIFFType: "AIFF"
        case kAudioFileAIFCType: "AIFF-C"
        case kAudioFileM4AType: "Apple MPEG-4 Audio"
        case kAudioFileMPEG4Type: "MPEG-4"
        case kAudioFileAAC_ADTSType: "AAC ADTS"
        case kAudioFileFLACType: "FLAC"
        case kAudioFileCAFType: "Core Audio Format"
        default: fourCC(type)
        }
    }

    private static func fourCC(_ value: UInt32) -> String {
        let bytes = [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    /// Bit depth of the original lossless/PCM source.
    static func sourceBitDepth(_ asbd: AudioStreamBasicDescription) -> Int? {
        switch asbd.mFormatID {
        case kAudioFormatLinearPCM:
            return asbd.mBitsPerChannel > 0 ? Int(asbd.mBitsPerChannel) : nil
        case kAudioFormatAppleLossless, kAudioFormatFLAC:
            // Both codecs report the source depth in the format flags.
            switch asbd.mFormatFlags {
            case kAppleLosslessFormatFlag_16BitSourceData: return 16
            case kAppleLosslessFormatFlag_20BitSourceData: return 20
            case kAppleLosslessFormatFlag_24BitSourceData: return 24
            case kAppleLosslessFormatFlag_32BitSourceData: return 32
            default: return asbd.mBitsPerChannel > 0 ? Int(asbd.mBitsPerChannel) : nil
            }
        default:
            return nil
        }
    }

    /// Scans MP3 packet sizes. CBR frames differ by at most one padding byte;
    /// anything more (ignoring the first, possibly Xing/Info, frame) is VBR.
    private static func scanMP3IsVBR(_ file: AudioFileID) -> Bool? {
        var packetCount: UInt64 = 0
        guard getProperty(file, kAudioFilePropertyAudioDataPacketCount, &packetCount) == noErr, packetCount > 2 else { return nil }
        var maxPacket: UInt32 = 0
        _ = getProperty(file, kAudioFilePropertyMaximumPacketSize, &maxPacket)
        guard maxPacket > 0 else { return nil }

        let batch: UInt32 = 1024
        var descriptions = [AudioStreamPacketDescription](repeating: .init(), count: Int(batch))
        var buffer = [UInt8](repeating: 0, count: Int(batch * maxPacket))
        var sizes = Set<UInt32>()
        var packet: Int64 = 1
        while packet < Int64(packetCount) {
            var bytes = UInt32(buffer.count)
            var count = batch
            let status = buffer.withUnsafeMutableBytes { raw in
                AudioFileReadPacketData(file, false, &bytes, &descriptions, packet, &count, raw.baseAddress)
            }
            if status != noErr && status != kAudioFileEndOfFileError { return nil }
            if count == 0 { break }
            for i in 0..<Int(count) { sizes.insert(descriptions[i].mDataByteSize) }
            if let lo = sizes.min(), let hi = sizes.max(), hi - lo > 1 { return true }
            packet += Int64(count)
        }
        return false
    }

    private static func readTags(_ file: AudioFileID) -> (String?, String?) {
        var size: UInt32 = 0
        var writable: UInt32 = 0
        guard AudioFileGetPropertyInfo(file, kAudioFilePropertyInfoDictionary, &size, &writable) == noErr else { return (nil, nil) }
        var dict: Unmanaged<CFDictionary>?
        size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &dict) == noErr,
              let info = dict?.takeRetainedValue() as? [String: Any] else { return (nil, nil) }
        let title = (info[kAFInfoDictionary_Title] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let artist = (info[kAFInfoDictionary_Artist] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (title, artist)
    }
}
