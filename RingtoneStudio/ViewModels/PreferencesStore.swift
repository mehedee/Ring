import AppKit
import Observation

enum AppearancePreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum WaveformColor: String, CaseIterable, Identifiable, Codable, Sendable {
    case ice, champagne, orchid
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum AppIconChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case midnight, pearl
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var imageName: String { "Icon" + label }
}

/// Typed user preferences persisted in `UserDefaults`. Only small settings and recent
/// file paths are stored, never audio data.
@MainActor
@Observable
final class PreferencesStore {
    private enum Key {
        static let defaultDuration = "defaultDuration"
        static let fadeInEnabled = "fadeInEnabled"
        static let fadeInDuration = "fadeInDuration"
        static let fadeOutEnabled = "fadeOutEnabled"
        static let fadeOutDuration = "fadeOutDuration"
        static let fadeCurve = "fadeCurve"
        static let encodingProfile = "encodingProfile"
        static let bitrate = "bitrate"
        static let exportDirectory = "exportDirectory"
        static let processingPreset = "processingPreset"
        static let appearance = "appearance"
        static let recentFiles = "recentFiles"
        static let waveformColor = "waveformColor"
        static let appIcon = "appIcon"
        static let suggestClips = "suggestClips"
        static let startOnBestPick = "startOnBestPick"
        static let showInspectorOnOpen = "showInspectorOnOpen"
        static let cleanUpAfterExport = "cleanUpAfterExport"
    }

    static let maxRecentFiles = 10
    @ObservationIgnored private let defaults: UserDefaults

    var defaultDuration: Double { didSet { defaults.set(defaultDuration, forKey: Key.defaultDuration) } }
    var fadeInEnabled: Bool { didSet { defaults.set(fadeInEnabled, forKey: Key.fadeInEnabled) } }
    var fadeInDuration: Double { didSet { defaults.set(fadeInDuration, forKey: Key.fadeInDuration) } }
    var fadeOutEnabled: Bool { didSet { defaults.set(fadeOutEnabled, forKey: Key.fadeOutEnabled) } }
    var fadeOutDuration: Double { didSet { defaults.set(fadeOutDuration, forKey: Key.fadeOutDuration) } }
    var fadeCurve: FadeCurve { didSet { defaults.set(fadeCurve.rawValue, forKey: Key.fadeCurve) } }
    var encodingProfile: EncodingProfile { didSet { defaults.set(encodingProfile.rawValue, forKey: Key.encodingProfile) } }
    var bitrate: Int { didSet { defaults.set(bitrate, forKey: Key.bitrate) } }
    var exportDirectory: URL { didSet { defaults.set(exportDirectory.path, forKey: Key.exportDirectory) } }
    var processingPreset: ProcessingPreset { didSet { defaults.set(processingPreset.rawValue, forKey: Key.processingPreset) } }
    var waveformColor: WaveformColor { didSet { defaults.set(waveformColor.rawValue, forKey: Key.waveformColor) } }
    var appIcon: AppIconChoice {
        didSet {
            defaults.set(appIcon.rawValue, forKey: Key.appIcon)
            applyAppIcon()
        }
    }
    var suggestClips: Bool { didSet { defaults.set(suggestClips, forKey: Key.suggestClips) } }
    var startOnBestPick: Bool { didSet { defaults.set(startOnBestPick, forKey: Key.startOnBestPick) } }
    var showInspectorOnOpen: Bool { didSet { defaults.set(showInspectorOnOpen, forKey: Key.showInspectorOnOpen) } }
    var cleanUpAfterExport: Bool { didSet { defaults.set(cleanUpAfterExport, forKey: Key.cleanUpAfterExport) } }
    var appearance: AppearancePreference {
        didSet {
            defaults.set(appearance.rawValue, forKey: Key.appearance)
            applyAppearance()
        }
    }
    private(set) var recentFiles: [URL] { didSet { defaults.set(recentFiles.map(\.path), forKey: Key.recentFiles) } }

    static var downloadsDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let duration = defaults.object(forKey: Key.defaultDuration) as? Double ?? 29
        defaultDuration = min(max(duration, SelectionRules.minimumDuration), SelectionRules.maximumDuration)
        fadeInEnabled = defaults.object(forKey: Key.fadeInEnabled) as? Bool ?? false
        fadeInDuration = defaults.object(forKey: Key.fadeInDuration) as? Double ?? 1
        fadeOutEnabled = defaults.object(forKey: Key.fadeOutEnabled) as? Bool ?? true
        fadeOutDuration = defaults.object(forKey: Key.fadeOutDuration) as? Double ?? 2
        fadeCurve = defaults.string(forKey: Key.fadeCurve).flatMap(FadeCurve.init(rawValue:)) ?? .linear
        encodingProfile = defaults.string(forKey: Key.encodingProfile).flatMap(EncodingProfile.init(rawValue:)) ?? .iTunesPlusCompatible
        bitrate = defaults.object(forKey: Key.bitrate) as? Int ?? EncodingSettings.defaultBitrate
        exportDirectory = defaults.string(forKey: Key.exportDirectory).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.downloadsDirectory
        processingPreset = defaults.string(forKey: Key.processingPreset).flatMap(ProcessingPreset.init(rawValue:)) ?? .originalFidelity
        appearance = defaults.string(forKey: Key.appearance).flatMap(AppearancePreference.init(rawValue:)) ?? .system
        waveformColor = defaults.string(forKey: Key.waveformColor).flatMap(WaveformColor.init(rawValue:)) ?? .ice
        appIcon = defaults.string(forKey: Key.appIcon).flatMap(AppIconChoice.init(rawValue:)) ?? .midnight
        suggestClips = defaults.object(forKey: Key.suggestClips) as? Bool ?? true
        startOnBestPick = defaults.object(forKey: Key.startOnBestPick) as? Bool ?? true
        showInspectorOnOpen = defaults.bool(forKey: Key.showInspectorOnOpen)
        cleanUpAfterExport = defaults.bool(forKey: Key.cleanUpAfterExport)
        recentFiles = (defaults.stringArray(forKey: Key.recentFiles) ?? []).map { URL(fileURLWithPath: $0) }
    }

    var defaultFades: FadeSettings {
        FadeSettings(fadeInEnabled: fadeInEnabled, fadeInDuration: fadeInDuration, fadeInCurve: fadeCurve,
                     fadeOutEnabled: fadeOutEnabled, fadeOutDuration: fadeOutDuration, fadeOutCurve: fadeCurve)
    }

    var defaultEncoding: EncodingSettings {
        EncodingSettings(profile: encodingProfile, bitrate: encodingProfile.bitrate ?? bitrate)
    }

    func addRecent(_ url: URL) {
        var list = recentFiles.filter { $0.standardizedFileURL != url.standardizedFileURL }
        list.insert(url, at: 0)
        recentFiles = Array(list.prefix(Self.maxRecentFiles))
    }

    func clearRecents() { recentFiles = [] }

    func pruneMissingRecents() {
        let existing = recentFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
        if existing != recentFiles { recentFiles = existing }
    }

    func applyAppearance() {
        NSApp?.appearance = appearance.nsAppearance
    }

    /// Sets the Dock icon while the app runs. Changing the file's own icon would break its signature.
    func applyAppIcon() {
        NSApp?.applicationIconImage = appIcon == .midnight ? nil : NSImage(named: appIcon.imageName)
    }

    func resetToDefaults() {
        defaultDuration = 29
        fadeInEnabled = false
        fadeInDuration = 1
        fadeOutEnabled = true
        fadeOutDuration = 2
        fadeCurve = .linear
        encodingProfile = .iTunesPlusCompatible
        bitrate = EncodingSettings.defaultBitrate
        exportDirectory = Self.downloadsDirectory
        processingPreset = .originalFidelity
        appearance = .system
        waveformColor = .ice
        appIcon = .midnight
        suggestClips = true
        startOnBestPick = true
        showInspectorOnOpen = false
        cleanUpAfterExport = false
    }
}
