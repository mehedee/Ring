import Foundation

/// Human-readable formatting helpers shared by views and reports.
enum AudioFormatting {
    static func sampleRate(_ rate: Double) -> String {
        let khz = rate / 1000
        if khz.rounded() == khz { return "\(Int(khz)) kHz" }
        return String(format: "%.1f kHz", khz)
    }

    static func channels(_ count: Int) -> String {
        switch count {
        case 1: return "Mono"
        case 2: return "Stereo"
        default: return "\(count) channels"
        }
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func bitrate(_ bps: Int) -> String {
        "\(Int((Double(bps) / 1000).rounded())) kbps"
    }

    static func decibels(_ value: Double, unit: String = "dB", digits: Int = 1) -> String {
        guard value.isFinite else { return "−∞ \(unit)" }
        let text = String(format: "%.\(digits)f", value)
        return (text.hasPrefix("-") ? "−" + text.dropFirst() : text) + " \(unit)"
    }
}
