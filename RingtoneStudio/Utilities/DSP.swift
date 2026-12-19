import Accelerate
import Foundation

/// Normalised second-order section: y = b0·x + b1·x₋₁ + b2·x₋₂ − a1·y₋₁ − a2·y₋₂.
struct BiquadCoefficients: Sendable, Equatable {
    var b0, b1, b2, a1, a2: Double

    /// RBJ Audio-EQ-Cookbook peaking filter.
    static func peaking(frequency: Double, gainDB: Double, q: Double, sampleRate: Double) -> BiquadCoefficients {
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cw = cos(w0)
        let a0 = 1 + alpha / a
        return BiquadCoefficients(
            b0: (1 + alpha * a) / a0, b1: (-2 * cw) / a0, b2: (1 - alpha * a) / a0,
            a1: (-2 * cw) / a0, a2: (1 - alpha / a) / a0)
    }

    /// RBJ second-order high-pass (Butterworth when q = 1/√2).
    static func highPass(frequency: Double, q: Double = 1 / 2.0.squareRoot(), sampleRate: Double) -> BiquadCoefficients {
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cw = cos(w0)
        let a0 = 1 + alpha
        return BiquadCoefficients(
            b0: ((1 + cw) / 2) / a0, b1: (-(1 + cw)) / a0, b2: ((1 + cw) / 2) / a0,
            a1: (-2 * cw) / a0, a2: (1 - alpha) / a0)
    }

    /// Magnitude response in dB at `frequency` (used for tests and the EQ curve display).
    func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let (c1, s1, c2, s2) = (cos(w), sin(w), cos(2 * w), sin(2 * w))
        let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
        let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
        return 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di))
    }
}

enum DSP {
    /// Runs a cascade of biquads over one channel in place using vDSP.
    static func applyBiquads(_ sections: [BiquadCoefficients], to samples: inout [Float]) {
        guard !sections.isEmpty, !samples.isEmpty else { return }
        let coefficients = sections.flatMap { [$0.b0, $0.b1, $0.b2, $0.a1, $0.a2] }
        guard let setup = vDSP_biquad_CreateSetup(coefficients, vDSP_Length(sections.count)) else { return }
        defer { vDSP_biquad_DestroySetup(setup) }
        var delay = [Float](repeating: 0, count: 2 * sections.count + 2)
        let input = samples
        let n = vDSP_Length(samples.count)
        input.withUnsafeBufferPointer { src in
            samples.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                vDSP_biquad(setup, &delay, s, 1, d, 1, n)
            }
        }
    }

    static func scale(_ samples: inout [Float], by factor: Float) {
        guard factor != 1 else { return }
        vDSP.multiply(factor, samples, result: &samples)
    }

    static func dbToLinear(_ db: Double) -> Double { pow(10, db / 20) }
    static func linearToDB(_ value: Double) -> Double { value > 0 ? 20 * log10(value) : -.infinity }

    static func samplePeak(_ channels: [[Float]]) -> Float {
        channels.reduce(0) { max($0, $1.isEmpty ? 0 : vDSP.maximumMagnitude($1)) }
    }
}

// MARK: - ITU-R BS.1770-4 loudness

enum Loudness {
    /// K-weighting (pre-filter shelf + RLB high-pass) for any sample rate, using the
    /// analogue-prototype parameters popularised by libebur128.
    static func kWeighting(sampleRate fs: Double) -> [BiquadCoefficients] {
        var f0 = 1681.974450955533
        let g = 3.999843853973347
        var q = 0.7071752369554196
        var k = tan(Double.pi * f0 / fs)
        let vh = pow(10, g / 20)
        let vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let shelf = BiquadCoefficients(
            b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
            a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        f0 = 38.13547087602444
        q = 0.5003270373238773
        k = tan(Double.pi * f0 / fs)
        a0 = 1 + k / q + k * k
        let highPass = BiquadCoefficients(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        return [shelf, highPass]
    }

    /// Gated integrated loudness in LUFS (400 ms blocks, 75 % overlap, −70 LUFS absolute
    /// and −10 LU relative gates). Returns `nil` if no block passes the gates or the
    /// signal is shorter than one block. Channel weights are 1.0 (mono/stereo).
    static func integrated(_ channels: [[Float]], sampleRate: Double) -> Double? {
        let frames = channels.first?.count ?? 0
        let block = Int((0.4 * sampleRate).rounded())
        let hop = Int((0.1 * sampleRate).rounded())
        guard frames >= block, block > 0, hop > 0 else { return nil }
        let filters = kWeighting(sampleRate: sampleRate)
        let weighted: [[Double]] = channels.map { channel in
            var x = channel
            DSP.applyBiquads(filters, to: &x)
            // Prefix sums of squares (Double) for O(1) block energy.
            var prefix = [Double](repeating: 0, count: x.count + 1)
            for i in 0..<x.count { prefix[i + 1] = prefix[i] + Double(x[i]) * Double(x[i]) }
            return prefix
        }
        var energies: [Double] = []
        var start = 0
        while start + block <= frames {
            var sum = 0.0
            for prefix in weighted { sum += (prefix[start + block] - prefix[start]) / Double(block) }
            energies.append(sum)
            start += hop
        }
        func lufs(_ e: Double) -> Double { -0.691 + 10 * log10(e) }
        let absGated = energies.filter { $0 > 0 && lufs($0) > -70 }
        guard !absGated.isEmpty else { return nil }
        let relative = lufs(absGated.reduce(0, +) / Double(absGated.count)) - 10
        let gated = absGated.filter { lufs($0) > relative }
        guard !gated.isEmpty else { return nil }
        return lufs(gated.reduce(0, +) / Double(gated.count))
    }
}

// MARK: - True peak (4× oversampling, BS.1770-4 Annex 2 method)

enum TruePeak {
    static let factor = 4
    static let tapsPerPhase = 32

    /// Polyphase windowed-sinc interpolation filter (Kaiser β = 9), one array per phase.
    static let phases: [[Float]] = {
        let length = factor * tapsPerPhase
        let center = Double(length - 1) / 2
        let beta = 9.0
        func i0(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0, k = 1.0
            while term > 1e-12 * sum {
                term *= (x / (2 * k)) * (x / (2 * k))
                sum += term
                k += 1
            }
            return sum
        }
        let cutoff = 0.95 / Double(factor) // relative to the oversampled rate's Nyquist band
        var h = [Double](repeating: 0, count: length)
        for n in 0..<length {
            let t = Double(n) - center
            let sinc = t == 0 ? 1 : sin(Double.pi * cutoff * t) / (Double.pi * cutoff * t)
            let r = 2 * Double(n) / Double(length - 1) - 1
            h[n] = cutoff * sinc * i0(beta * (1 - r * r).squareRoot()) / i0(beta)
        }
        return (0..<factor).map { p in
            // Each phase gets unity DC gain so flat signals keep their level.
            let taps = stride(from: p, to: length, by: factor).map { h[$0] }
            let sum = taps.reduce(0, +)
            // Reverse for vDSP_conv, which correlates.
            return taps.reversed().map { Float($0 / sum) }
        }
    }()

    /// Maximum absolute inter-sample value across channels (linear).
    static func peak(_ channels: [[Float]]) -> Float {
        var result: Float = DSP.samplePeak(channels)
        let p = tapsPerPhase
        for channel in channels where !channel.isEmpty {
            let padded = [Float](repeating: 0, count: p - 1) + channel + [Float](repeating: 0, count: p - 1)
            let outCount = channel.count + p - 1
            var out = [Float](repeating: 0, count: outCount)
            for taps in phases {
                padded.withUnsafeBufferPointer { a in
                    taps.withUnsafeBufferPointer { f in
                        out.withUnsafeMutableBufferPointer { c in
                            guard let ab = a.baseAddress, let fb = f.baseAddress, let cb = c.baseAddress else { return }
                            vDSP_conv(ab, 1, fb, 1, cb, 1, vDSP_Length(outCount), vDSP_Length(p))
                        }
                    }
                }
                result = max(result, vDSP.maximumMagnitude(out))
            }
        }
        return result
    }

    static func dBTP(_ channels: [[Float]]) -> Double { DSP.linearToDB(Double(peak(channels))) }
}

// MARK: - Lookahead peak limiter

enum PeakLimiter {
    /// Brick-wall sample-peak limiter. A sliding minimum over the lookahead window followed
    /// by a box filter of the same length guarantees |output| ≤ ceiling without clipping,
    /// while ramping gain smoothly over `lookahead` (attack) and releasing exponentially.
    static func process(_ channels: inout [[Float]], sampleRate: Double, ceilingDB: Double,
                        lookahead: Double = 0.0015, release: Double = 0.08) {
        let frames = channels.first?.count ?? 0
        guard frames > 0 else { return }
        let ceiling = Float(DSP.dbToLinear(ceilingDB))
        let l = max(1, Int(lookahead * sampleRate))
        // Required gain per frame.
        var required = [Float](repeating: 1, count: frames + l)
        for i in 0..<frames {
            var peak: Float = 0
            for c in channels.indices { peak = max(peak, abs(channels[c][i])) }
            if peak > ceiling { required[i] = ceiling / peak }
        }
        // Sliding minimum over the last l samples (backward window), with release.
        let releaseCoeff = Float(1 - exp(-1 / (release * sampleRate)))
        var minimum = [Float](repeating: 1, count: frames + l)
        var deque: [Int] = []
        var head = 0
        var released: Float = 1
        for k in 0..<(frames + l) {
            while deque.count > head, let last = deque.last, required[last] >= required[k] { deque.removeLast() }
            deque.append(k)
            if deque[head] <= k - l { head += 1 }
            let m = required[deque[head]]
            released = min(m, released + (1 - released) * releaseCoeff)
            minimum[k] = released
            if head > 4096 { deque.removeFirst(head); head = 0 }
        }
        // Box filter of length l; gain for sample d is the average of minimum[d … d+l-1].
        var running: Float = 0
        for k in 0..<l { running += minimum[k] }
        for d in 0..<frames {
            let g = min(running / Float(l), 1)
            if g < 1 { for c in channels.indices { channels[c][d] *= g } }
            running += minimum[d + l] - minimum[d]
            // Float accumulation guard: never exceed the exact minimum bound.
        }
        // Numerical safety: hard-guarantee the ceiling after smoothing.
        for c in channels.indices {
            for i in 0..<frames where abs(channels[c][i]) > ceiling {
                channels[c][i] = channels[c][i] > 0 ? ceiling : -ceiling
            }
        }
    }
}
