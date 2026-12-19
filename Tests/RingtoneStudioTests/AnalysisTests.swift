import Foundation
import Testing
@testable import Ringtone_Studio

/// Reference-signal checks for the loudness and true-peak meters. LUFS/dBTP are only shown
/// in the app because these pass.
struct AnalysisTests {
    /// EBU Tech 3341 case 1: stereo 1 kHz sine at −23 dBFS → −23.0 LUFS (±0.1).
    @Test(arguments: [44_100.0, 48_000.0])
    func ebuTech3341Case1(sampleRate: Double) throws {
        let amplitude = pow(10, -23.0 / 20)
        let audio = Fixtures.sine(frequency: 1000, amplitude: amplitude, seconds: 20, sampleRate: sampleRate, channels: 2)
        let lufs = try #require(Loudness.integrated(audio.channels, sampleRate: sampleRate))
        #expect(abs(lufs - -23) <= 0.1, "measured \(lufs)")
    }

    /// EBU Tech 3341 case 2: −33 dBFS → −33.0 LUFS.
    @Test func ebuTech3341Case2() throws {
        let audio = Fixtures.sine(frequency: 1000, amplitude: pow(10, -33.0 / 20), seconds: 20, sampleRate: 48_000, channels: 2)
        let lufs = try #require(Loudness.integrated(audio.channels, sampleRate: 48_000))
        #expect(abs(lufs - -33) <= 0.1)
    }

    /// Gating: 10 s at −36 dBFS + 60 s at −23 dBFS + 10 s at −36 dBFS → −23 LUFS (Tech 3341 case 3 shape).
    @Test func relativeGateIgnoresQuietParts() throws {
        let fs = 48_000.0
        let quiet = Fixtures.sine(frequency: 1000, amplitude: pow(10, -36.0 / 20), seconds: 10, sampleRate: fs, channels: 2)
        let loud = Fixtures.sine(frequency: 1000, amplitude: pow(10, -23.0 / 20), seconds: 60, sampleRate: fs, channels: 2)
        let joined = (0..<2).map { quiet.channels[$0] + loud.channels[$0] + quiet.channels[$0] }
        let lufs = try #require(Loudness.integrated(joined, sampleRate: fs))
        #expect(abs(lufs - -23) <= 0.1, "measured \(lufs)")
    }

    @Test func silenceHasNoLoudness() {
        let silent = PCMAudio(channels: [[Float](repeating: 0, count: 96_000)], sampleRate: 48_000)
        #expect(Loudness.integrated(silent.channels, sampleRate: 48_000) == nil)
    }

    /// fs/4 sine with 45° phase: every sample is ±0.7071 (−3.01 dBFS) but the waveform peaks at 1.0.
    @Test func truePeakFindsInterSamplePeaks() {
        let audio = Fixtures.sine(frequency: 12_000, amplitude: 1, seconds: 1, sampleRate: 48_000, channels: 1, phase: .pi / 4)
        let samplePeak = DSP.linearToDB(Double(DSP.samplePeak(audio.channels)))
        let truePeak = TruePeak.dBTP(audio.channels)
        #expect(abs(samplePeak - -3.01) < 0.01)
        #expect(abs(truePeak) < 0.2, "measured \(truePeak) dBTP")
    }

    @Test func truePeakEqualsSamplePeakForLowFrequencies() {
        let audio = Fixtures.sine(frequency: 100, amplitude: 0.5, seconds: 1, sampleRate: 44_100, channels: 1)
        #expect(abs(TruePeak.dBTP(audio.channels) - DSP.linearToDB(0.5)) < 0.05)
    }

    @Test func basicMetrics() throws {
        let audio = Fixtures.sine(frequency: 1000, amplitude: 0.5, seconds: 2, sampleRate: 48_000, channels: 2)
        let m = AudioAnalysisService.analyzeSync(audio)
        #expect(abs(m.peakDBFS - -6.02) < 0.01)
        #expect(abs(m.rmsDBFS - -9.03) < 0.02)
        #expect(abs(m.crestFactorDB - 3.01) < 0.03)
        #expect(m.clippedSamples == 0)
        #expect(abs(try #require(m.stereoCorrelation) - 1) < 1e-6)
        let peakBand = try #require(m.spectrum.max { $0.levelDB < $1.levelDB })
        #expect(peakBand.frequency > 890 && peakBand.frequency < 1120, "spectrum peak at \(peakBand.frequency) Hz")
    }

    @Test func invertedChannelsCorrelateNegatively() throws {
        let left = Fixtures.sine(frequency: 440, amplitude: 0.5, seconds: 1, sampleRate: 44_100, channels: 1).channels[0]
        let audio = PCMAudio(channels: [left, left.map { -$0 }], sampleRate: 44_100)
        #expect(abs(try #require(AudioAnalysisService.analyzeSync(audio).stereoCorrelation) + 1) < 1e-6)
        let mono = PCMAudio(channels: [left], sampleRate: 44_100)
        #expect(AudioAnalysisService.analyzeSync(mono).stereoCorrelation == nil)
    }

    @Test func clippingIsCounted() {
        let audio = PCMAudio(channels: [[0.2, 1.0, -1.2, 0.99, 1.5]], sampleRate: 44_100)
        #expect(AudioAnalysisService.analyzeSync(audio).clippedSamples == 3)
    }
}
