import Foundation

/// Converts between sample frames, milliseconds and the `HH:MM:SS.mmm` notation.
///
/// Selection state is kept in integer sample frames; milliseconds are only the
/// display/editing unit. Conversions round to the nearest frame/millisecond.
enum TimeCode {
    static func milliseconds(fromFrames frames: Int64, sampleRate: Double) -> Int64 {
        Int64((Double(frames) * 1000 / sampleRate).rounded())
    }

    static func frames(fromMilliseconds ms: Int64, sampleRate: Double) -> Int64 {
        Int64((Double(ms) * sampleRate / 1000).rounded())
    }

    static func frames(fromSeconds seconds: Double, sampleRate: Double) -> Int64 {
        Int64((seconds * sampleRate).rounded())
    }

    /// Formats milliseconds as `HH:MM:SS.mmm`.
    static func format(milliseconds: Int64) -> String {
        let clamped = max(0, milliseconds)
        let ms = clamped % 1000
        let totalSeconds = clamped / 1000
        let s = totalSeconds % 60
        let m = (totalSeconds / 60) % 60
        let h = totalSeconds / 3600
        return String(format: "%02lld:%02lld:%02lld.%03lld", h, m, s, ms)
    }

    static func format(frames: Int64, sampleRate: Double) -> String {
        format(milliseconds: milliseconds(fromFrames: frames, sampleRate: sampleRate))
    }

    static func format(seconds: Double) -> String {
        format(milliseconds: Int64((seconds * 1000).rounded()))
    }

    /// Compact label for rulers and the header, e.g. `5:48.212` or `0:01.5`.
    static func compact(seconds: Double, fractionDigits: Int = 3) -> String {
        let value = max(0, seconds)
        let minutes = Int(value / 60)
        let rest = value - Double(minutes * 60)
        let width = fractionDigits > 0 ? fractionDigits + 3 : 2
        let secs = String(format: "%0\(width).\(fractionDigits)f", rest)
        if minutes >= 60 {
            return String(format: "%d:%02d:", minutes / 60, minutes % 60) + secs
        }
        return "\(minutes):" + secs
    }

    /// Parses `HH:MM:SS.mmm`, `MM:SS.mmm`, `SS.mmm` or `SS` into milliseconds.
    /// Returns `nil` for malformed input or out-of-range minute/second fields.
    static func parseMilliseconds(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count) else { return nil }

        let secondsPart = parts[parts.count - 1]
        let secComponents = secondsPart.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(secComponents.count),
              !secComponents[0].isEmpty,
              secComponents[0].allSatisfy(\.isNumber),
              let seconds = Int64(secComponents[0]) else { return nil }

        var millis: Int64 = 0
        if secComponents.count == 2 {
            let frac = secComponents[1]
            guard !frac.isEmpty, frac.count <= 3, frac.allSatisfy(\.isNumber),
                  let value = Int64(frac) else { return nil }
            millis = value * Int64(pow(10.0, Double(3 - frac.count)))
        }

        var minutes: Int64 = 0
        var hours: Int64 = 0
        if parts.count >= 2 {
            let minText = parts[parts.count - 2]
            guard !minText.isEmpty, minText.allSatisfy(\.isNumber), let value = Int64(minText) else { return nil }
            minutes = value
            guard seconds < 60 else { return nil }
        }
        if parts.count == 3 {
            let hourText = parts[0]
            guard !hourText.isEmpty, hourText.allSatisfy(\.isNumber), let value = Int64(hourText) else { return nil }
            hours = value
            guard minutes < 60 else { return nil }
        }
        return ((hours * 60 + minutes) * 60 + seconds) * 1000 + millis
    }
}
