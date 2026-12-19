import Foundation

/// Export encoding profiles (spec §7). All use MPEG-4 AAC-LC, never HE-AAC.
enum EncodingProfile: String, CaseIterable, Identifiable, Codable, Sendable {
    case highQuality
    case iTunesPlusCompatible
    case maximumQuality
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .highQuality: "High Quality"
        case .iTunesPlusCompatible: "iTunes Plus Compatible"
        case .maximumQuality: "Maximum Quality"
        case .custom: "Custom"
        }
    }

    /// Fixed bitrate for the named profiles; `nil` for Custom.
    var bitrate: Int? {
        switch self {
        case .highQuality: 192_000
        case .iTunesPlusCompatible: 256_000
        case .maximumQuality: 320_000
        case .custom: nil
        }
    }
}

enum SampleRateOption: Hashable, Sendable, Codable, Identifiable {
    /// Keep the source rate when the encoder supports it; otherwise the nearest supported lower rate.
    case automatic
    case fixed(Double)

    var id: String {
        switch self {
        case .automatic: "auto"
        case .fixed(let r): "\(r)"
        }
    }

    var label: String {
        switch self {
        case .automatic: "Automatic (source-compatible)"
        case .fixed(let r): AudioFormatting.sampleRate(r)
        }
    }
}

enum ChannelOption: String, CaseIterable, Identifiable, Sendable, Codable {
    case preserve
    case mono
    case stereo

    var id: String { rawValue }
    var label: String {
        switch self {
        case .preserve: "Preserve source"
        case .mono: "Mono"
        case .stereo: "Stereo"
        }
    }

    func outputChannels(source: Int) -> Int {
        switch self {
        case .preserve: min(max(source, 1), 2)
        case .mono: 1
        case .stereo: 2
        }
    }
}

/// Fully resolved AAC encoder request.
struct EncodingSettings: Sendable, Equatable {
    var profile: EncodingProfile = .iTunesPlusCompatible
    var bitrate: Int = 256_000
    var sampleRate: SampleRateOption = .automatic
    var channels: ChannelOption = .preserve

    static let defaultBitrate = 256_000
}
