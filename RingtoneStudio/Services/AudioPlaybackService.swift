import AVFoundation

/// What is currently scheduled on the player, and how player time maps onto the source timeline.
enum PlaybackContent: Equatable {
    /// Streaming a region of the source file (never fully loaded into memory).
    case sourceSegment(start: Int64, end: Int64)
    /// A ≤30 s in-memory buffer (original selection, processed ringtone) placed at `timelineStart`.
    case buffer(timelineStart: Int64, frames: Int64, loops: Bool)
    /// An encoded preview file, mapped onto the selection.
    case encodedFile(timelineStart: Int64, timelineFrames: Int64, fileFrames: Int64)
}

@MainActor
protocol AudioPlaying: AnyObject {
    var isPlaying: Bool { get }
    var volume: Float { get set }
    var onFinished: (() -> Void)? { get set }
    func playSource(url: URL, from start: Int64, to end: Int64) throws
    func playBuffer(_ audio: PCMAudio, timelineStart: Int64, timelineSampleRate: Double, loops: Bool) throws
    func playEncoded(url: URL, timelineStart: Int64, timelineFrames: Int64, loops: Bool) throws
    func pause()
    func resume()
    func stop()
    /// Current position on the source timeline in source frames, if something is scheduled.
    func currentTimelineFrame() -> Int64?
}

/// AVAudioEngine + AVAudioPlayerNode playback. The engine only runs while audio plays,
/// so the app uses no audio CPU when idle.
@MainActor
final class AudioPlaybackService: AudioPlaying {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var content: PlaybackContent?
    private var connectedFormat: AVAudioFormat?
    private var generation = 0
    private var timelineRate: Double = 44100
    private var contentRate: Double = 44100
    private var loopEncoded = false
    private var encodedFile: AVAudioFile?

    private(set) var isPlaying = false
    var onFinished: (() -> Void)?

    var volume: Float = 1 {
        didSet { player.volume = volume }
    }

    init() {
        engine.attach(player)
    }

    func playSource(url: URL, from start: Int64, to end: Int64) throws {
        stop()
        let file = try AVAudioFile(forReading: url)
        let begin = min(max(0, start), file.length)
        let stopAt = min(max(begin, end), file.length)
        guard stopAt > begin else { return }
        try prepare(format: file.processingFormat)
        timelineRate = file.processingFormat.sampleRate
        contentRate = timelineRate
        content = .sourceSegment(start: begin, end: stopAt)
        let token = generation
        player.scheduleSegment(file, startingFrame: begin, frameCount: AVAudioFrameCount(stopAt - begin), at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.finished(token: token) }
        }
        try startEngine()
    }

    func playBuffer(_ audio: PCMAudio, timelineStart: Int64, timelineSampleRate: Double, loops: Bool) throws {
        stop()
        guard let buffer = audio.makeBuffer() else { return }
        try prepare(format: buffer.format)
        timelineRate = timelineSampleRate
        contentRate = audio.sampleRate
        content = .buffer(timelineStart: timelineStart, frames: Int64(audio.frameCount), loops: loops)
        let token = generation
        if loops {
            player.scheduleBuffer(buffer, at: nil, options: [.loops], completionHandler: nil)
        } else {
            player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.finished(token: token) }
            }
        }
        try startEngine()
    }

    func playEncoded(url: URL, timelineStart: Int64, timelineFrames: Int64, loops: Bool) throws {
        stop()
        let file = try AVAudioFile(forReading: url)
        try prepare(format: file.processingFormat)
        contentRate = file.processingFormat.sampleRate
        timelineRate = contentRate * Double(timelineFrames) / Double(max(file.length, 1))
        content = .encodedFile(timelineStart: timelineStart, timelineFrames: timelineFrames, fileFrames: file.length)
        encodedFile = file
        loopEncoded = loops
        scheduleEncoded(token: generation)
        try startEngine()
    }

    private func scheduleEncoded(token: Int) {
        guard let file = encodedFile else { return }
        player.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                if self.loopEncoded {
                    self.scheduleEncoded(token: token)
                } else {
                    self.finished(token: token)
                }
            }
        }
    }

    func pause() {
        guard isPlaying else { return }
        player.pause()
        engine.pause()
        isPlaying = false
    }

    func resume() {
        guard content != nil, !isPlaying else { return }
        try? startEngine()
    }

    func stop() {
        generation += 1
        player.stop()
        if engine.isRunning { engine.stop() }
        content = nil
        encodedFile = nil
        isPlaying = false
    }

    func currentTimelineFrame() -> Int64? {
        guard let content else { return nil }
        guard let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else {
            return startFrame(of: content)
        }
        // The render clock moves once per audio buffer. Adding the time since then keeps the playhead smooth at 120 Hz.
        let elapsed = isPlaying && nodeTime.isHostTimeValid
            ? AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: nodeTime.hostTime) : 0
        let played = max(0, playerTime.sampleTime + Int64(min(max(elapsed, -0.1), 0.1) * playerTime.sampleRate))
        switch content {
        case let .sourceSegment(start, end):
            return min(start + played, end)
        case let .buffer(timelineStart, frames, loops):
            let offset = loops ? played % max(frames, 1) : min(played, frames)
            return timelineStart + Int64(Double(offset) * timelineRate / contentRate)
        case let .encodedFile(timelineStart, timelineFrames, fileFrames):
            let offset = loopEncoded ? played % max(fileFrames, 1) : min(played, fileFrames)
            return timelineStart + Int64(Double(offset) / Double(max(fileFrames, 1)) * Double(timelineFrames))
        }
    }

    // MARK: Private

    private func startFrame(of content: PlaybackContent) -> Int64 {
        switch content {
        case .sourceSegment(let start, _): start
        case .buffer(let start, _, _): start
        case .encodedFile(let start, _, _): start
        }
    }

    private func prepare(format: AVAudioFormat) throws {
        if connectedFormat != format {
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            connectedFormat = format
        }
        player.volume = volume
    }

    private func startEngine() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        player.play()
        isPlaying = true
    }

    private func finished(token: Int) {
        guard token == generation else { return }
        stop()
        onFinished?()
    }
}
