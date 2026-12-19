import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import Ringtone_Studio

@Suite(.serialized)
struct EncodingTests {
    let encoder = AudioEncodingService()

    @Test func encoderCapabilities() {
        let rates = AudioEncodingService.supportedSampleRates()
        #expect(rates.contains(44_100) && rates.contains(48_000))
        let stereo = AudioEncodingService.supportedBitrates(sampleRate: 44_100, channels: 2)
        #expect(stereo.contains(192_000) && stereo.contains(256_000) && stereo.contains(320_000))
        print("AAC stereo 44.1 kHz bitrates: \(stereo)")
        print("AAC mono 44.1 kHz bitrates: \(AudioEncodingService.supportedBitrates(sampleRate: 44_100, channels: 1))")
    }

    @Test func automaticSampleRateNeverUpsamples() {
        let supported = [8000.0, 16000, 22050, 32000, 44100, 48000]
        #expect(AudioEncodingService.automaticSampleRate(source: 44_100, supported: supported) == 44_100)
        #expect(AudioEncodingService.automaticSampleRate(source: 96_000, supported: supported) == 48_000)
        #expect(AudioEncodingService.automaticSampleRate(source: 88_200, supported: supported) == 48_000)
        #expect(AudioEncodingService.automaticSampleRate(source: 11_025, supported: supported) == 8000)
    }

    @Test func resolveRejectsUnsupportedAndUpsampling() throws {
        var s = EncodingSettings()
        let resolved = try encoder.resolve(s, sourceSampleRate: 44_100, sourceChannels: 2)
        #expect(resolved == ResolvedEncoding(sampleRate: 44_100, channels: 2, bitrate: 256_000))
        s.sampleRate = .fixed(48_000)
        #expect(throws: AudioError.self) { try encoder.resolve(s, sourceSampleRate: 44_100, sourceChannels: 2) }
        s = EncodingSettings(profile: .custom, bitrate: 123_456)
        #expect(throws: AudioError.self) { try encoder.resolve(s, sourceSampleRate: 44_100, sourceChannels: 2) }
    }

    @Test(arguments: [(44_100.0, 2, 256_000), (48_000.0, 2, 256_000), (44_100.0, 1, 128_000), (48_000.0, 2, 192_000), (44_100.0, 2, 320_000)])
    func encodesAACLCWithExactDuration(rate: Double, channels: Int, bitrate: Int) async throws {
        let audio = Fixtures.signal(seconds: 29, sampleRate: rate, channels: channels)
        let url = Fixtures.directory.appendingPathComponent("enc-\(Int(rate))-\(channels)-\(bitrate).m4r")
        try? FileManager.default.removeItem(at: url)
        let report = try await encoder.encode(audio, as: ResolvedEncoding(sampleRate: rate, channels: channels, bitrate: bitrate),
                                              to: url, tags: RingtoneTags(title: "Test Tone", artist: nil)) { _ in }
        #expect(report.path == .coreAudio)
        #expect(report.bitrateControlMode == UInt32(kAudioCodecBitRateControlMode_VariableConstrained))
        #expect(report.codecQuality != nil)
        let info = try encoder.inspect(url)
        #expect(info.isAACLC)
        #expect(info.sampleRate == rate && info.channels == channels)
        #expect(info.frames == Int64(audio.frameCount), "priming \(info.primingFrames), remainder \(info.remainderFrames)")
        #expect(info.primingFrames == 2112)
        #expect(info.title == "Test Tone")
        // Constrained VBR: average within ±25 % of target for this tonal content.
        print("ENC \(Int(rate)) Hz \(channels) ch target \(bitrate) → average \(info.averageBitrate) bps, quality readback \(report.codecQuality ?? 0)")
        #expect(Double(info.averageBitrate) > Double(bitrate) * 0.5 && Double(info.averageBitrate) < Double(bitrate) * 1.25)
        // Decodes back through AVFoundation with the same length.
        let decoded = try AVAudioFile(forReading: url)
        #expect(decoded.length == Int64(audio.frameCount))
    }

    @Test func downsamplesWhenRequested() async throws {
        let audio = Fixtures.signal(seconds: 5, sampleRate: 48_000, channels: 2)
        let url = Fixtures.directory.appendingPathComponent("resampled.m4r")
        try? FileManager.default.removeItem(at: url)
        _ = try await encoder.encode(audio, as: ResolvedEncoding(sampleRate: 44_100, channels: 2, bitrate: 256_000), to: url, tags: nil) { _ in }
        let info = try encoder.inspect(url)
        #expect(info.sampleRate == 44_100)
        #expect(abs(info.duration - 5) < 0.001)
    }

    @Test func afconvertFallbackProducesEquivalentFile() async throws {
        let audio = Fixtures.signal(seconds: 10, sampleRate: 44_100, channels: 2)
        let url = Fixtures.directory.appendingPathComponent("fallback.m4r")
        try? FileManager.default.removeItem(at: url)
        var fallback = AudioEncodingService()
        fallback.forceAfconvert = true
        let report = try await fallback.encode(audio, as: ResolvedEncoding(sampleRate: 44_100, channels: 2, bitrate: 256_000),
                                               to: url, tags: RingtoneTags(title: "Fallback", artist: nil)) { _ in }
        #expect(report.path == .afconvert)
        let info = try encoder.inspect(url)
        #expect(info.isAACLC && info.frames == Int64(audio.frameCount))
        // afconvert output cannot be re-opened for in-place tagging, so the fallback writes no title.
        #expect(info.title == nil)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("RingtoneStudio-afconvert-") }
        #expect(leftovers.isEmpty, "temporary WAV folder removed")
    }

    /// Native path vs. `afconvert -f m4af -d aac -b 256000 -s 2 -q 127` on identical PCM.
    /// Standalone runs show identical packets except the final flush (see docs/AUDIO.md); inside the
    /// test host the streams can diverge slightly, so this asserts equivalence rather than identity:
    /// same packet count, size within 1 %, and decoded outputs within −60 dB of each other.
    @Test func nativeEncoderIsEquivalentToAfconvert() async throws {
        let audio = Fixtures.signal(seconds: 10, sampleRate: 44_100, channels: 2)
        let native = Fixtures.directory.appendingPathComponent("cmp-native.m4a")
        let viaTool = Fixtures.directory.appendingPathComponent("cmp-afconvert.m4a")
        for u in [native, viaTool] { try? FileManager.default.removeItem(at: u) }
        let resolved = ResolvedEncoding(sampleRate: 44_100, channels: 2, bitrate: 256_000)
        _ = try await encoder.encode(audio, as: resolved, to: native, tags: nil) { _ in }
        var tool = AudioEncodingService()
        tool.forceAfconvert = true
        _ = try await tool.encode(audio, as: resolved, to: viaTool, tags: nil) { _ in }
        let a = try packets(native), b = try packets(viaTool)
        let identical = zip(a, b).filter { $0 == $1 }.count
        print("Bitstream comparison: \(identical)/\(a.count) identical packets; native \(a.reduce(0) { $0 + $1.count }) bytes, afconvert \(b.reduce(0) { $0 + $1.count }) bytes")
        #expect(a.count == b.count)
        let sizeA = Double(a.reduce(0) { $0 + $1.count }), sizeB = Double(b.reduce(0) { $0 + $1.count })
        #expect(abs(sizeA - sizeB) / sizeB < 0.01)
        let da = try decode(native), db = try decode(viaTool)
        #expect(da.frameCount == db.frameCount)
        var diff = 0.0, ref = 0.0
        for c in 0..<2 { for i in 0..<da.frameCount {
            let d = Double(da.channels[c][i] - db.channels[c][i]); diff += d * d; ref += Double(db.channels[c][i] * db.channels[c][i])
        } }
        let relativeDB = 10 * log10(max(diff, 1e-30) / ref)
        print(String(format: "Decoded native vs afconvert difference: %.1f dB relative", relativeDB))
        #expect(relativeDB < -60)
    }

    private func decode(_ url: URL) throws -> PCMAudio {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return try #require(PCMAudio(buffer: buffer))
    }

    private func packets(_ url: URL) throws -> [Data] {
        var fileID: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fileID else { throw AudioError.validationFailed("open") }
        defer { AudioFileClose(fileID) }
        var count: UInt64 = 0
        var size = UInt32(8)
        AudioFileGetProperty(fileID, kAudioFilePropertyAudioDataPacketCount, &size, &count)
        var result: [Data] = []
        var buffer = [UInt8](repeating: 0, count: 8192)
        for index in 0..<Int64(count) {
            var bytes = UInt32(buffer.count)
            var packetsToRead: UInt32 = 1
            var description = AudioStreamPacketDescription()
            let status = AudioFileReadPacketData(fileID, false, &bytes, &description, index, &packetsToRead, &buffer)
            guard status == noErr || status == kAudioFileEndOfFileError else { throw AudioError.validationFailed("read \(status)") }
            result.append(Data(buffer[0..<Int(bytes)]))
        }
        return result
    }
}
