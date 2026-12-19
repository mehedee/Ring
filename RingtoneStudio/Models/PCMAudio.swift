import AVFoundation

/// Deinterleaved Float32 PCM held as value-type arrays so it can cross concurrency domains.
struct PCMAudio: Sendable, Equatable {
    var channels: [[Float]]
    var sampleRate: Double

    var channelCount: Int { channels.count }
    var frameCount: Int { channels.first?.count ?? 0 }
    var duration: Double { Double(frameCount) / sampleRate }

    init(channels: [[Float]], sampleRate: Double) {
        self.channels = channels
        self.sampleRate = sampleRate
    }

    /// Copies an `AVAudioPCMBuffer` (Float32 deinterleaved) into value storage.
    init?(buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        let count = Int(buffer.format.channelCount)
        channels = (0..<count).map { Array(UnsafeBufferPointer(start: data[$0], count: frames)) }
        sampleRate = buffer.format.sampleRate
    }

    /// Creates a playable `AVAudioPCMBuffer` copy.
    func makeBuffer() -> AVAudioPCMBuffer? {
        guard channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channelCount)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(frameCount, 1))),
              let data = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        for (index, samples) in channels.enumerated() {
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                data[index].update(from: base, count: frameCount)
            }
        }
        return buffer
    }

    /// Converts channel layout for encoding: mono = average of channels, stereo from mono = duplicate.
    func mapped(toChannels target: Int) -> PCMAudio {
        guard target != channelCount, channelCount > 0 else { return self }
        if target == 1 {
            var mix = [Float](repeating: 0, count: frameCount)
            let scale = 1 / Float(channelCount)
            for channel in channels {
                for i in 0..<frameCount { mix[i] += channel[i] * scale }
            }
            return PCMAudio(channels: [mix], sampleRate: sampleRate)
        }
        if channelCount == 1 {
            return PCMAudio(channels: Array(repeating: channels[0], count: target), sampleRate: sampleRate)
        }
        // More channels than requested: keep the front left/right pair.
        return PCMAudio(channels: Array(channels.prefix(target)), sampleRate: sampleRate)
    }
}
