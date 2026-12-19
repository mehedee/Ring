import AVFoundation
import Foundation
import Testing
@testable import Ringtone_Studio

@Suite(.serialized)
struct ImportTests {
    let importer = AudioImportService()

    @Test func wav16Stereo44k() async throws {
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 3, sampleRate: 44_100, channels: 2), name: "stereo44.wav")
        let info = try await importer.importAudio(at: url)
        #expect(info.codec == "Linear PCM" && info.containerFormat == "WAVE")
        #expect(info.isLossless && info.bitDepth == 16)
        #expect(info.sampleRate == 44_100 && info.channelCount == 2)
        #expect(info.frameCount == 44_100 * 3)
        #expect(info.fileSize > 0)
    }

    @Test func aiff24Mono48k() async throws {
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 2, sampleRate: 48_000, channels: 1), name: "mono48.aiff", bitDepth: 24, aiff: true)
        let info = try await importer.importAudio(at: url)
        #expect(info.containerFormat.hasPrefix("AIFF"))
        #expect(info.bitDepth == 24 && info.channelCount == 1 && info.sampleRate == 48_000)
        #expect(info.frameCount == 96_000)
    }

    @Test func alacReportsLosslessBitDepth() async throws {
        let wav = try Fixtures.writePCM(Fixtures.signal(seconds: 2, sampleRate: 44_100, channels: 2), name: "alac-src.wav", bitDepth: 24)
        let alac = try Fixtures.afconvert(wav, to: "lossless.m4a", arguments: ["-f", "m4af", "-d", "alac"])
        let info = try await importer.importAudio(at: alac)
        #expect(info.codec == "ALAC" && info.isLossless)
        #expect(info.bitDepth == 24)
        #expect(info.frameCount == 88_200)
    }

    @Test func flacImportsWhenSupported() async throws {
        let wav = try Fixtures.writePCM(Fixtures.signal(seconds: 2, sampleRate: 48_000, channels: 2), name: "flac-src.wav")
        let flac = try Fixtures.afconvert(wav, to: "lossless.flac", arguments: ["-f", "flac", "-d", "flac"])
        let info = try await importer.importAudio(at: flac)
        #expect(info.codec == "FLAC" && info.isLossless && info.bitDepth == 16)
        #expect(info.frameCount == 96_000)
    }

    @Test func aacM4AAndADTSHaveNoBitDepth() async throws {
        let wav = try Fixtures.writePCM(Fixtures.signal(seconds: 3, sampleRate: 44_100, channels: 2), name: "aac-src.wav")
        let m4a = try Fixtures.afconvert(wav, to: "lossy.m4a", arguments: ["-f", "m4af", "-d", "aac", "-b", "128000"])
        let info = try await importer.importAudio(at: m4a)
        #expect(info.codec == "AAC-LC" && !info.isLossless && info.bitDepth == nil)
        #expect(info.bitDepthDescription == "n/a (lossy source)")
        #expect(info.frameCount == 132_300, "priming removed via packet table")
        let adts = try Fixtures.afconvert(wav, to: "lossy.aac", arguments: ["-f", "adts", "-d", "aac", "-b", "128000"])
        let adtsInfo = try await importer.importAudio(at: adts)
        #expect(adtsInfo.codec == "AAC-LC" && adtsInfo.bitDepth == nil)
    }

    @Test func unicodeAndSpacesInFileName() async throws {
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 2, sampleRate: 44_100, channels: 2), name: "Tëst Ringtone ☎︎ 🎵 名前.wav")
        let info = try await importer.importAudio(at: url)
        #expect(info.fileName == "Tëst Ringtone ☎︎ 🎵 名前.wav")
    }

    @Test func corruptedFileIsRejectedWithClearError() async throws {
        let url = try Fixtures.corruptedFile(name: "garbage.mp3")
        await #expect(throws: AudioError.self) { try await importer.importAudio(at: url) }
    }

    @Test func truncatedMP3IsHandled() async throws {
        guard let source = Fixtures.userMP3(Fixtures.shortName) else { return }
        let data = try Data(contentsOf: source)
        let truncated = Fixtures.directory.appendingPathComponent("truncated.mp3")
        // Cut through the audio data (the file starts with a large ID3 tag).
        try data.prefix(data.count * 2 / 3).write(to: truncated)
        // Either it decodes up to the cut (shorter duration) or it fails with a clear AudioError; never a crash.
        do {
            let info = try await importer.importAudio(at: truncated)
            #expect(info.duration < 29)
        } catch let error as AudioError {
            #expect(error.errorDescription?.isEmpty == false)
        }
        // Header-only fragment: reported as damaged, not as an unsupported format.
        let fragment = Fixtures.directory.appendingPathComponent("fragment.mp3")
        try data.prefix(2048).write(to: fragment)
        await #expect {
            try await importer.importAudio(at: fragment)
        } throws: { error in
            if case AudioError.corrupted = error { return true }
            return false
        }
    }

    @Test func missingEmptyAndTooShortFiles() async throws {
        await #expect(throws: AudioError.fileNotFound("nope.mp3")) {
            try await importer.importAudio(at: Fixtures.directory.appendingPathComponent("nope.mp3"))
        }
        let empty = Fixtures.directory.appendingPathComponent("empty.wav")
        FileManager.default.createFile(atPath: empty.path, contents: Data())
        await #expect(throws: AudioError.emptyFile("empty.wav")) { try await importer.importAudio(at: empty) }
        let short = try Fixtures.writePCM(Fixtures.signal(seconds: 0.5, sampleRate: 44_100, channels: 1), name: "short.wav")
        await #expect(throws: AudioError.self) { try await importer.importAudio(at: short) }
    }

    @Test func importNeverModifiesTheSource() async throws {
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 2, sampleRate: 44_100, channels: 2), name: "untouched.wav")
        let before = try Data(contentsOf: url)
        let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        _ = try await importer.importAudio(at: url)
        _ = try await WaveformService(cacheDirectory: nil).waveform(for: url) { _ in }
        #expect(try Data(contentsOf: url) == before)
        #expect(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == date)
    }

    // MARK: User MP3s (VBR, 44.1 kHz stereo, short + long)

    @Test(.enabled(if: Fixtures.hasAllUserMP3s))
    func userMP3Metadata() async throws {
        for name in [Fixtures.referenceName, Fixtures.shortName, Fixtures.mediumName] {
            let url = try #require(Fixtures.userMP3(name))
            let info = try await importer.importAudio(at: url)
            #expect(info.codec == "MP3" && info.containerFormat == "MPEG Layer 3")
            #expect(!info.isLossless && info.bitDepth == nil, "lossy: no fake bit depth")
            #expect(info.sampleRate == 44_100 && info.channelCount == 2)
            #expect((info.bitrate ?? 0) > 64_000)
            #expect(info.isVariableBitrate != nil)
        }
        let reference = try await importer.importAudio(at: try #require(Fixtures.userMP3(Fixtures.referenceName)))
        #expect(abs(reference.duration - 348.21) < 0.1)
    }
}

@Suite(.serialized)
struct WaveformTests {
    @Test func envelopeMatchesSignal() async throws {
        let audio = Fixtures.sine(frequency: 100, amplitude: 0.8, seconds: 2, sampleRate: 44_100, channels: 2)
        let url = try Fixtures.writePCM(audio, name: "wave.wav", bitDepth: 24)
        let data = try await WaveformService(cacheDirectory: nil).waveform(for: url) { _ in }
        #expect(data.frameCount == 88_200)
        #expect(data.levels[0].count / 2 == (88_200 + 31) / 32)
        let whole = try #require(data.envelope(from: 0, to: 88_200, level: data.levels.count - 1))
        #expect(abs(whole.max - 0.8) < 0.001 && abs(whole.min + 0.8) < 0.001)
        // Every coarser level is a min/max reduction of the previous one.
        for k in 1..<data.levels.count {
            let fine = try #require(data.envelope(from: 0, to: 88_200, level: k - 1))
            let coarse = try #require(data.envelope(from: 0, to: 88_200, level: k))
            #expect(fine.min == coarse.min && fine.max == coarse.max)
        }
        #expect(data.level(forFramesPerPixel: 10) == 0)
        #expect(data.level(forFramesPerPixel: 300) == 3) // 32 << 3 = 256 ≤ 300 < 512
        #expect(data.level(forFramesPerPixel: 1_000_000) == data.levels.count - 1)
    }

    @Test func diskCacheRoundTripsAndInvalidatesOnChange() async throws {
        let cache = try Fixtures.newDirectory("waveform-cache")
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 3, sampleRate: 48_000, channels: 2), name: "cached.wav")
        let first = try await WaveformService(cacheDirectory: cache).waveform(for: url) { _ in }
        let files = try FileManager.default.contentsOfDirectory(atPath: cache.path)
        #expect(files.count == 1)
        let second = try await WaveformService(cacheDirectory: cache).waveform(for: url) { _ in }
        #expect(first == second)
        // A modified file gets a new key.
        let oldKey = WaveformService.cacheKey(for: url)
        try await Task.sleep(for: .milliseconds(1100))
        try Fixtures.writePCM(Fixtures.signal(seconds: 4, sampleRate: 48_000, channels: 2), name: "cached.wav")
        #expect(WaveformService.cacheKey(for: url) != oldKey)
    }

    @Test(.enabled(if: Fixtures.hasReferenceMP3))
    func longFileWaveformPerformance() async throws {
        let url = try #require(Fixtures.userMP3(Fixtures.referenceName))
        let clock = ContinuousClock()
        let elapsed = try await clock.measure {
            _ = try await WaveformService(cacheDirectory: nil).waveform(for: url) { _ in }
        }
        print("PERF waveform 348 s MP3: \(elapsed)")
        #expect(elapsed < .seconds(10))
    }

    @Test func rawSamplesReadExactRange() async throws {
        let audio = Fixtures.signal(seconds: 1, sampleRate: 44_100, channels: 1)
        let url = try Fixtures.writePCM(audio, name: "raw.wav", bitDepth: 24)
        let window = try await WaveformService(cacheDirectory: nil).rawSamples(for: url, from: 1000, count: 64)
        #expect(window.startFrame == 1000 && window.samples.count == 64)
        #expect(abs(window.samples[10] - audio.channels[0][1010]) < 1e-5)
    }
}

/// Seek-and-read of a region must equal the same frames from a linear decode.
@Suite(.serialized)
struct TrimTests {
    func linearDecode(_ url: URL) throws -> PCMAudio {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return try #require(PCMAudio(buffer: buffer))
    }

    @Test func wavTrimIsSampleAccurate() throws {
        let audio = Fixtures.signal(seconds: 5, sampleRate: 48_000, channels: 2)
        let url = try Fixtures.writePCM(audio, name: "trim.wav", bitDepth: 24)
        let full = try linearDecode(url)
        let selection = RingtoneSelection(start: 12_345, end: 12_345 + 96_007)
        let trimmed = try AudioProcessingService.decodeSync(url: url, selection: selection)
        #expect(trimmed.frameCount == 96_007)
        #expect(trimmed == full.slice(12_345..<(12_345 + 96_007)))
    }

    @Test(.enabled(if: Fixtures.hasReferenceMP3))
    func mp3TrimIsSampleAccurate() throws {
        let url = try #require(Fixtures.userMP3(Fixtures.referenceName))
        let full = try linearDecode(url)
        // Reference use case: 00:00:01.000 → 00:00:30.000.
        let selection = RingtoneSelection(start: 44_100, end: 44_100 * 30)
        let trimmed = try AudioProcessingService.decodeSync(url: url, selection: selection)
        #expect(trimmed.frameCount == 44_100 * 29)
        let expected = full.slice(44_100..<(44_100 * 30))
        var maxDiff: Float = 0
        for c in 0..<2 {
            for i in 0..<trimmed.frameCount { maxDiff = max(maxDiff, abs(trimmed.channels[c][i] - expected.channels[c][i])) }
        }
        print("MP3 seek vs linear decode max difference: \(maxDiff)")
        #expect(maxDiff == 0)
    }
}
