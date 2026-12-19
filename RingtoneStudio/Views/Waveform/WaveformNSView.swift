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
    var playhead: Int64 = 0
    var showPlayhead = true
    var visibleStart: Double = 0
    var framesPerPoint: Double = 1

    static func == (a: Self, b: Self) -> Bool {
        a.waveform == b.waveform && a.raw == b.raw && a.sampleRate == b.sampleRate && a.totalFrames == b.totalFrames
            && a.selection == b.selection && a.fadeIn == b.fadeIn && a.fadeOut == b.fadeOut && a.playhead == b.playhead
            && a.showPlayhead == b.showPlayhead && a.visibleStart == b.visibleStart && a.framesPerPoint == b.framesPerPoint
    }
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
}

/// High-performance waveform editor drawn with Core Graphics.
///
/// Drawing cost is O(view width): each pixel column reads a pre-computed min/max
/// envelope; individual samples are only drawn when zoomed past the envelope resolution.
final class WaveformNSView: NSView {
    var state = WaveformRenderState() { didSet { if state != oldValue { needsDisplay = true } } }
    var actions = WaveformActions()

    static let rulerHeight: CGFloat = 22
    private let handleHitSlop: CGFloat = 6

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
        setAccessibilityRole(.group)
        setAccessibilityLabel("Waveform editor")
        setAccessibilityHelp("Drag the handles to adjust the ringtone start and end. Click to move the playhead.")
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        actions.widthChanged(Double(newSize.width))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Geometry

    private func x(for frame: Double) -> CGFloat {
        CGFloat((frame - state.visibleStart) / state.framesPerPoint)
    }

    private func frame(at x: CGFloat) -> Int64 {
        let f = state.visibleStart + Double(x) * state.framesPerPoint
        return min(max(0, Int64(f.rounded())), state.totalFrames)
    }

    private var waveRect: CGRect {
        CGRect(x: 0, y: Self.rulerHeight, width: bounds.width, height: max(0, bounds.height - Self.rulerHeight))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = waveRect
        NSColor.textBackgroundColor.setFill()
        ctx.fill(bounds)
        guard state.totalFrames > 0 else { return }

        let selStartX = x(for: Double(state.selection.start))
        let selEndX = x(for: Double(state.selection.end))
        let accent = NSColor.controlAccentColor

        // Selection background.
        let selRect = CGRect(x: selStartX, y: rect.minY, width: selEndX - selStartX, height: rect.height)
        ctx.setFillColor(accent.withAlphaComponent(0.10).cgColor)
        ctx.fill(selRect)

        // Centre line.
        let mid = rect.midY
        ctx.setFillColor(NSColor.separatorColor.cgColor)
        ctx.fill(CGRect(x: 0, y: mid - 0.25, width: rect.width, height: 0.5))

        drawWaveform(ctx, rect: rect, selStartX: selStartX, selEndX: selEndX)
        drawFades(ctx, rect: rect, selStartX: selStartX, selEndX: selEndX)
        drawRuler(ctx)
        drawHandles(ctx, rect: rect, selStartX: selStartX, selEndX: selEndX)
        if state.showPlayhead { drawPlayhead(ctx, rect: rect) }
    }

    private func drawWaveform(_ ctx: CGContext, rect: CGRect, selStartX: CGFloat, selEndX: CGFloat) {
        let half = rect.height / 2 * 0.95
        let mid = rect.midY
        let scale = window?.backingScaleFactor ?? 2
        let selectedColor = NSColor.controlAccentColor.cgColor
        let unselectedColor = NSColor.tertiaryLabelColor.cgColor

        // Individual samples at extreme zoom.
        if state.framesPerPoint < Double(WaveformData.baseBucket), let raw = state.raw, !raw.samples.isEmpty {
            let first = max(raw.startFrame, Int64(state.visibleStart) - 1)
            let last = min(raw.endFrame - 1, Int64(state.visibleStart + Double(bounds.width) * state.framesPerPoint) + 1)
            guard last > first else { return }
            for (color, clipLo, clipHi) in [(unselectedColor, -CGFloat.infinity, selStartX), (selectedColor, selStartX, selEndX), (unselectedColor, selEndX, CGFloat.infinity)] {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: max(clipLo, -1), y: rect.minY, width: min(clipHi, bounds.width + 1) - max(clipLo, -1), height: rect.height))
                let path = CGMutablePath()
                for f in first...last {
                    let v = CGFloat(raw.samples[Int(f - raw.startFrame)])
                    let p = CGPoint(x: x(for: Double(f)), y: mid - max(-1, min(1, v)) * half)
                    if f == first { path.move(to: p) } else { path.addLine(to: p) }
                }
                ctx.setStrokeColor(color)
                ctx.setLineWidth(1)
                ctx.addPath(path)
                ctx.strokePath()
                if state.framesPerPoint < 0.25 {
                    ctx.setFillColor(color)
                    for f in first...last {
                        let v = CGFloat(raw.samples[Int(f - raw.startFrame)])
                        ctx.fillEllipse(in: CGRect(x: x(for: Double(f)) - 1.5, y: mid - max(-1, min(1, v)) * half - 1.5, width: 3, height: 3))
                    }
                }
                ctx.restoreGState()
            }
            return
        }

        guard let wf = state.waveform else { return }
        let columnWidth = 1 / scale
        let fpc = state.framesPerPoint / Double(scale)
        let level = wf.level(forFramesPerPixel: fpc)
        let columns = Int(bounds.width * scale)
        let selected = CGMutablePath(), unselected = CGMutablePath()
        for col in 0..<columns {
            let px = CGFloat(col) / scale
            let f0 = state.visibleStart + Double(col) * fpc
            if f0 >= Double(state.totalFrames) { break }
            guard let env = wf.envelope(from: f0, to: f0 + max(fpc, 1), level: level) else { continue }
            let top = mid - CGFloat(max(-1, min(1, env.max))) * half
            var bottom = mid - CGFloat(max(-1, min(1, env.min))) * half
            if bottom - top < columnWidth { bottom = top + columnWidth }
            let r = CGRect(x: px, y: top, width: columnWidth, height: bottom - top)
            if px >= selStartX && px < selEndX { selected.addRect(r) } else { unselected.addRect(r) }
        }
        ctx.setFillColor(unselectedColor)
        ctx.addPath(unselected)
        ctx.fillPath()
        ctx.setFillColor(selectedColor)
        ctx.addPath(selected)
        ctx.fillPath()
    }

    private func drawFades(_ ctx: CGContext, rect: CGRect, selStartX: CGFloat, selEndX: CGFloat) {
        let curveColor = NSColor.systemOrange
        func draw(fromX: CGFloat, toX: CGFloat, curve: FadeCurve, fadeIn: Bool) {
            guard toX - fromX > 1 else { return }
            let steps = max(8, Int(toX - fromX) / 2)
            let curvePath = CGMutablePath()
            let shade = CGMutablePath()
            shade.move(to: CGPoint(x: fromX, y: rect.minY))
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let gain = fadeIn ? curve.gain(t) : curve.gain(1 - t)
                let p = CGPoint(x: fromX + (toX - fromX) * CGFloat(t), y: rect.maxY - CGFloat(gain) * rect.height)
                if i == 0 { curvePath.move(to: p) } else { curvePath.addLine(to: p) }
                shade.addLine(to: p)
            }
            shade.addLine(to: CGPoint(x: toX, y: rect.minY))
            shade.closeSubpath()
            ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.45).cgColor)
            ctx.addPath(shade)
            ctx.fillPath()
            ctx.setStrokeColor(curveColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.addPath(curvePath)
            ctx.strokePath()
        }
        if state.fadeIn.frames > 0 {
            draw(fromX: selStartX, toX: x(for: Double(state.selection.start + state.fadeIn.frames)), curve: state.fadeIn.curve, fadeIn: true)
        }
        if state.fadeOut.frames > 0 {
            draw(fromX: x(for: Double(state.selection.end - state.fadeOut.frames)), toX: selEndX, curve: state.fadeOut.curve, fadeIn: false)
        }
    }

    private func drawHandles(_ ctx: CGContext, rect: CGRect, selStartX: CGFloat, selEndX: CGFloat) {
        let accent = NSColor.controlAccentColor
        ctx.setFillColor(accent.cgColor)
        for (x, isStart) in [(selStartX, true), (selEndX, false)] where x >= -8 && x <= bounds.width + 8 {
            ctx.fill(CGRect(x: x - 1, y: 0, width: 2, height: bounds.height))
            // Grip tab in the ruler.
            let tab = CGRect(x: isStart ? x : x - 10, y: 2, width: 10, height: Self.rulerHeight - 4)
            let path = CGPath(roundedRect: tab, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
        }
    }

    private func drawPlayhead(_ ctx: CGContext, rect: CGRect) {
        let px = x(for: Double(state.playhead))
        guard px >= -1, px <= bounds.width + 1 else { return }
        let color = NSColor.systemRed
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: px - 0.75, y: 0, width: 1.5, height: bounds.height))
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: px - 5, y: 0))
        tri.addLine(to: CGPoint(x: px + 5, y: 0))
        tri.addLine(to: CGPoint(x: px, y: 7))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.fillPath()
    }

    private func drawRuler(_ ctx: CGContext) {
        let h = Self.rulerHeight
        ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: h))
        ctx.setFillColor(NSColor.separatorColor.cgColor)
        ctx.fill(CGRect(x: 0, y: h - 0.5, width: bounds.width, height: 0.5))

        let secondsPerPoint = state.framesPerPoint / state.sampleRate
        let candidates: [Double] = [0.0005, 0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let major = candidates.first { $0 / secondsPerPoint >= 90 } ?? 3600
        let minor = major / 5
        let startSec = state.visibleStart / state.sampleRate
        let endSec = startSec + Double(bounds.width) * secondsPerPoint
        let decimals = major >= 1 ? 0 : (major >= 0.1 ? 1 : (major >= 0.01 ? 2 : 3))

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        ctx.setFillColor(NSColor.tertiaryLabelColor.cgColor)
        var t = (startSec / minor).rounded(.down) * minor
        while t <= endSec {
            let px = x(for: t * state.sampleRate)
            let isMajor = abs((t / major).rounded() * major - t) < minor / 10
            ctx.fill(CGRect(x: px, y: isMajor ? h - 9 : h - 4, width: 0.5, height: isMajor ? 9 : 4))
            if isMajor {
                let label = TimeCode.compact(seconds: (t / major).rounded() * major, fractionDigits: decimals) as NSString
                label.draw(at: CGPoint(x: px + 3, y: 3), withAttributes: attrs)
            }
            t += minor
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

/// Compact overview of the whole file with the visible window; click or drag to scroll.
final class WaveformOverviewNSView: NSView {
    var state = WaveformRenderState() { didSet { if state != oldValue { needsDisplay = true; window?.invalidateCursorRects(for: self) } } }
    var viewportFrames: Double = 0 { didSet { if viewportFrames != oldValue { needsDisplay = true } } }
    var scrollTo: (Double) -> Void = { _ in }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var fpp: Double { Double(max(state.totalFrames, 1)) / max(Double(bounds.width), 1) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSColor.controlBackgroundColor.setFill()
        ctx.fill(bounds)
        guard state.totalFrames > 0, let wf = state.waveform else { return }
        let mid = bounds.midY, half = bounds.height / 2 * 0.9
        let level = wf.level(forFramesPerPixel: fpp)
        let path = CGMutablePath()
        for col in 0..<Int(bounds.width) {
            let f0 = Double(col) * fpp
            guard let env = wf.envelope(from: f0, to: f0 + fpp, level: level) else { continue }
            let top = mid - CGFloat(max(-1, min(1, env.max))) * half
            let bottom = mid - CGFloat(max(-1, min(1, env.min))) * half
            path.addRect(CGRect(x: CGFloat(col), y: top, width: 1, height: max(bottom - top, 0.5)))
        }
        ctx.setFillColor(NSColor.tertiaryLabelColor.cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        let sx = CGFloat(Double(state.selection.start) / fpp), ex = CGFloat(Double(state.selection.end) / fpp)
        ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor)
        ctx.fill(CGRect(x: sx, y: 0, width: max(ex - sx, 1), height: bounds.height))

        let vx = CGFloat(state.visibleStart / fpp), vw = CGFloat(viewportFrames / fpp)
        let viewport = CGRect(x: vx, y: 0.5, width: max(vw, 4), height: bounds.height - 1)
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(viewport.insetBy(dx: 0.5, dy: 0))

        let px = CGFloat(Double(state.playhead) / fpp)
        ctx.setFillColor(NSColor.systemRed.cgColor)
        ctx.fill(CGRect(x: px - 0.5, y: 0, width: 1, height: bounds.height))
    }

    override func mouseDown(with event: NSEvent) { center(event) }
    override func mouseDragged(with event: NSEvent) { center(event) }

    private func center(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        scrollTo(Double(p.x) * fpp - viewportFrames / 2)
    }
}
