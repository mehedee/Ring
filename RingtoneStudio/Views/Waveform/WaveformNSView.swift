import AppKit

/// Everything the waveform needs to draw one frame.
struct WaveformRenderState: Equatable {
    var waveform: WaveformData?
    var raw: RawSampleWindow?
    var sampleRate: Double = 44100
    var totalFrames: Int64 = 0
    var selection = RingtoneSelection(start: 0, end: 0)
    var fadeIn: (frames: Int64, curve: FadeCurve) = (0, .linear)
    var fadeOut: (frames: Int64, curve: FadeCurve) = (0, .linear)
    var visibleStart: Double = 0
    var framesPerPoint: Double = 1
    var framingID = 0
    var color = WaveformColor.ice

    static func == (a: Self, b: Self) -> Bool {
        a.waveform == b.waveform && a.raw == b.raw && a.sampleRate == b.sampleRate && a.totalFrames == b.totalFrames
            && a.selection == b.selection && a.fadeIn == b.fadeIn && a.fadeOut == b.fadeOut
            && a.visibleStart == b.visibleStart && a.framesPerPoint == b.framesPerPoint
            && a.framingID == b.framingID && a.color == b.color
    }
}

extension WaveformColor {
    /// The soft centre and the deeper edge of the vertical gradient. Darker in light mode to keep contrast.
    func shades(dark: Bool) -> (centre: NSColor, edge: NSColor) {
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
        return switch (self, dark) {
        case (.ice, true): (rgb(236, 247, 255), rgb(132, 186, 255))
        case (.ice, false): (rgb(44, 98, 206), rgb(24, 58, 148))
        case (.champagne, true): (rgb(255, 246, 228), rgb(228, 182, 128))
        case (.champagne, false): (rgb(150, 98, 44), rgb(112, 66, 24))
        case (.orchid, true): (rgb(255, 238, 250), rgb(226, 150, 222))
        case (.orchid, false): (rgb(158, 62, 152), rgb(112, 34, 116))
        }
    }
}

extension NSView {
    var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

/// Rounded bars, one every few points, with a vertical gradient. `height` returns 0...1 for a bar's frame range.
@MainActor
private func drawBars(_ ctx: CGContext, in rect: CGRect, pitch: CGFloat, clip: ClosedRange<CGFloat>, shades: (centre: NSColor, edge: NSColor),
                      alpha: CGFloat, height: (CGFloat) -> CGFloat?) {
    guard clip.upperBound > clip.lowerBound else { return }
    let bars = CGMutablePath(), width = pitch * 0.62, half = rect.height / 2
    for index in Int(max(0, clip.lowerBound - pitch) / pitch)...Int(max(0, clip.upperBound) / pitch) {
        let x = CGFloat(index) * pitch
        guard let value = height(x) else { continue }
        let h = max(1.5, min(1, value) * half)
        let radius = min(width / 2, h)
        bars.addPath(CGPath(roundedRect: CGRect(x: x + (pitch - width) / 2, y: rect.midY - h, width: width, height: h * 2),
                            cornerWidth: radius, cornerHeight: radius, transform: nil))
    }
    ctx.saveGState()
    ctx.clip(to: CGRect(x: clip.lowerBound, y: rect.minY, width: clip.upperBound - clip.lowerBound, height: rect.height))
    ctx.addPath(bars)
    ctx.clip()
    let colors = [shades.edge, shades.centre, shades.edge].map { $0.withAlphaComponent(alpha).cgColor } as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.5, 1]) {
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
    }
    ctx.restoreGState()
}

/// A layer that never animates its own changes.
private final class StillLayer: CALayer {
    override func action(forKey event: String) -> (any CAAction)? { nil }
}

/// Callbacks from the waveform to the editor.
struct WaveformActions {
    var seek: (Int64) -> Void = { _ in }
    var setStart: (Int64) -> Void = { _ in }
    var setEnd: (Int64) -> Void = { _ in }
    var moveSelection: (Int64) -> Void = { _ in }
    var selectSpan: (Int64, Int64) -> Void = { _, _ in }
    var zoom: (Double, Double) -> Void = { _, _ in }
    var scroll: (Double) -> Void = { _ in }
    var widthChanged: (Double) -> Void = { _ in }
    var playhead: () -> Int64 = { 0 }
}

/// High-performance waveform editor drawn with Core Graphics.
///
/// Drawing cost is O(view width): each pixel column reads a pre-computed min/max
/// envelope; individual samples are only drawn when zoomed past the envelope resolution.
/// Playback never redraws it: a bright copy of the clip is uncovered up to the playhead, once per screen refresh.
final class WaveformNSView: NSView {
    var state = WaveformRenderState() { didSet { if state != oldValue { stateChanged(from: oldValue) } } }
    var actions = WaveformActions()
    /// True while playing, so the display link only runs when something moves.
    var isPlaying = false { didSet { if isPlaying != oldValue { updateDisplayLink() } } }

    private let played = PlayedView()
    private let playheadLine = StillLayer(), playheadKnob = StillLayer()
    private var refresh: CADisplayLink?
    /// What is on screen now. It eases toward `state` when the editor asks for a glide.
    private var visibleStart = 0.0, framesPerPoint = 1.0
    private var isGliding = false
    private var lastTick = 0.0

    static let rulerHeight: CGFloat = 22
    private let handleHitSlop: CGFloat = 12

    private enum Drag {
        case start, end
        case move(grabOffset: Int64)
        case pending(origin: CGPoint, frame: Int64, insideSelection: Bool)
        case newSelection(anchor: Int64)
    }
    private var drag: Drag?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = true
        played.owner = self
        addSubview(played)
        for part in [playheadLine, playheadKnob] {
            part.zPosition = 1
            layer?.addSublayer(part)
        }
        playheadKnob.cornerRadius = 5
        setAccessibilityRole(.group)
        setAccessibilityLabel("Waveform editor")
        setAccessibilityHelp("Drag the handles to adjust the ringtone start and end. Click to move the playhead.")
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        actions.widthChanged(Double(newSize.width))
        redraw()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDisplayLink()
    }

    // MARK: Motion

    private func stateChanged(from old: WaveformRenderState) {
        if state.framingID != old.framingID, old.waveform != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isGliding = true
            updateDisplayLink()
        } else if !isGliding || state.framingID == old.framingID && (state.visibleStart != old.visibleStart || state.framesPerPoint != old.framesPerPoint) {
            isGliding = false
            (visibleStart, framesPerPoint) = (state.visibleStart, state.framesPerPoint)
            updateDisplayLink()
        }
        redraw()
    }

    private func redraw() {
        needsDisplay = true
        played.needsDisplay = true
        placePlayhead()
    }

    private func updateDisplayLink() {
        guard window != nil, isPlaying || isGliding else {
            refresh?.invalidate()
            refresh = nil
            placePlayhead()
            return
        }
        guard refresh == nil else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        lastTick = 0
        refresh = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let elapsed = lastTick == 0 ? link.duration : min(0.05, link.timestamp - lastTick)
        lastTick = link.timestamp
        if isGliding {
            let step = 1 - exp(-elapsed * 11)
            visibleStart += (state.visibleStart - visibleStart) * step
            framesPerPoint += (state.framesPerPoint - framesPerPoint) * step
            let left = abs(state.visibleStart - visibleStart) / state.framesPerPoint
            let right = left + abs(state.framesPerPoint - framesPerPoint) / state.framesPerPoint * bounds.width
            if right < 0.5 {
                isGliding = false
                (visibleStart, framesPerPoint) = (state.visibleStart, state.framesPerPoint)
                window?.invalidateCursorRects(for: self)
                updateDisplayLink()
            }
            redraw()
        } else {
            placePlayhead()
        }
    }

    /// Moves the playhead and uncovers the played part. Only layer positions change, so nothing is redrawn.
    func placePlayhead() {
        let frame = Double(actions.playhead())
        let px = x(for: frame), start = x(for: Double(state.selection.start)), end = x(for: Double(state.selection.end))
        let ink = isDark ? NSColor.white.cgColor : NSColor.black.cgColor
        playheadLine.backgroundColor = ink
        playheadKnob.backgroundColor = ink
        playheadLine.isHidden = state.totalFrames == 0
        playheadKnob.isHidden = state.totalFrames == 0
        playheadLine.frame = CGRect(x: px - 1, y: Self.rulerHeight, width: 2, height: max(0, bounds.height - Self.rulerHeight))
        playheadKnob.frame = CGRect(x: px - 5, y: Self.rulerHeight - 5, width: 10, height: 10)
        let left = max(0, start), right = min(bounds.width, min(px, end))
        played.uncover(CGRect(x: left, y: 0, width: max(0, right - left), height: bounds.height), size: bounds.size)
    }

    /// The bright copy of the clip, seen through a window that grows with the playhead.
    private final class PlayedView: NSView {
        weak var owner: WaveformNSView?
        private let mask = StillLayer()

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            mask.backgroundColor = .black
            layer?.mask = mask
        }

        required init?(coder: NSCoder) { nil }

        func uncover(_ rect: CGRect, size: CGSize) {
            if frame.size != size { frame = CGRect(origin: .zero, size: size) }
            mask.frame = rect
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            owner?.drawPlayed(ctx)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    // MARK: Geometry

    private func x(for frame: Double) -> CGFloat {
        CGFloat((frame - visibleStart) / framesPerPoint)
    }

    private func frame(at x: CGFloat) -> Int64 {
        let f = visibleStart + Double(x) * framesPerPoint
        return min(max(0, Int64(f.rounded())), state.totalFrames)
    }

    private var waveRect: CGRect {
        CGRect(x: 0, y: Self.rulerHeight, width: bounds.width, height: max(0, bounds.height - Self.rulerHeight))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, state.totalFrames > 0 else { return }
        let start = x(for: Double(state.selection.start)), end = x(for: Double(state.selection.end))
        let edge = state.color.shades(dark: isDark).edge
        ctx.setFillColor(edge.withAlphaComponent(0.08).cgColor)
        ctx.fill(CGRect(x: start, y: 0, width: end - start, height: bounds.height))
        drawWave(ctx, from: 0, to: min(start, bounds.width), alpha: 0.2)
        drawWave(ctx, from: max(0, end), to: bounds.width, alpha: 0.2)
        drawWave(ctx, from: max(0, start), to: min(end, bounds.width), alpha: 0.55)
        drawRuler(ctx)
        drawHandles(ctx, start: start, end: end, color: edge)
    }

    fileprivate func drawPlayed(_ ctx: CGContext) {
        guard state.totalFrames > 0 else { return }
        let start = x(for: Double(state.selection.start)), end = x(for: Double(state.selection.end))
        drawWave(ctx, from: max(0, start), to: min(bounds.width, end), alpha: 1)
        drawHandles(ctx, start: start, end: end, color: state.color.shades(dark: isDark).edge)
    }

    /// Fades shape the bars, so the clip looks the way it will sound.
    private func fadeGain(at frame: Double) -> CGFloat {
        let start = Double(state.selection.start), end = Double(state.selection.end)
        guard frame >= start, frame <= end else { return 1 }
        var gain = 1.0
        if state.fadeIn.frames > 0 { gain *= state.fadeIn.curve.gain(min(1, (frame - start) / Double(state.fadeIn.frames))) }
        if state.fadeOut.frames > 0 { gain *= state.fadeOut.curve.gain(min(1, (end - frame) / Double(state.fadeOut.frames))) }
        return CGFloat(gain)
    }

    private func drawWave(_ ctx: CGContext, from: CGFloat, to: CGFloat, alpha: CGFloat) {
        guard to > from else { return }
        let rect = waveRect.insetBy(dx: 0, dy: 10), shades = state.color.shades(dark: isDark)
        if framesPerPoint < Double(WaveformData.baseBucket), let raw = state.raw, !raw.samples.isEmpty {
            drawSamples(ctx, raw, rect: rect, from: from, to: to, color: shades.edge.withAlphaComponent(alpha))
            return
        }
        guard let wave = state.waveform else { return }
        let pitch: CGFloat = 6, frames = Double(pitch) * framesPerPoint
        let level = wave.level(forFramesPerPixel: frames / 4)
        drawBars(ctx, in: rect, pitch: pitch, clip: from...to, shades: shades, alpha: alpha) { px in
            let first = visibleStart + Double(px) * framesPerPoint
            guard first < Double(state.totalFrames), let range = wave.envelope(from: first, to: first + frames, level: level) else { return nil }
            return pow(CGFloat(max(abs(range.min), abs(range.max))), 1.25) * fadeGain(at: first + frames / 2)
        }
    }

    /// Individual samples at extreme zoom.
    private func drawSamples(_ ctx: CGContext, _ raw: RawSampleWindow, rect: CGRect, from: CGFloat, to: CGFloat, color: NSColor) {
        let first = max(raw.startFrame, frame(at: from) - 1), last = min(raw.endFrame - 1, frame(at: to) + 1)
        guard last > first else { return }
        ctx.saveGState()
        ctx.clip(to: CGRect(x: from, y: rect.minY, width: to - from, height: rect.height))
        let points = (first...last).map { f in
            CGPoint(x: x(for: Double(f)), y: rect.midY - CGFloat(max(-1, min(1, raw.samples[Int(f - raw.startFrame)]))) * rect.height / 2 * fadeGain(at: Double(f)))
        }
        ctx.addLines(between: points)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        if framesPerPoint < 0.25 {
            ctx.setFillColor(color.cgColor)
            for p in points { ctx.fillEllipse(in: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)) }
        }
        ctx.restoreGState()
    }

    private func drawHandles(_ ctx: CGContext, start: CGFloat, end: CGFloat, color: NSColor) {
        for (x, isStart) in [(start, true), (end, false)] where x >= -14 && x <= bounds.width + 14 {
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: x - 1, y: 0, width: 2, height: bounds.height))
            let grip = CGRect(x: isStart ? x : x - 12, y: waveRect.midY - 24, width: 12, height: 48)
            ctx.addPath(CGPath(roundedRect: grip, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.fillPath()
            ctx.setFillColor(isDark ? NSColor(srgbRed: 0.1, green: 0.11, blue: 0.23, alpha: 1).cgColor : NSColor.white.cgColor)
            ctx.fill(CGRect(x: grip.midX - 0.75, y: grip.midY - 8, width: 1.5, height: 16))
        }
    }

    private func drawRuler(_ ctx: CGContext) {
        let h = Self.rulerHeight
        let secondsPerPoint = framesPerPoint / state.sampleRate
        let candidates: [Double] = [0.0005, 0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let major = candidates.first { $0 / secondsPerPoint >= 90 } ?? 3600
        let startSec = visibleStart / state.sampleRate
        let endSec = startSec + Double(bounds.width) * secondsPerPoint
        let decimals = major >= 1 ? 0 : (major >= 0.1 ? 1 : (major >= 0.01 ? 2 : 3))

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        var t = (startSec / major).rounded(.up) * major
        while t <= endSec {
            let label = TimeCode.compact(seconds: t, fractionDigits: decimals) as NSString
            label.draw(at: CGPoint(x: x(for: t * state.sampleRate) + 4, y: 4), withAttributes: attrs)
            t += major
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard state.totalFrames > 0 else { return }
        let p = convert(event.locationInWindow, from: nil)
        let selStartX = x(for: Double(state.selection.start))
        let selEndX = x(for: Double(state.selection.end))
        if abs(p.x - selStartX) <= handleHitSlop {
            drag = .start
        } else if abs(p.x - selEndX) <= handleHitSlop {
            drag = .end
        } else {
            let f = frame(at: p.x)
            drag = .pending(origin: p, frame: f, insideSelection: p.x > selStartX && p.x < selEndX)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        autoscroll(at: p)
        let f = frame(at: p.x)
        switch drag {
        case .start: actions.setStart(f)
        case .end: actions.setEnd(f)
        case .move(let grab): actions.moveSelection(f - grab)
        case let .pending(origin, frame, inside):
            guard hypot(p.x - origin.x, p.y - origin.y) > 3 else { return }
            if inside {
                let grab = frame - state.selection.start
                drag = .move(grabOffset: grab)
                NSCursor.closedHand.set()
                actions.moveSelection(f - grab)
            } else {
                drag = .newSelection(anchor: frame)
                actions.selectSpan(frame, f)
            }
        case .newSelection(let anchor): actions.selectSpan(anchor, f)
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        if case let .pending(_, frame, _) = drag { actions.seek(frame) }
        drag = nil
        window?.invalidateCursorRects(for: self)
    }

    private func autoscroll(at p: CGPoint) {
        if p.x < 0 { actions.scroll(Double(p.x) / 2) }
        else if p.x > bounds.width { actions.scroll(Double(p.x - bounds.width) / 2) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard state.totalFrames > 0 else { return }
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 100 : event.scrollingDeltaY / 10
            actions.zoom(exp(-Double(delta)), Double(frame(at: p.x)))
            return
        }
        var dx = event.scrollingDeltaX
        if abs(dx) < abs(event.scrollingDeltaY) && !event.hasPreciseScrollingDeltas { dx = event.scrollingDeltaY }
        if event.modifierFlags.contains(.shift) && dx == 0 { dx = event.scrollingDeltaY }
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        if dx != 0 { actions.scroll(-Double(dx * multiplier)) }
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        actions.zoom(1 / (1 + Double(event.magnification)), Double(frame(at: p.x)))
    }

    override func resetCursorRects() {
        guard state.totalFrames > 0 else { return }
        for fx in [x(for: Double(state.selection.start)), x(for: Double(state.selection.end))] {
            addCursorRect(CGRect(x: fx - handleHitSlop, y: 0, width: handleHitSlop * 2, height: bounds.height), cursor: .resizeLeftRight)
        }
        let s = x(for: Double(state.selection.start)) + handleHitSlop
        let e = x(for: Double(state.selection.end)) - handleHitSlop
        if e > s { addCursorRect(CGRect(x: s, y: 0, width: e - s, height: bounds.height), cursor: .openHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        window?.invalidateCursorRects(for: self)
    }
}

/// The whole song with the clip outlined. Click or drag to move the clip there.
final class WaveformOverviewNSView: NSView {
    var state = WaveformRenderState() { didSet { if state != oldValue { needsDisplay = true } } }
    var moveClip: (Int64) -> Void = { _ in }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var framesPerPoint: Double { Double(max(state.totalFrames, 1)) / max(Double(bounds.width), 1) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, state.totalFrames > 0, let wave = state.waveform else { return }
        let shades = state.color.shades(dark: isDark), fpp = framesPerPoint, pitch: CGFloat = 3
        let start = CGFloat(Double(state.selection.start) / fpp), end = max(start + 6, CGFloat(Double(state.selection.end) / fpp))
        let level = wave.level(forFramesPerPixel: fpp)
        for (from, to, alpha) in [(0, start, 0.35), (start, end, 1), (end, bounds.width, 0.35)] {
            drawBars(ctx, in: bounds.insetBy(dx: 0, dy: 7), pitch: pitch, clip: from...max(from, to), shades: shades, alpha: alpha) { px in
                let first = Double(px) * fpp
                return wave.envelope(from: first, to: first + Double(pitch) * fpp, level: level).map { pow(CGFloat(max(abs($0.min), abs($0.max))), 1.3) }
            }
        }
        ctx.setStrokeColor(shades.edge.cgColor)
        ctx.setLineWidth(2)
        ctx.addPath(CGPath(roundedRect: CGRect(x: start, y: 2, width: end - start, height: bounds.height - 4), cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.strokePath()
    }

    override func mouseDown(with event: NSEvent) { centre(event) }
    override func mouseDragged(with event: NSEvent) { centre(event) }

    private func centre(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        moveClip(Int64(Double(p.x) * framesPerPoint) - state.selection.length / 2)
    }
}
