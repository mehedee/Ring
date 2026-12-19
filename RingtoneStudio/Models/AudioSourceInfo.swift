import Foundation

/// Describes an imported source file as reported by the native audio frameworks.
///
/// Values are measured from the file, never inferred: `bitDepth` is only set for
/// PCM or lossless sources, because the decoded PCM bit depth of a lossy file says
/// nothing about the original master.
struct AudioSourceInfo: Sendable, Equatable {
    let url: URL
    let fileName: String
    /// Container, e.g. "MPEG Layer 3", "WAVE", "Apple MPEG-4 Audio".
    let containerFormat: String
    /// Codec, e.g. "MP3", "AAC", "ALAC", "FLAC", "Linear PCM".
    let codec: String
    let isLossless: Bool
    let sampleRate: Double
    let channelCount: Int
    /// Exact number of decodable sample frames (priming/padding already removed).
    let frameCount: Int64
    let fileSize: Int64
    /// Average audio data rate in bits per second, when it can be measured.
    let bitrate: Int?
    /// `true`/`false` for MP3 when packet sizes were scanned; `nil` when unknown or not meaningful.
    let isVariableBitrate: Bool?
    /// Source bit depth for PCM/lossless sources only; `nil` for lossy sources.
    let bitDepth: Int?
    /// Simple artist/title tags carried into the ringtone where appropriate.
    let title: String?
    let artist: String?

    var duration: TimeInterval { Double(frameCount) / sampleRate }

    /// e.g. "MP3 · 117 kbps VBR · 44.1 kHz · Stereo"
    var qualitySummary: String {
        var parts = [codec]
        if let bitrate, !isLossless {
            parts.append(AudioFormatting.bitrate(bitrate) + (isVariableBitrate == true ? " VBR" : ""))
        }
        if let bitDepth { parts.append("\(bitDepth)-bit") }
        parts.append(AudioFormatting.sampleRate(sampleRate))
        parts.append(AudioFormatting.channels(channelCount))
        return parts.joined(separator: " · ")
    }

    var bitDepthDescription: String {
        if let bitDepth { return "\(bitDepth)-bit" }
        return isLossless ? "Not reported" : "n/a (lossy source)"
    }

    var bitrateDescription: String {
        guard let bitrate else { return "Unknown" }
        let kbps = "\(Int((Double(bitrate) / 1000).rounded())) kbps"
        switch isVariableBitrate {
        case .some(true): return "\(kbps) average (VBR)"
        case .some(false): return "\(kbps) (CBR)"
        case .none: return isLossless ? kbps : "\(kbps) average"
        }
    }
}
