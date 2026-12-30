import AppKit
import Foundation
import Testing
@testable import Ringtone_Studio

/// Exercises the real AVAudioEngine path (audio is rendered to the default output at low volume).
@MainActor
@Suite(.serialized)
struct PlaybackTests {
    @Test func sourcePlaybackAdvancesPausesAndStops() async throws {
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 5, sampleRate: 44_100, channels: 2), name: "play.wav")
        let player = AudioPlaybackService()
        player.volume = 0.05
        try player.playSource(url: url, from: 44_100, to: 4 * 44_100)
        #expect(player.isPlaying)
        try await Task.sleep(for: .milliseconds(400))
        let advanced = try #require(player.currentTimelineFrame())
        #expect(advanced > 44_100 + 4_000, "position \(advanced)")
        player.pause()
        let paused = try #require(player.currentTimelineFrame())
        try await Task.sleep(for: .milliseconds(200))
        #expect(abs((player.currentTimelineFrame() ?? 0) - paused) < 1_024)
        player.resume()
        #expect(player.isPlaying)
        player.stop()
        #expect(!player.isPlaying && player.currentTimelineFrame() == nil)
    }

    @Test func loopingBufferWrapsAroundSelection() async throws {
        let audio = Fixtures.signal(seconds: 0.3, sampleRate: 48_000, channels: 2)
        let player = AudioPlaybackService()
        player.volume = 0.05
        try player.playBuffer(audio, timelineStart: 96_000, timelineSampleRate: 48_000, loops: true)
        try await Task.sleep(for: .milliseconds(700))
        let frame = try #require(player.currentTimelineFrame())
        #expect(frame >= 96_000 && frame < 96_000 + 14_400, "stays inside the looped region: \(frame)")
        #expect(player.isPlaying)
        player.stop()
    }

    @Test func finishedCallbackFires() async throws {
        let audio = Fixtures.signal(seconds: 0.2, sampleRate: 44_100, channels: 1)
        let player = AudioPlaybackService()
        player.volume = 0.05
        var finished = false
        player.onFinished = { finished = true }
        try player.playBuffer(audio, timelineStart: 0, timelineSampleRate: 44_100, loops: false)
        for _ in 0..<30 where !finished { try await Task.sleep(for: .milliseconds(50)) }
        #expect(finished && !player.isPlaying)
    }

    @Test func onlyTheClipPlaysAndSwitchingKeepsThePlace() async throws {
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "RS-Prev-\(UUID().uuidString)") ?? .standard)
        let vm = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: nil))
        vm.volume = 0.05
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 40, sampleRate: 44_100, channels: 2), name: "preview-src.wav")
        await vm.load(url)
        vm.selectSpan(10 * 44_100, 14 * 44_100)
        #expect(vm.previewMode == .processed, "you hear what the iPhone plays unless you ask otherwise")
        // The playhead is outside the clip, so Play starts at the clip.
        vm.seek(to: 0)
        vm.togglePlayPause()
        try await waitUntil { vm.isPlaying }
        try await Task.sleep(for: .milliseconds(600))
        let before = vm.livePlayhead
        #expect(before > 10 * 44_100 && before < 12 * 44_100)
        vm.previewMode = .original
        #expect(vm.isPlaying)
        #expect(vm.livePlayhead >= before - 8_820, "continues from the same place")
        vm.stop()
        // The original stops at the end of the clip as well.
        vm.playSelection(from: 14 * 44_100 - 8_820)
        try await waitUntil { !vm.isPlaying }
        #expect(vm.playheadFrame == 10 * 44_100)
        vm.applicationWillTerminate()
    }

    @Test func aMovedClipPlaysFromItsOwnStart() async throws {
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "RS-Moved-\(UUID().uuidString)") ?? .standard)
        let player = RecordingPlayer()
        let vm = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: nil), playback: player)
        let second: Int64 = 44_100
        await vm.load(try Fixtures.writePCM(Fixtures.signal(seconds: 20, sampleRate: 44_100, channels: 1), name: "moved.wav"))
        vm.selectSpan(2 * second, 8 * second)
        vm.togglePlayPause()
        try await waitUntil { vm.isPlaying }
        player.frame = 5 * second
        try await waitUntil { vm.playheadFrame == 5 * second }
        // Paused at 5 s, which is also inside the new clip: Play must not resume the old audio.
        vm.togglePlayPause()
        vm.setSelectionStart(4 * second)
        #expect(vm.playbackState == .stopped && vm.playheadFrame == 4 * second)
        vm.togglePlayPause()
        try await waitUntil { vm.isPlaying }
        #expect(player.starts == [2 * second, 4 * second])
        // While it plays, moving the clip keeps the place, and restarting goes to the new start.
        player.frame = 6 * second
        try await waitUntil { vm.playheadFrame == 6 * second }
        vm.setSelectionStart(5 * second)
        #expect(vm.isPlaying && vm.playheadFrame == 6 * second)
        vm.restartSelection()
        try await waitUntil { player.starts.last == 5 * second }
        // Paused, then a new sound: Play uses the new sound from the same place.
        player.frame = 7 * second
        try await waitUntil { vm.playheadFrame == 7 * second }
        vm.togglePlayPause()
        vm.editProcessing { $0.gainDB = -6 }
        vm.togglePlayPause()
        try await waitUntil { player.starts.last == 7 * second }
        vm.applicationWillTerminate()
    }

    @Test func changingTheSoundWhilePlayingIsHeard() async throws {
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "RS-Live-\(UUID().uuidString)") ?? .standard)
        let player = RecordingPlayer()
        let vm = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: nil), playback: player)
        await vm.load(try Fixtures.writePCM(Fixtures.signal(seconds: 5, sampleRate: 44_100, channels: 1), name: "live.wav"))
        vm.playSelection()
        try await waitUntil { player.starts.count == 1 }
        player.frame = 2 * 44_100
        try await waitUntil { vm.playheadFrame == 2 * 44_100 }
        vm.editProcessing { $0.gainDB = -6 }
        try await waitUntil { player.starts.count == 2 }
        #expect(player.starts == [0, 2 * 44_100], "restarts once, from the same place")
        try await Task.sleep(for: .milliseconds(400))
        #expect(player.starts.count == 2)
        // Loop: the end of the clip starts it again.
        vm.toggleLoop()
        player.finish()
        try await waitUntil { player.starts.count == 3 }
        #expect(player.starts.last == 0)
        vm.applicationWillTerminate()
    }
}

@MainActor
func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    #expect(condition())
}

/// Records what would play, so timing does not depend on the audio device.
@MainActor
final class RecordingPlayer: AudioPlaying {
    var isPlaying = false
    var volume: Float = 1
    var onFinished: (() -> Void)?
    var frame: Int64?
    private(set) var starts: [Int64] = []
    func playSource(url: URL, from start: Int64, to end: Int64) { begin(start) }
    func playBuffer(_ audio: PCMAudio, timelineStart: Int64, timelineSampleRate: Double, loops: Bool) { begin(timelineStart) }
    func playEncoded(url: URL, timelineStart: Int64, timelineFrames: Int64, loops: Bool) { begin(timelineStart) }
    func pause() { isPlaying = false }
    func resume() { isPlaying = true }
    func stop() { isPlaying = false }
    func currentTimelineFrame() -> Int64? { frame }
    func finish() { isPlaying = false; onFinished?() }
    private func begin(_ start: Int64) { starts.append(start); frame = start; isPlaying = true }
}

/// Single-key shortcuts are dispatched through the key monitor's handler.
@MainActor
struct KeyboardShortcutTests {
    func key(_ chars: String, code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    @Test func shortcutsDriveTheEditor() async throws {
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "RS-Keys-\(UUID().uuidString)") ?? .standard)
        let vm = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: nil))
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 60, sampleRate: 44_100, channels: 2), name: "keys.wav")
        await vm.load(url)
        typealias H = KeyboardShortcutHandler.Coordinator
        let right = "\u{F703}", left = "\u{F702}"

        #expect(H.handle(key(right, code: 124), editor: vm))
        #expect(vm.playheadFrame == 4_410, "→ moves 100 ms")
        #expect(H.handle(key(right, code: 124, flags: .shift), editor: vm))
        #expect(vm.playheadFrame == 4_410 + 44_100, "⇧→ moves 1 s")
        #expect(H.handle(key(left, code: 123), editor: vm))
        #expect(vm.playheadFrame == 44_100)

        #expect(H.handle(key("i", code: 34), editor: vm))
        #expect(vm.selection.start == 44_100, "I sets start at playhead")
        vm.seek(to: 20 * 44_100)
        #expect(H.handle(key("o", code: 31), editor: vm))
        #expect(vm.selection.end == 20 * 44_100, "O sets end at playhead")

        vm.nudgeStep = .fiveHundredMilliseconds
        #expect(H.handle(key(right, code: 124, flags: .option), editor: vm))
        #expect(vm.selection.start == 44_100 + 22_050, "⌥→ nudges start")
        #expect(H.handle(key(left, code: 123, flags: [.option, .shift]), editor: vm))
        #expect(vm.selection.end == 20 * 44_100 - 22_050, "⌥⇧← nudges end")

        #expect(!vm.loopSelection)
        #expect(H.handle(key("l", code: 37), editor: vm))
        #expect(vm.loopSelection, "L toggles loop")

        // Command shortcuts belong to the menu, and unrelated keys pass through.
        #expect(!H.handle(key("o", code: 31, flags: .command), editor: vm))
        #expect(!H.handle(key("x", code: 7), editor: vm))

        #expect(H.handle(key(" ", code: 49), editor: vm))
        for _ in 0..<40 where vm.playbackState != .playing { try await Task.sleep(for: .milliseconds(50)) }
        #expect(vm.playbackState == .playing)
        #expect(H.handle(key(" ", code: 49), editor: vm))
        #expect(vm.playbackState == .paused, "Space pauses")
        vm.seek(to: vm.selection.start + 5 * 44_100)
        #expect(H.handle(key("\r", code: 36), editor: vm))
        for _ in 0..<40 where vm.playbackState != .playing { try await Task.sleep(for: .milliseconds(50)) }
        #expect(vm.isPlaying && vm.livePlayhead < vm.selection.start + 2 * 44_100, "Return plays from the start of the clip")
        vm.stop()
        vm.applicationWillTerminate()
    }

    @Test func zoomCommandsClampAndFit() async throws {
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "RS-Zoom-\(UUID().uuidString)") ?? .standard)
        let vm = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: nil))
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 60, sampleRate: 44_100, channels: 1), name: "zoom.wav")
        await vm.load(url)
        vm.viewWidthChanged(1000)
        #expect(vm.isZoomedToFit && vm.visibleStart == 0)
        for _ in 0..<40 { vm.zoomIn() }
        #expect(vm.framesPerPoint == EditorViewModel.minimumFramesPerPoint)
        vm.scroll(byPoints: 1e9)
        #expect(vm.visibleStart + vm.visibleFrames <= Double(vm.totalFrames) + 1)
        vm.fitToWindow()
        #expect(vm.isZoomedToFit && vm.visibleStart == 0)
        vm.zoomOut()
        #expect(vm.isZoomedToFit, "cannot zoom out beyond fit")
    }
}
