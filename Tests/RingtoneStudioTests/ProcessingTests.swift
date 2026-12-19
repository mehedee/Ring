import Foundation
import Testing
@testable import Ringtone_Studio

struct FadeCurveTests {
    @Test(arguments: FadeCurve.allCases)
    func curvesAreAnchoredAndMonotonic(curve: FadeCurve) {
        #expect(curve.gain(0) == 0)
        #expect(abs(curve.gain(1) - 1) < 1e-12)
        var previous = -1.0
        for i in 0...1000 {
            let g = curve.gain(Double(i) / 1000)
            #expect(g >= previous - 1e-12)
            #expect((0...1).contains(g))
            previous = g
        }
    }

    @Test func curveShapesDiffer() {
        #expect(FadeCurve.linear.gain(0.5) == 0.5)
        #expect(FadeCurve.exponential.gain(0.5) < 0.2, "slow start")
        #expect(FadeCurve.logarithmic.gain(0.5) > 0.8, "fast start")
        #expect(abs(FadeCurve.sCurve.gain(0.5) - 0.5) < 1e-12)
        #expect(FadeCurve.sCurve.gain(0.1) < FadeCurve.linear.gain(0.1))
    }

    @Test func fadeLengthsNeverOverlap() {
        let fades = FadeSettings(fadeInEnabled: true, fadeInDuration: 2, fadeOutEnabled: true, fadeOutDuration: 2)
        let lengths = fades.frameLengths(regionFrames: 44_100 * 3, sampleRate: 44_100)
        #expect(lengths.fadeIn + lengths.fadeOut == 44_100 * 3)
        let defaults = FadeSettings()
        #expect(defaults.frameLengths(regionFrames: 44_100 * 29, sampleRate: 44_100) == (0, 88_200))
    }
}

struct ProcessingTests {
    let input = Fixtures.signal(seconds: 5, sampleRate: 44_100, channels: 2)

    @Test func defaultsMatchSpecification() {
        let fades = FadeSettings()
        #expect(!fades.fadeInEnabled)
        #expect(fades.fadeOutEnabled && fades.fadeOutDuration == 2 && fades.fadeOutCurve == .linear)
        let p = ProcessingSettings()
        #expect(p.preset == .originalFidelity && p.isBypass && p.gainDB == 0)
        #expect(!p.normalizationEnabled && p.targetLUFS == -12 && p.truePeakCeilingDB == -1)
        #expect(EncodingSettings().bitrate == 256_000 && EncodingSettings().profile == .iTunesPlusCompatible)
    }

    @Test func originalFidelityIsBitIdenticalOutsideFades() {
        let fades = FadeSettings() // 2 s linear fade-out only
        let result = AudioProcessingService.processSync(input, settings: .preset(.originalFidelity), fades: fades)
        let fadeStart = input.frameCount - 88_200
        for c in 0..<2 {
            #expect(Array(result.audio.channels[c][0..<fadeStart]) == Array(input.channels[c][0..<fadeStart]))
        }
        #expect(result.normalizationGainDB == 0 && result.notes.isEmpty)
    }

    @Test func originalFidelityWithoutFadesIsUnchanged() {
        var fades = FadeSettings()
        fades.fadeOutEnabled = false
        let result = AudioProcessingService.processSync(input, settings: .preset(.originalFidelity), fades: fades)
        #expect(result.audio == input)
    }

    @Test func fadeOutEndsInSilenceAndFadeInStartsFromSilence() {
        for curve in FadeCurve.allCases {
            let fades = FadeSettings(fadeInEnabled: true, fadeInDuration: 1, fadeInCurve: curve,
                                     fadeOutEnabled: true, fadeOutDuration: 2, fadeOutCurve: curve)
            let out = AudioProcessingService.processSync(input, settings: ProcessingSettings(), fades: fades).audio
            for c in 0..<2 {
                #expect(out.channels[c].first == 0)
                #expect(out.channels[c].last == 0)
                // Midway through the linear fade-out the gain is ≈ 0.5.
                if curve == .linear {
                    let i = input.frameCount - 44_100
                    let ratio = out.channels[c][i] / input.channels[c][i]
                    #expect(abs(ratio - 0.5) < 0.001)
                }
            }
        }
    }

    @Test func gainScalesByDecibels() {
        var settings = ProcessingSettings()
        settings.gainDB = 6
        var fades = FadeSettings()
        fades.fadeOutEnabled = false
        let out = AudioProcessingService.processSync(input, settings: settings, fades: fades).audio
        let factor = Float(pow(10, 6.0 / 20))
        #expect(abs(out.channels[0][1000] - input.channels[0][1000] * factor) < 1e-6)
    }

    @Test func gainIsQuantizedToHalfDecibels() {
        #expect(ProcessingSettings.roundedGain(3.26) == 3.5)
        #expect(ProcessingSettings.roundedGain(-20) == -12)
        #expect(ProcessingSettings.roundedGain(13) == 12)
    }

    @Test func clippingIsReported() {
        var settings = ProcessingSettings()
        settings.gainDB = 12
        let loud = Fixtures.sine(frequency: 440, amplitude: 0.9, seconds: 2, sampleRate: 44_100, channels: 1)
        let result = AudioProcessingService.processSync(loud, settings: settings, fades: FadeSettings())
        #expect(result.clips)
    }

    @Test func limiterHoldsCeilingWithoutClipping() {
        var settings = ProcessingSettings()
        settings.gainDB = 12
        settings.limiterEnabled = true
        settings.limiterCeilingDB = -1
        let loud = Fixtures.signal(seconds: 3, sampleRate: 48_000, channels: 2, amplitude: 0.9)
        var fades = FadeSettings()
        fades.fadeOutEnabled = false
        let result = AudioProcessingService.processSync(loud, settings: settings, fades: fades)
        #expect(!result.clips)
        #expect(DSP.linearToDB(Double(result.peak)) <= -1 + 1e-4)
        #expect(TruePeak.dBTP(result.audio.channels) <= -1 + 0.06)
    }

    @Test func normalizationReachesTargetWhenHeadroomAllows() {
        var settings = ProcessingSettings()
        settings.normalizationEnabled = true
        settings.targetLUFS = -20
        let quiet = Fixtures.sine(frequency: 1000, amplitude: 0.05, seconds: 5, sampleRate: 48_000, channels: 2)
        var fades = FadeSettings()
        fades.fadeOutEnabled = false
        let result = AudioProcessingService.processSync(quiet, settings: settings, fades: fades)
        let loudness = Loudness.integrated(result.audio.channels, sampleRate: 48_000) ?? 0
        #expect(abs(loudness - -20) < 0.05)
        #expect(result.notes.isEmpty)
    }

    @Test func normalizationRespectsTruePeakCeilingWithoutLimiter() {
        var settings = ProcessingSettings()
        settings.normalizationEnabled = true
        settings.targetLUFS = -8
        settings.truePeakCeilingDB = -1
        // Quiet tone with sparse transients: high crest factor, so the ceiling binds before the target.
        var spiky = Fixtures.sine(frequency: 1000, amplitude: 0.05, seconds: 5, sampleRate: 48_000, channels: 2)
        for c in 0..<2 { for i in stride(from: 1000, to: spiky.frameCount, by: 24_000) { spiky.channels[c][i] = 0.9 } }
        var fades = FadeSettings()
        fades.fadeOutEnabled = false
        let result = AudioProcessingService.processSync(spiky, settings: settings, fades: fades)
        #expect(TruePeak.dBTP(result.audio.channels) <= -1 + 0.01)
        #expect(!result.notes.isEmpty)
    }

    @Test func highPassAttenuatesSubBassAndPeakingMatchesGain() {
        let hp = BiquadCoefficients.highPass(frequency: 55, sampleRate: 44_100)
        #expect(abs(hp.magnitudeDB(at: 55, sampleRate: 44_100) - -3.01) < 0.05)
        #expect(hp.magnitudeDB(at: 20, sampleRate: 44_100) < -16)
        #expect(abs(hp.magnitudeDB(at: 1000, sampleRate: 44_100)) < 0.05)
        let peak = BiquadCoefficients.peaking(frequency: 250, gainDB: 2, q: 1, sampleRate: 44_100)
        #expect(abs(peak.magnitudeDB(at: 250, sampleRate: 44_100) - 2) < 0.001)
    }

    @Test func iPhonePresetMatchesSpecificationTable() {
        let s = ProcessingSettings.preset(.iPhoneSpeaker)
        #expect(s.eqEnabled && s.highPassEnabled && s.highPassFrequency == 55)
        let gains = Dictionary(uniqueKeysWithValues: s.bands.map { ($0.frequency, $0.gainDB) })
        #expect(gains == [80: -2, 180: 1.5, 250: 2, 400: 1, 1000: 0, 2500: 1, 4000: 1, 16000: -1])
        #expect(!s.normalizationEnabled && !s.limiterEnabled && s.gainDB == 0)
    }

    @Test func eqProcessingChangesSignalOnlyWhenEnabled() {
        var fades = FadeSettings()
        fades.fadeOutEnabled = false
        let eq = AudioProcessingService.processSync(input, settings: .preset(.iPhoneSpeaker), fades: fades).audio
        #expect(eq != input)
        var flat = ProcessingSettings.preset(.iPhoneSpeaker)
        flat.eqEnabled = false
        #expect(AudioProcessingService.processSync(input, settings: flat, fades: fades).audio == input)
    }

    @Test func channelMapping() {
        let mono = input.mapped(toChannels: 1)
        #expect(mono.channelCount == 1)
        #expect(abs(mono.channels[0][123] - (input.channels[0][123] + input.channels[1][123]) / 2) < 1e-7)
        let stereo = mono.mapped(toChannels: 2)
        #expect(stereo.channels[0] == stereo.channels[1])
    }
}
