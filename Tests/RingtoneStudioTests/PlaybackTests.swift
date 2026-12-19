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

    @Test func encodedPreviewIsRealAACAndCleanedUp() async throws {
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "RS-Prev-\(UUID().uuidString)") ?? .standard)
        let vm = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: nil))
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 10, sampleRate: 44_100, channels: 2), name: "preview-src.wav")
        await vm.load(url)
        let source = try #require(vm.source)
        let preview = try await vm.encodedPreviewURL(source: source)
        let info = try AudioEncodingService.inspectSync(preview)
        #expect(info.isAACLC && info.frames == vm.selection.length)
        // Same settings reuse the file; changing a fade invalidates and deletes it.
        #expect(try await vm.encodedPreviewURL(source: source) == preview)
        vm.fades.fadeOutDuration = 1
        #expect(!FileManager.default.fileExists(atPath: preview.path))
        vm.applicationWillTerminate()
    }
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

        vm.nudgeStep = .tenMilliseconds
        #expect(H.handle(key(right, code: 124, flags: .option), editor: vm))
        #expect(vm.selection.start == 44_100 + 441, "⌥→ nudges start")
        #expect(H.handle(key(left, code: 123, flags: [.option, .shift]), editor: vm))
        #expect(vm.selection.end == 20 * 44_100 - 441, "⌥⇧← nudges end")

        #expect(!vm.loopSelection)
        #expect(H.handle(key("l", code: 37), editor: vm))
        #expect(vm.loopSelection, "L toggles loop")

        // Command shortcuts belong to the menu, and unrelated keys pass through.
        #expect(!H.handle(key("o", code: 31, flags: .command), editor: vm))
        #expect(!H.handle(key("x", code: 7), editor: vm))

        #expect(H.handle(key(" ", code: 49), editor: vm))
        // With loop on, Space starts the (asynchronously decoded) looping selection preview.
        for _ in 0..<40 where vm.playbackState != .playing { try await Task.sleep(for: .milliseconds(50)) }
        #expect(vm.playbackState == .playing)
        #expect(H.handle(key(" ", code: 49), editor: vm))
        #expect(vm.playbackState == .paused, "Space pauses")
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
