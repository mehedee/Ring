import Foundation
import Testing
@testable import Ringtone_Studio

/// The finder is tested on songs built from known sections, then on real music when it is available.
struct ClipFinderTests {
    static let rate = 22_050.0

    /// Chords as sines, with a click-free but sudden start, so section changes are real onsets.
    static func section(_ notes: [Double], seconds: Double, level: Float) -> [Float] {
        (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate
            return level * Float(notes.reduce(0) { $0 + sin(2 * .pi * $1 * t) } / Double(notes.count))
        }
    }

    static func song(_ samples: [Float], _ name: String) async throws -> (AudioSourceInfo, SelectionRules) {
        let url = try Fixtures.writePCM(PCMAudio(channels: [samples], sampleRate: rate), name: name, in: Fixtures.newDirectory())
        let source = try await AudioImportService().importAudio(at: url)
        return (source, SelectionRules(sampleRate: source.sampleRate, totalFrames: source.frameCount))
    }

    /// Quiet verse, loud chorus at 40 s, different quiet bridge at 70 s, the same chorus at 110 s, quiet ending at 140 s.
    static func verseChorus() async throws -> (AudioSourceInfo, SelectionRules) {
        let chorus = section([261.6, 329.6, 392], seconds: 15, level: 0.7) + section([349.2, 440, 523.3], seconds: 15, level: 0.7)
        return try await song(section([220, 246.9], seconds: 40, level: 0.15) + chorus + section([185, 277.2], seconds: 40, level: 0.15)
                              + chorus + section([207.7, 311.1], seconds: 40, level: 0.12), "verse-chorus.wav")
    }

    @Test func findsTheChorusAndStartsOnIt() async throws {
        let (source, rules) = try await Self.verseChorus()
        let service = ClipSuggestionService()
        let analysis = try await service.analyze(source)
        let clips = try await service.clips(for: ClipRequest(), in: analysis, source: source, rules: rules, defaultLength: 29)
        let starts = clips.map { Double($0.selection.start) / Self.rate }
        #expect(clips.count == 3 && clips.allSatisfy { rules.isValid($0.selection) && $0.selection.length == Int64(29 * Self.rate) })
        for chorus in [40.0, 110.0] {
            #expect(starts.prefix(2).contains { $0 <= chorus && $0 > chorus - 0.05 }, "starts just before \(chorus) s, got \(starts)")
        }
        #expect(clips[0].reason == "The music lifts here")
    }

    /// A beat whose second hit is stronger than its first must not pull the start past the first one.
    @Test func startsOnTheFirstBeatOfTheLift() async throws {
        let beat = 0.625, quiet = Self.section([220, 261.6], seconds: 40, level: 0.12)
        let chorus = (0..<Int(30 * Self.rate)).map { i -> Float in
            let t = Double(i) / Self.rate, hit = Int(t / beat), n = t - Double(hit) * beat
            let accent = hit % 2 == 0 ? 0.35 : 0.6
            return Float(0.3 * sin(2 * .pi * 330 * t) + accent * sin(2 * .pi * (hit % 2 == 0 ? 110 : 880) * n) * exp(-n * 8))
        }
        let (source, rules) = try await Self.song(quiet + chorus + quiet + chorus + quiet, "beat.wav")
        let service = ClipSuggestionService()
        let clips = try await service.clips(for: ClipRequest(), in: try await service.analyze(source), source: source, rules: rules, defaultLength: 29)
        let starts = clips.map { Double($0.selection.start) / Self.rate }
        for lift in [40.0, 110.0] { #expect(starts.contains { abs($0 - lift) < 0.05 }, "expected \(lift), got \(starts)") }
    }

    @Test func requestsChangeWhatIsFound() async throws {
        let (source, rules) = try await Self.verseChorus()
        let service = ClipSuggestionService()
        let analysis = try await service.analyze(source)
        func starts(_ request: ClipRequest) async throws -> [Double] {
            try await service.clips(for: request, in: analysis, source: source, rules: rules, defaultLength: 29).map { Double($0.selection.start) / Self.rate }
        }
        let calm = try #require(try await starts(ClipRequest(mood: .calm)).first)
        #expect(calm < 12 || calm > 69 && calm < 82 || calm > 139, "calm avoids the chorus, got \(calm)")
        for start in try await starts(ClipRequest(mood: .calm, length: 15)) {
            let end = start + 15
            #expect(end <= 40.05 || start >= 69.95 && end <= 110.05 || start >= 139.95, "no loud part at \(start)")
        }
        #expect(try await starts(ClipRequest(part: .ending)).allSatisfy { $0 > 118 })
        #expect(try await starts(ClipRequest(part: .beginning)).allSatisfy { $0 < 62 })
        let short = try await service.clips(for: ClipRequest(length: 15), in: analysis, source: source, rules: rules, defaultLength: 29)
        #expect(!short.isEmpty && short.allSatisfy { $0.selection.length == Int64(15 * Self.rate) })
    }

    @Test func shortAndSilentSongsHaveNoSuggestions() async throws {
        let service = ClipSuggestionService()
        for (samples, name) in [(Self.section([440], seconds: 2, level: 0.5), "short.wav"), ([Float](repeating: 0, count: Int(60 * Self.rate)), "silent.wav")] {
            let (source, rules) = try await Self.song(samples, name)
            let analysis = try await service.analyze(source)
            #expect(try await service.clips(for: ClipRequest(), in: analysis, source: source, rules: rules, defaultLength: 29).isEmpty)
        }
    }

    @Test func plainWordsAreUnderstoodWithoutTheModel() {
        let read = ClipSuggestionService.keywords
        #expect(read("something calmer, about 15 seconds") == ClipRequest(mood: .calm, length: 15))
        #expect(read("More energy near the END") == ClipRequest(mood: .energetic, part: .ending))
        #expect(read("the chorus") == ClipRequest(mood: .catchy))
        #expect(read("a 20s intro") == ClipRequest(part: .beginning, length: 20))
        #expect(read("90 seconds").length == 30)
        #expect(read("purple").isEmpty)
    }

    @MainActor
    @Test func openingASongStartsOnTheBestPickOnlyWhenAsked() async throws {
        let (source, _) = try await Self.verseChorus()
        for startOnBest in [true, false] {
            let prefs = PreferencesStore(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
            prefs.startOnBestPick = startOnBest
            let editor = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: nil), playback: RecordingPlayer())
            editor.open(source.url)
            try await waitUntil { editor.clipSuggestions != nil }
            let best = try #require(editor.clipSuggestions?.first)
            #expect(editor.selection == (startOnBest ? best.selection : RingtoneSelection(start: 0, end: Int64(29 * Self.rate))))
            #expect(!editor.isPlaying, "opening a song never starts playing it")
            editor.closeDocument()
        }
    }

    /// The old finder only offered the last minute of these songs.
    @Test(.enabled(if: !ClipFinderTests.realSongs.isEmpty), arguments: ClipFinderTests.realSongs)
    func realSongsGetDistinctClips(_ url: URL) async throws {
        let source = try await AudioImportService().importAudio(at: url)
        let rules = SelectionRules(sampleRate: source.sampleRate, totalFrames: source.frameCount)
        let service = ClipSuggestionService()
        let clock = ContinuousClock.now
        let analysis = try await service.analyze(source)
        let clips = try await service.clips(for: ClipRequest(), in: analysis, source: source, rules: rules, defaultLength: 29)
        let starts = clips.map { Double($0.selection.start) / source.sampleRate }.sorted()
        print("FINDER \(Int(source.duration)) s song, \(ContinuousClock.now - clock): \(clips.map { (Double($0.selection.start) / source.sampleRate, $0.reason) })")
        if source.duration < 30 {
            #expect(clips.count <= 1)
        } else {
            #expect(clips.count == 3)
            #expect(zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 >= 12 })
        }
    }

    static var realSongs: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: Fixtures.mp3Directory, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "mp3" }
    }
}

struct UpdateTests {
    private func answer(_ tag: String, _ url: String = "https://github.com/mehedee/Ring/releases/tag/v9") -> Data {
        Data(#"{"tag_name":"\#(tag)","html_url":"\#(url)","assets":[]}"#.utf8)
    }

    @Test func comparesVersionsByNumber() throws {
        func newer(_ tag: String, than current: String) throws -> Bool {
            try UpdateService.outcome(data: answer(tag), status: 200, current: current) != .upToDate
        }
        #expect(try newer("v2.0.1", than: "2.0.0"))
        #expect(try newer("v2.10.0", than: "2.9.0"))
        #expect(try !newer("v2.0.0", than: "2.0.0"))
        #expect(try !newer("v1.9.9", than: "2.0.0"))
    }

    @Test func rejectsFailuresAndForeignLinks() {
        #expect(throws: UpdateService.Failure.self) { try UpdateService.outcome(data: Data(), status: 404, current: "2.0.0") }
        #expect(throws: UpdateService.Failure.self) { try UpdateService.outcome(data: Data(), status: 403, current: "2.0.0") }
        #expect(throws: UpdateService.Failure.self) {
            try UpdateService.outcome(data: answer("v9.0.0", "https://github.com/mehedee/Ring.evil.example/releases/x"), status: 200, current: "2.0.0")
        }
        #expect(throws: (any Error).self) { try UpdateService.outcome(data: Data("[]".utf8), status: 200, current: "2.0.0") }
    }
}

@MainActor
struct CleanUpTests {
    /// Exports from a downloaded song and from a file on disk, with the setting on and off.
    @Test(arguments: [true, false], [true, false])
    func cleanUpRemovesOnlyWhatRingMade(enabled: Bool, downloaded: Bool) async throws {
        let folder = try Fixtures.newDirectory(), exports = try Fixtures.newDirectory(), cache = folder.appending(path: "Cache")
        let song = try Fixtures.writePCM(Fixtures.signal(seconds: 3, sampleRate: 44_100, channels: 1), name: "song.wav", in: Fixtures.newDirectory())
        let prefs = PreferencesStore(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
        prefs.cleanUpAfterExport = enabled
        prefs.exportDirectory = exports
        let editor = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: cache), playback: RecordingPlayer())
        await editor.load(song, managedDirectory: downloaded ? song.deletingLastPathComponent() : nil)
        #expect(FileManager.default.fileExists(atPath: cache.path))

        let export = ExportViewModel(editor: editor)
        export.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(editor.hasDocument && FileManager.default.fileExists(atPath: cache.path), "cancelling the export cleans nothing")

        export.start()
        try await waitUntil { export.hasExported }
        let ringtone = exports.appending(path: "song.m4r")
        export.close()
        if enabled { try await waitUntil { !FileManager.default.fileExists(atPath: cache.path) } } else { try await Task.sleep(for: .milliseconds(200)) }

        #expect(FileManager.default.fileExists(atPath: ringtone.path), "the ringtone always stays")
        #expect(FileManager.default.fileExists(atPath: song.path) == !(enabled && downloaded))
        #expect(editor.hasDocument == !(enabled && downloaded))
        #expect(FileManager.default.fileExists(atPath: cache.path) == !enabled)
        editor.closeDocument()
    }
}
