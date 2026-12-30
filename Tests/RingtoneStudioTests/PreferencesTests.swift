import AppKit
import Testing
@testable import Ringtone_Studio

@MainActor
struct PreferencesTests {
    func freshDefaults() -> UserDefaults {
        let name = "RingtoneStudioTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func defaultsMatchSpecification() {
        let p = PreferencesStore(defaults: freshDefaults())
        #expect(p.defaultDuration == 29)
        #expect(!p.fadeInEnabled && p.fadeOutEnabled && p.fadeOutDuration == 2 && p.fadeCurve == .linear)
        #expect(p.encodingProfile == .iTunesPlusCompatible && p.bitrate == 256_000)
        #expect(p.processingPreset == .originalFidelity && p.appearance == .system)
        #expect(p.exportDirectory.lastPathComponent == "Downloads")
        #expect(p.waveformColor == .ice && p.appIcon == .midnight)
        #expect(p.suggestClips && p.startOnBestPick && !p.showInspectorOnOpen && !p.cleanUpAfterExport)
    }

    @Test func newChoicesPersistAndReset() {
        let defaults = freshDefaults()
        let a = PreferencesStore(defaults: defaults)
        a.waveformColor = .orchid
        a.appIcon = .pearl
        a.suggestClips = false
        a.startOnBestPick = false
        a.showInspectorOnOpen = true
        a.cleanUpAfterExport = true
        let b = PreferencesStore(defaults: defaults)
        #expect(b.waveformColor == .orchid && b.appIcon == .pearl && !b.suggestClips && !b.startOnBestPick)
        #expect(b.showInspectorOnOpen && b.cleanUpAfterExport)
        b.resetToDefaults()
        #expect(b.waveformColor == .ice && b.appIcon == .midnight && b.suggestClips && !b.cleanUpAfterExport)
    }

    @Test func bothIconsAreInTheApp() {
        for icon in AppIconChoice.allCases { #expect(NSImage(named: icon.imageName) != nil) }
    }

    @Test func valuesPersistAcrossInstances() {
        let defaults = freshDefaults()
        let a = PreferencesStore(defaults: defaults)
        a.defaultDuration = 20
        a.fadeInEnabled = true
        a.fadeInDuration = 0.5
        a.fadeOutDuration = 3
        a.fadeCurve = .sCurve
        a.encodingProfile = .maximumQuality
        a.bitrate = 320_000
        a.exportDirectory = URL(fileURLWithPath: "/tmp", isDirectory: true)
        a.processingPreset = .iPhoneSpeaker
        a.appearance = .dark
        a.addRecent(URL(fileURLWithPath: "/tmp/a.mp3"))
        a.addRecent(URL(fileURLWithPath: "/tmp/b.mp3"))
        a.addRecent(URL(fileURLWithPath: "/tmp/a.mp3"))

        let b = PreferencesStore(defaults: defaults)
        #expect(b.defaultDuration == 20 && b.fadeInEnabled && b.fadeInDuration == 0.5 && b.fadeOutDuration == 3)
        #expect(b.fadeCurve == .sCurve && b.encodingProfile == .maximumQuality && b.bitrate == 320_000)
        #expect(b.exportDirectory.path == "/tmp" && b.processingPreset == .iPhoneSpeaker && b.appearance == .dark)
        #expect(b.recentFiles.map(\.lastPathComponent) == ["a.mp3", "b.mp3"])
        b.appearance = .system
    }

    @Test func recentFilesAreCappedAndOnlyPathsAreStored() {
        let defaults = freshDefaults()
        let p = PreferencesStore(defaults: defaults)
        for i in 0..<15 { p.addRecent(URL(fileURLWithPath: "/tmp/\(i).mp3")) }
        #expect(p.recentFiles.count == PreferencesStore.maxRecentFiles)
        #expect(p.recentFiles.first?.lastPathComponent == "14.mp3")
        let stored = defaults.dictionaryRepresentation().filter { !$0.key.hasPrefix("NS") && !$0.key.hasPrefix("Apple") && !$0.key.hasPrefix("com.apple") }
        for value in stored.values { #expect(!(value is Data), "no audio or binary data persisted") }
    }

    @Test func corruptStoredValuesFallBackToDefaults() {
        let defaults = freshDefaults()
        defaults.set("bogus", forKey: "fadeCurve")
        defaults.set("bogus", forKey: "encodingProfile")
        defaults.set(999.0, forKey: "defaultDuration")
        let p = PreferencesStore(defaults: defaults)
        #expect(p.fadeCurve == .linear && p.encodingProfile == .iTunesPlusCompatible && p.defaultDuration == 30)
    }
}

/// View-model behaviour that ties the selection fields and handles together.
@MainActor
struct EditorViewModelTests {
    @Test func typedTimesAndNudgesStaySynchronized() async throws {
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "RS-VM-\(UUID().uuidString)") ?? .standard)
        let vm = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: nil))
        let url = try Fixtures.writePCM(Fixtures.signal(seconds: 60, sampleRate: 44_100, channels: 2), name: "vm.wav")
        await vm.load(url)
        #expect(vm.selection == RingtoneSelection(start: 0, end: 29 * 44_100))
        #expect(vm.applyTypedTime("00:00:01.000", field: .start))
        #expect(vm.applyTypedTime("00:00:30.000", field: .end))
        #expect(vm.selection == RingtoneSelection(start: 44_100, end: 30 * 44_100))
        #expect(!vm.applyTypedTime("garbage", field: .start))
        #expect(vm.nudgeStep == .hundredMilliseconds)
        vm.nudgeStart(by: 1)
        #expect(TimeCode.format(frames: vm.selection.start, sampleRate: 44_100) == "00:00:01.100")
        vm.nudgeStep = .oneSecond
        vm.nudgeEnd(by: 1)
        #expect(vm.selection.end == 31 * 44_100, "29.9 s: still within 30 s")
        vm.nudgeEnd(by: 1)
        #expect(vm.selection.length == 30 * 44_100, "would exceed 30 s, clamped")
        #expect(vm.applyTypedTime("00:00:00.500", field: .end))
        #expect(vm.selection.length == 44_100, "end cannot precede start; minimum 1 s")
        // Editing processing turns the preset into Custom; Original Fidelity stays pristine.
        #expect(vm.processing.preset == .originalFidelity)
        vm.editProcessing { $0.gainDB = 1.5 }
        #expect(vm.processing.preset == .custom && vm.processing.gainDB == 1.5)
        vm.applyPreset(.originalFidelity)
        #expect(vm.processing.isBypass)
        vm.closeDocument()
        #expect(!vm.hasDocument)
    }
}
