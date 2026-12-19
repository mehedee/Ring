import Accelerate
import Foundation

/// Measured metrics. Optional values are omitted from the UI when they could not be measured.
struct AudioMetrics: Sendable, Equatable {
    var peakDBFS: Double
    var rmsDBFS: Double
    var crestFactorDB: Double
    /// Samples at or above full scale (|x| ≥ 1.0), i.e. samples that clip on output.
    var clippedSamples: Int
    var integratedLUFS: Double?
    var truePeakDBTP: Double?
    /// Pearson correlation between left and right; `nil` for mono.
    var stereoCorrelation: Double?
    var spectrum: [SpectrumPoint]
    var duration: Double
}

struct SpectrumPoint: Sendable, Equatable, Identifiable {
    var id: Double { frequency }
    let frequency: Double
    let levelDB: Double
}

protocol AudioAnalyzing: Sendable {
    func analyze(_ audio: PCMAudio) async -> AudioMetrics
}

struct AudioAnalysisService: AudioAnalyzing {
    @concurrent
    func analyze(_ audio: PCMAudio) async -> AudioMetrics {
        Self.analyzeSync(audio)
    }

    static func analyzeSync(_ audio: PCMAudio) -> AudioMetrics {
        let peak = Double(DSP.samplePeak(audio.channels))
        var sumSquares = 0.0
        var total = 0
        var clipped = 0
        for channel in audio.channels where !channel.isEmpty {
            sumSquares += Double(vDSP.sumOfSquares(channel))
            total += channel.count
            for v in channel where abs(v) >= 1 { clipped += 1 }
        }
        let rms = total > 0 ? (sumSquares / Double(total)).squareRoot() : 0
        let peakDB = DSP.linearToDB(peak)
        let rmsDB = DSP.linearToDB(rms)

        var correlation: Double?
        if audio.channelCount == 2 {
            let l = audio.channels[0], r = audio.channels[1]
            let lr = Double(vDSP.dot(l, r))
            let ll = Double(vDSP.sumOfSquares(l)), rr = Double(vDSP.sumOfSquares(r))
            if ll > 0, rr > 0 { correlation = lr / (ll * rr).squareRoot() }
        }

        return AudioMetrics(
            peakDBFS: peakDB,
            rmsDBFS: rmsDB,
            crestFactorDB: peakDB.isFinite && rmsDB.isFinite ? peakDB - rmsDB : 0,
            clippedSamples: clipped,
            integratedLUFS: Loudness.integrated(audio.channels, sampleRate: audio.sampleRate),
            truePeakDBTP: total > 0 ? TruePeak.dBTP(audio.channels) : nil,
            stereoCorrelation: correlation,
            spectrum: spectrum(audio),
            duration: audio.duration
        )
    }

    /// Long-term average spectrum of the mono mix: 4096-point Hann-windowed FFTs with 50 %
    /// overlap, power-averaged, then grouped into 1/6-octave bands from 20 Hz.
    static func spectrum(_ audio: PCMAudio) -> [SpectrumPoint] {
        let n = 4096
        let mono = audio.mapped(toChannels: 1).channels.first ?? []
        guard mono.count >= n, let fft = vDSP.FFT(log2n: vDSP_Length(12), radix: .radix2, ofType: DSPSplitComplex.self) else { return [] }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        var power = [Double](repeating: 0, count: n / 2)
        var frames = 0
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var start = 0
        while start + n <= mono.count {
            let windowed = vDSP.multiply(mono[start..<(start + n)], window)
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    guard let rb = rp.baseAddress, let ib = ip.baseAddress else { return }
                    var split = DSPSplitComplex(realp: rb, imagp: ib)
                    windowed.withUnsafeBytes { raw in
                        guard let complex = raw.bindMemory(to: DSPComplex.self).baseAddress else { return }
                        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(n / 2))
                    }
                    fft.forward(input: split, output: &split)
                }
            }
            for k in 0..<(n / 2) {
                power[k] += Double(real[k] * real[k] + imag[k] * imag[k])
            }
            frames += 1
            start += n / 2
        }
        guard frames > 0 else { return [] }
        // Normalise so a full-scale sine reads ≈ 0 dB (vDSP real FFT scales by 2; Hann gain 0.5).
        let norm = 1.0 / (Double(frames) * pow(Double(n) * 0.5, 2) * 4)
        let binHz = audio.sampleRate / Double(n)
        var points: [SpectrumPoint] = []
        var f = 20.0
        let step = pow(2, 1.0 / 6)
        let top = min(20_000, audio.sampleRate / 2)
        while f * step <= top {
            let lo = max(1, Int(f / binHz)), hi = max(lo + 1, Int(f * step / binHz))
            var sum = 0.0
            for k in lo..<min(hi, n / 2) { sum += power[k] }
            let level = 10 * log10(max(sum * norm, 1e-12))
            points.append(SpectrumPoint(frequency: (f * f * step).squareRoot(), levelDB: level))
            f *= step
        }
        return points
    }

    /// Audio-data size estimate for a given bitrate (container overhead excluded).
    static func estimatedAudioBytes(bitrate: Int, duration: Double) -> Int64 {
        Int64((Double(bitrate) * duration / 8).rounded())
    }
}
