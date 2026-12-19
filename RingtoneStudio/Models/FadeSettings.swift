import Foundation

/// Fade gain curves. Each maps normalised position `x ∈ [0, 1]` to amplitude gain,
/// with `gain(0) == 0` and `gain(1) == 1` exactly.
enum FadeCurve: String, CaseIterable, Identifiable, Codable, Sendable {
    case linear
    case exponential
    case logarithmic
    case sCurve

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .linear: "Linear"
        case .exponential: "Exponential"
        case .logarithmic: "Logarithmic"
        case .sCurve: "Smooth S-curve"
        }
    }

    /// Steepness of the exponential/logarithmic pair (≈ 43 dB of range over the fade).
    private static let k = 5.0

    func gain(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        switch self {
        case .linear:
            return t
        case .exponential:
            // Slow start, fast finish (perceptually "late" fade-in).
            return (exp(Self.k * t) - 1) / (exp(Self.k) - 1)
        case .logarithmic:
            // Inverse of the exponential curve: fast start, slow finish.
            return log(1 + (exp(Self.k) - 1) * t) / Self.k
        case .sCurve:
            return 0.5 - 0.5 * cos(.pi * t)
        }
    }
}

/// Independent fade-in / fade-out configuration applied inside the selected region.
struct FadeSettings: Sendable, Equatable, Codable {
    var fadeInEnabled: Bool = false
    var fadeInDuration: Double = 1
    var fadeInCurve: FadeCurve = .linear
    var fadeOutEnabled: Bool = true
    var fadeOutDuration: Double = 2
    var fadeOutCurve: FadeCurve = .linear

    static let maximumDuration: Double = 15

    /// Fade lengths in frames for a region, clamped so fades never overlap.
    func frameLengths(regionFrames: Int64, sampleRate: Double) -> (fadeIn: Int64, fadeOut: Int64) {
        var fin = fadeInEnabled ? TimeCode.frames(fromSeconds: max(0, fadeInDuration), sampleRate: sampleRate) : 0
        var fout = fadeOutEnabled ? TimeCode.frames(fromSeconds: max(0, fadeOutDuration), sampleRate: sampleRate) : 0
        fin = min(fin, regionFrames)
        fout = min(fout, regionFrames)
        if fin + fout > regionFrames {
            let scale = Double(regionFrames) / Double(fin + fout)
            fin = Int64(Double(fin) * scale)
            fout = regionFrames - fin
        }
        return (fin, fout)
    }
}
