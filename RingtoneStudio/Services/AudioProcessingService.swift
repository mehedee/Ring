import AVFoundation
import Accelerate

/// Output of the processing pipeline plus what it actually did.
struct ProcessingResult: Sendable, Equatable {
    var audio: PCMAudio
    /// Gain applied by loudness normalization (0 when disabled).
    var normalizationGainDB: Double = 0
    /// Human-readable notes, e.g. when normalization was held back by the true-peak ceiling.
    var notes: [String] = []
    /// Sample peak after processing (linear).
    var peak: Float = 0
    /// `true` when any sample reaches or exceeds 0 dBFS and would clip on output.
    var clips: Bool { peak >= 1 }
}

protocol AudioProcessing: Sendable {
    func decode(url: URL, selection: RingtoneSelection) async throws -> PCMAudio
    func process(_ audio: PCMAudio, settings: ProcessingSettings, fades: FadeSettings) async -> ProcessingResult
}

/// Pipeline: trimmed Float32 PCM → EQ → gain → loudness normalization → limiter → fades.
/// With the Original Fidelity preset every stage except the fades is skipped, so samples
/// outside the fade regions are bit-identical to the decoded source.
struct AudioProcessingService: AudioProcessing {
    @concurrent
    func decode(url: URL, selection: RingtoneSelection) async throws -> PCMAudio {
        try Self.decodeSync(url: url, selection: selection)
    }

    @concurrent
    func process(_ audio: PCMAudio, settings: ProcessingSettings, fades: FadeSettings) async -> ProcessingResult {
        Self.processSync(audio, settings: settings, fades: fades)
    }

    /// Sample-accurate decode of `[start, end)` to Float32 at the source rate.
    static func decodeSync(url: URL, selection: RingtoneSelection) throws -> PCMAudio {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            throw AudioError.decodingFailed(error.localizedDescription)
        }
        let start = min(max(0, selection.start), file.length)
        let frames = min(selection.length, file.length - start)
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)) else {
            throw AudioError.decodingFailed("The selection is outside the audio file.")
        }
        file.framePosition = start
        do { try file.read(into: buffer, frameCount: AVAudioFrameCount(frames)) } catch {
            throw AudioError.decodingFailed(error.localizedDescription)
        }
        guard Int64(buffer.frameLength) == frames, let pcm = PCMAudio(buffer: buffer) else {
            throw AudioError.decodingFailed("Expected \(frames) frames, decoded \(buffer.frameLength).")
        }
        return pcm
    }

    static func processSync(_ input: PCMAudio, settings: ProcessingSettings, fades: FadeSettings) -> ProcessingResult {
        var audio = input
        var result = ProcessingResult(audio: input)

        if settings.hasActiveEQ {
            let sections = eqSections(settings, sampleRate: audio.sampleRate)
            for c in audio.channels.indices { DSP.applyBiquads(sections, to: &audio.channels[c]) }
        }

        if settings.gainDB != 0 {
            let factor = Float(DSP.dbToLinear(settings.gainDB))
            for c in audio.channels.indices { DSP.scale(&audio.channels[c], by: factor) }
        }

        if settings.normalizationEnabled {
            if let loudness = Loudness.integrated(audio.channels, sampleRate: audio.sampleRate) {
                var gain = settings.targetLUFS - loudness
                if !settings.limiterEnabled {
                    let truePeak = TruePeak.dBTP(audio.channels)
                    if truePeak + gain > settings.truePeakCeilingDB {
                        let limited = settings.truePeakCeilingDB - truePeak
                        result.notes.append(String(format: "Normalization reduced from %+.1f dB to %+.1f dB to respect the %.1f dBTP ceiling (enable the limiter to reach the target).", gain, limited, settings.truePeakCeilingDB))
                        gain = limited
                    }
                }
                let factor = Float(DSP.dbToLinear(gain))
                for c in audio.channels.indices { DSP.scale(&audio.channels[c], by: factor) }
                result.normalizationGainDB = gain
            } else {
                result.notes.append("Normalization skipped: the selection is too quiet or too short to measure.")
            }
        }

        if settings.limiterEnabled {
            let ceiling = settings.normalizationEnabled
                ? min(settings.limiterCeilingDB, settings.truePeakCeilingDB) : settings.limiterCeilingDB
            PeakLimiter.process(&audio.channels, sampleRate: audio.sampleRate, ceilingDB: ceiling)
            // The limiter is sample-peak; trim any remaining inter-sample overshoot.
            let tp = TruePeak.dBTP(audio.channels)
            if tp > ceiling + 0.05 {
                let factor = Float(DSP.dbToLinear(ceiling - tp))
                for c in audio.channels.indices { DSP.scale(&audio.channels[c], by: factor) }
                result.notes.append(String(format: "Applied %.2f dB trim to keep true peak under %.1f dBTP.", ceiling - tp, ceiling))
            }
        }

        applyFades(&audio, fades: fades)
        result.audio = audio
        result.peak = DSP.samplePeak(audio.channels)
        return result
    }

    static func eqSections(_ settings: ProcessingSettings, sampleRate: Double) -> [BiquadCoefficients] {
        var sections: [BiquadCoefficients] = []
        if settings.highPassEnabled {
            sections.append(.highPass(frequency: settings.highPassFrequency, sampleRate: sampleRate))
        }
        for band in settings.bands where band.gainDB != 0 && band.frequency < sampleRate / 2 * 0.95 {
            sections.append(.peaking(frequency: band.frequency, gainDB: band.gainDB, q: band.q, sampleRate: sampleRate))
        }
        return sections
    }

    /// Applies fade-in from the first sample (gain 0) and fade-out ending at the last sample (gain 0).
    static func applyFades(_ audio: inout PCMAudio, fades: FadeSettings) {
        let frames = audio.frameCount
        let (fin, fout) = fades.frameLengths(regionFrames: Int64(frames), sampleRate: audio.sampleRate)
        if fin > 0 {
            let n = Int(fin)
            let gains = (0..<n).map { Float(fades.fadeInCurve.gain(Double($0) / Double(n))) }
            for c in audio.channels.indices {
                audio.channels[c].withUnsafeMutableBufferPointer { p in
                    for i in 0..<n { p[i] *= gains[i] }
                }
            }
        }
        if fout > 0 {
            let n = Int(fout)
            let offset = frames - n
            let gains = (0..<n).map { Float(fades.fadeOutCurve.gain(1 - Double($0 + 1) / Double(n))) }
            for c in audio.channels.indices {
                audio.channels[c].withUnsafeMutableBufferPointer { p in
                    for i in 0..<n { p[offset + i] *= gains[i] }
                }
            }
        }
    }
}
