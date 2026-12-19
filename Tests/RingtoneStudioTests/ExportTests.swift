import AVFoundation
import Foundation
import Testing
@testable import Ringtone_Studio

@Suite(.serialized)
struct ExportTests {
    let exporter = RingtoneExportService()

    func request(source: URL, info: AudioSourceInfo, destination: URL, fileName: String,
                 selection: RingtoneSelection? = nil, processing: ProcessingSettings = ProcessingSettings()) -> ExportRequest {
        ExportRequest(sourceURL: source, sourceInfo: info,
                      selection: selection ?? RingtoneSelection(start: 0, end: min(info.frameCount, Int64(info.sampleRate * 29))),
                      fades: FadeSettings(), processing: processing, encoding: EncodingSettings(),
                      ringtoneName: "My Ringtone", fileName: fileName, destination: destination)
    }

    func partials(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".partial") }
    }

    @Test func fileNameRules() {
        #expect(RingtoneExportService.sanitizedFileName("Song") == "Song.m4r")
        #expect(RingtoneExportService.sanitizedFileName("Song.M4R") == "Song.m4r")
        #expect(RingtoneExportService.sanitizedFileName("a/b:c") == "a-b-c.m4r")
        #expect(RingtoneExportService.sanitizedFileName("  ") == nil)
        #expect(RingtoneExportService.sanitizedFileName(".hidden") == nil)
    }

    @Test func exportsValidM4RAndCleansUp() async throws {
        let dest = try Fixtures.newDirectory()
        let src = try Fixtures.writePCM(Fixtures.signal(seconds: 40, sampleRate: 48_000, channels: 2), name: "export-src.wav")
        let info = try await AudioImportService().importAudio(at: src)
        let stages = StageRecorder()
        let result = try await exporter.export(request(source: src, info: info, destination: dest, fileName: "Ringtone ☎︎ test")) { stage, _ in
            stages.record(stage)
        }
        #expect(result.url.lastPathComponent == "Ringtone ☎︎ test.m4r")
        #expect(result.codec == "MPEG-4 AAC-LC")
        #expect(result.sampleRate == 48_000 && result.channels == 2)
        #expect(abs(result.duration - 29) < 0.0001)
        #expect(result.targetBitrate == 256_000 && result.profileName == "iTunes Plus Compatible")
        #expect(try partials(in: dest).isEmpty)
        #expect(stages.all.contains(.encoding) && stages.all.contains(.validating))
        let inspected = try AudioEncodingService.inspectSync(result.url)
        #expect(inspected.title == "My Ringtone")
    }

    @Test func neverOverwritesExistingFiles() async throws {
        let dest = try Fixtures.newDirectory()
        let src = try Fixtures.writePCM(Fixtures.signal(seconds: 5, sampleRate: 44_100, channels: 2), name: "overwrite-src.wav")
        let info = try await AudioImportService().importAudio(at: src)
        let existing = dest.appendingPathComponent("Taken.m4r")
        try Data("keep me".utf8).write(to: existing)
        await #expect(throws: AudioError.fileExists("Taken.m4r")) {
            try await exporter.export(request(source: src, info: info, destination: dest, fileName: "Taken")) { _, _ in }
        }
        #expect(try Data(contentsOf: existing) == Data("keep me".utf8))
        #expect(RingtoneExportService.uniqueFileName(base: "Taken", in: dest) == "Taken 2.m4r")
        #expect(try partials(in: dest).isEmpty)
    }

    @Test func failureCleansUpTemporaryFile() async throws {
        let dest = try Fixtures.newDirectory()
        let src = try Fixtures.writePCM(Fixtures.signal(seconds: 5, sampleRate: 44_100, channels: 2), name: "fail-src.wav")
        let info = try await AudioImportService().importAudio(at: src)
        // Source disappears after import: decoding fails mid-export.
        let gone = Fixtures.directory.appendingPathComponent("vanished.wav")
        try FileManager.default.copyItem(at: src, to: gone)
        var req = request(source: gone, info: info, destination: dest, fileName: "Broken")
        try FileManager.default.removeItem(at: gone)
        await #expect(throws: AudioError.self) { try await exporter.export(req) { _, _ in } }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dest.path).isEmpty)
        // Unwritable destination.
        req = request(source: src, info: info, destination: URL(fileURLWithPath: "/System/Library"), fileName: "x")
        await #expect(throws: AudioError.destinationNotWritable("/System/Library")) { try await exporter.export(req) { _, _ in } }
    }

    @Test func cancellationCleansUpTemporaryFile() async throws {
        let dest = try Fixtures.newDirectory()
        let src = try Fixtures.writePCM(Fixtures.signal(seconds: 30, sampleRate: 48_000, channels: 2), name: "cancel-src.wav")
        let info = try await AudioImportService().importAudio(at: src)
        let req = request(source: src, info: info, destination: dest, fileName: "Cancelled")
        let task = Task { try await exporter.export(req) { stage, fraction in
            if stage == .encoding && fraction > 0.2 { withUnsafeCurrentTask { $0?.cancel() } }
        } }
        try await Task.sleep(for: .milliseconds(5))
        task.cancel()
        let outcome = await task.result
        if case .success = outcome { Issue.record("export should have been cancelled") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dest.path).isEmpty)
    }

    @Test func mono48kExportPreservesChannels() async throws {
        let dest = try Fixtures.newDirectory()
        let src = try Fixtures.writePCM(Fixtures.signal(seconds: 12, sampleRate: 48_000, channels: 1), name: "mono-src.wav")
        let info = try await AudioImportService().importAudio(at: src)
        var req = request(source: src, info: info, destination: dest, fileName: "Mono")
        req.encoding = EncodingSettings(profile: .highQuality, bitrate: 192_000)
        let mono = AudioEncodingService.supportedBitrates(sampleRate: 48_000, channels: 1)
        guard mono.contains(192_000) else {
            await #expect(throws: AudioError.self) { try await exporter.export(req) { _, _ in } }
            return
        }
        let result = try await exporter.export(req) { _, _ in }
        #expect(result.channels == 1 && result.sampleRate == 48_000 && abs(result.duration - 12) < 0.0001)
    }

    /// Spec §16 reference use case.
    @Test(.enabled(if: Fixtures.hasReferenceMP3))
    func referenceUseCase() async throws {
        let src = try #require(Fixtures.userMP3(Fixtures.referenceName))
        let dest = try Fixtures.newDirectory("reference-export")
        let info = try await AudioImportService().importAudio(at: src)
        let start = try #require(TimeCode.parseMilliseconds("00:00:01.000"))
        let end = try #require(TimeCode.parseMilliseconds("00:00:30.000"))
        let selection = RingtoneSelection(start: TimeCode.frames(fromMilliseconds: start, sampleRate: info.sampleRate),
                                          end: TimeCode.frames(fromMilliseconds: end, sampleRate: info.sampleRate))
        let req = ExportRequest(sourceURL: src, sourceInfo: info, selection: selection, fades: FadeSettings(),
                                processing: .preset(.originalFidelity), encoding: EncodingSettings(),
                                ringtoneName: "PsychodelicVision VIP", fileName: "PsychodelicVision VIP", destination: dest)
        let result = try await exporter.export(req) { _, _ in }
        #expect(result.url.lastPathComponent == "PsychodelicVision VIP.m4r")
        #expect(result.duration == 29.0)
        #expect(result.codec == "MPEG-4 AAC-LC" && result.sampleRate == 44_100 && result.channels == 2)
        print("REFERENCE export: \(result.fileSize) bytes, avg \(result.averageBitrate) bps, priming \(result.primingFrames), remainder \(result.remainderFrames), path \(result.encoderPath.rawValue)")

        // Tonal fidelity: decode the export and compare with the trimmed source outside the fade.
        let original = try AudioProcessingService.decodeSync(url: src, selection: selection)
        let file = try AVAudioFile(forReading: result.url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let decoded = try #require(PCMAudio(buffer: buffer))
        #expect(decoded.frameCount == original.frameCount)
        let body = 0..<(original.frameCount - 88_200)
        let a = AudioAnalysisService.analyzeSync(original.slice(body))
        let b = AudioAnalysisService.analyzeSync(decoded.slice(body))
        let la = try #require(a.integratedLUFS), lb = try #require(b.integratedLUFS)
        print(String(format: "REFERENCE loudness original %.2f LUFS vs export %.2f LUFS; RMS %.2f vs %.2f dBFS", la, lb, a.rmsDBFS, b.rmsDBFS))
        #expect(abs(la - lb) < 0.2)
        // Low-frequency (bass) bands within 0.5 dB.
        for (pa, pb) in zip(a.spectrum, b.spectrum) where pa.frequency < 250 {
            #expect(abs(pa.levelDB - pb.levelDB) < 0.5, "band \(Int(pa.frequency)) Hz: \(pa.levelDB) vs \(pb.levelDB)")
        }
        // Keep a copy for manual listening in the scratch folder.
        print("REFERENCE file: \(result.url.path)")
    }
}

final class StageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stages: [ExportStage] = []
    func record(_ stage: ExportStage) { lock.withLock { stages.append(stage) } }
    var all: [ExportStage] { lock.withLock { stages } }
}
