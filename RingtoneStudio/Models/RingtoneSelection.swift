import Foundation

/// A ringtone region expressed in source sample frames (`start` inclusive, `end` exclusive).
struct RingtoneSelection: Sendable, Equatable, Codable {
    var start: Int64
    var end: Int64
    var length: Int64 { end - start }
}

/// Enforces the selection rules shared by waveform handles, text fields and keyboard nudges.
///
/// Rules: `0 ≤ start < end ≤ totalFrames`, `minimum ≤ length ≤ maximum`.
/// Moving one boundary never moves the other; the moved boundary is clamped instead.
struct SelectionRules: Sendable, Equatable {
    static let minimumDuration: Double = 1
    static let maximumDuration: Double = 30

    let sampleRate: Double
    let totalFrames: Int64

    var minimumFrames: Int64 { min(totalFrames, TimeCode.frames(fromSeconds: Self.minimumDuration, sampleRate: sampleRate)) }
    var maximumFrames: Int64 { min(totalFrames, TimeCode.frames(fromSeconds: Self.maximumDuration, sampleRate: sampleRate)) }

    /// `true` when the source is long enough to produce a ringtone at all.
    var canProduceRingtone: Bool {
        totalFrames >= TimeCode.frames(fromSeconds: Self.minimumDuration, sampleRate: sampleRate)
    }

    /// Initial selection: starts at 0 and lasts the preferred duration (clamped to the rules).
    func defaultSelection(preferredDuration: Double) -> RingtoneSelection {
        let wanted = TimeCode.frames(fromSeconds: preferredDuration, sampleRate: sampleRate)
        let length = min(max(wanted, minimumFrames), maximumFrames)
        return RingtoneSelection(start: 0, end: length)
    }

    func isValid(_ s: RingtoneSelection) -> Bool {
        s.start >= 0 && s.end <= totalFrames && s.length >= minimumFrames && s.length <= maximumFrames
    }

    /// Repairs an arbitrary selection, preferring to keep `start`.
    func normalized(_ s: RingtoneSelection) -> RingtoneSelection {
        var start = min(max(0, s.start), totalFrames - minimumFrames)
        var length = min(max(s.end - start, minimumFrames), maximumFrames)
        if start + length > totalFrames { length = totalFrames - start }
        if length < minimumFrames { start = totalFrames - minimumFrames; length = minimumFrames }
        return RingtoneSelection(start: start, end: start + length)
    }

    /// Moves the start boundary; the end stays fixed.
    func settingStart(_ frame: Int64, in s: RingtoneSelection) -> RingtoneSelection {
        let lower = max(0, s.end - maximumFrames)
        let upper = s.end - minimumFrames
        return RingtoneSelection(start: min(max(frame, lower), upper), end: s.end)
    }

    /// Moves the end boundary; the start stays fixed.
    func settingEnd(_ frame: Int64, in s: RingtoneSelection) -> RingtoneSelection {
        let lower = s.start + minimumFrames
        let upper = min(totalFrames, s.start + maximumFrames)
        return RingtoneSelection(start: s.start, end: min(max(frame, lower), upper))
    }

    /// Changes the duration by moving the end (or the start, if the end would pass the source end).
    func settingLength(_ frames: Int64, in s: RingtoneSelection) -> RingtoneSelection {
        let length = min(max(frames, minimumFrames), maximumFrames)
        if s.start + length <= totalFrames {
            return RingtoneSelection(start: s.start, end: s.start + length)
        }
        return RingtoneSelection(start: totalFrames - length, end: totalFrames)
    }

    /// Moves the whole region, keeping its length.
    func moving(_ s: RingtoneSelection, toStart frame: Int64) -> RingtoneSelection {
        let start = min(max(0, frame), totalFrames - s.length)
        return RingtoneSelection(start: start, end: start + s.length)
    }

    /// Selection spanning two arbitrary frames (used when dragging out a new region).
    func spanning(_ a: Int64, _ b: Int64) -> RingtoneSelection {
        let lo = min(a, b), hi = max(a, b)
        return normalized(RingtoneSelection(start: lo, end: max(hi, lo + minimumFrames)))
    }

    func clampFrame(_ frame: Int64) -> Int64 { min(max(0, frame), totalFrames) }
}

/// Fine-tuning increments for selection boundaries.
enum NudgeStep: Int, CaseIterable, Identifiable, Sendable {
    case oneMillisecond = 1
    case tenMilliseconds = 10
    case hundredMilliseconds = 100
    case oneSecond = 1000

    var id: Int { rawValue }
    var milliseconds: Int64 { Int64(rawValue) }
    var label: String {
        switch self {
        case .oneMillisecond: "1 ms"
        case .tenMilliseconds: "10 ms"
        case .hundredMilliseconds: "100 ms"
        case .oneSecond: "1 s"
        }
    }
}
