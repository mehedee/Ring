import SwiftUI

/// The clip up close, with the whole song and its suggested parts below.
struct WaveformEditorView: View {
    @Bindable var editor: EditorViewModel

    private var renderState: WaveformRenderState {
        let fades = editor.fades.frameLengths(regionFrames: editor.selection.length, sampleRate: editor.sampleRate)
        let processed = editor.previewMode == .processed
        return WaveformRenderState(
            waveform: editor.waveform, raw: editor.rawWindow, sampleRate: editor.sampleRate,
            totalFrames: editor.totalFrames, selection: editor.selection,
            fadeIn: (processed ? fades.fadeIn : 0, editor.fades.fadeInCurve), fadeOut: (processed ? fades.fadeOut : 0, editor.fades.fadeOutCurve),
            visibleStart: editor.visibleStart, framesPerPoint: editor.framesPerPoint,
            framingID: editor.framingID, color: editor.preferences.waveformColor)
    }

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                WaveformRepresentable(state: renderState, isPlaying: editor.isPlaying, playhead: editor.playheadFrame, editor: editor)
                if editor.waveform == nil {
                    ProgressView("Reading the song", value: editor.waveformProgress)
                        .frame(width: 220)
                        .padding(18)
                        .glassPanel(cornerRadius: 16)
                }
            }
            .frame(minHeight: 170)
            .background(.black.opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(alignment: .topTrailing) { ZoomControls(editor: editor).padding(.top, 26).padding(.trailing, 8) }

            OverviewRepresentable(state: renderState) { frame in
                editor.moveSelection(toStart: frame)
                editor.seek(to: editor.selection.start)
                editor.frameSelection()
            }
            .frame(height: 46)
            .background(.black.opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { pins }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Whole song")
        }
    }

    /// Numbers that match the suggestion cards, at the place in the song where each clip starts.
    private var pins: some View {
        GeometryReader { track in
            let clips = editor.clipSuggestions ?? []
            let centers = SuggestionMarkerLayout.centers(starts: clips.map(\.selection.start), totalFrames: editor.totalFrames,
                                                         width: track.size.width, markerWidth: 18, spacing: 2)
            ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                let selected = clip.selection == editor.selection
                Button { editor.playSuggestedClip(clip) } label: {
                    Text("\(index + 1)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .frame(width: 18, height: 18)
                        .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(nsColor: .windowBackgroundColor)), in: Circle())
                        .overlay(Circle().strokeBorder(.primary.opacity(selected ? 0 : 0.35)))
                }
                .buttonStyle(.plain)
                .position(x: centers[index], y: 3)
                .accessibilityLabel("Play suggestion \(index + 1)")
            }
        }
    }
}

/// Keep markers near their start times while reserving enough space to click each one.
enum SuggestionMarkerLayout {
    static func centers(starts: [Int64], totalFrames: Int64, width: CGFloat, markerWidth: CGFloat, spacing: CGFloat) -> [CGFloat] {
        let order = starts.indices.sorted { starts[$0] < starts[$1] }
        let step = markerWidth + spacing
        var result = Array(repeating: CGFloat.zero, count: starts.count)
        var minimum = markerWidth / 2
        for (position, index) in order.enumerated() {
            let desired = width * CGFloat(starts[index]) / CGFloat(max(1, totalFrames))
            let maximum = width - markerWidth / 2 - CGFloat(order.count - position - 1) * step
            let center = min(maximum, max(minimum, desired))
            result[index] = center
            minimum = center + step
        }
        return result
    }
}

/// The menu, shortcuts and gestures do the same.
private struct ZoomControls: View {
    var editor: EditorViewModel

    var body: some View {
        HStack(spacing: 0) {
            button("Zoom Out", "minus", "⌘−") { editor.zoomOut() }
            button("Show the Clip", "arrow.left.and.right", "⌘1") { editor.frameSelection() }
            button("Zoom In", "plus", "⌘+") { editor.zoomIn() }
        }
        .buttonStyle(.plain)
        .glassPanel(cornerRadius: 13)
    }

    private func button(_ title: String, _ symbol: String, _ keys: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.caption.weight(.semibold)).frame(width: 30, height: 26).contentShape(Rectangle())
        }
        .help("\(title) (\(keys))")
        .accessibilityLabel(title)
    }
}

private struct WaveformRepresentable: NSViewRepresentable {
    var state: WaveformRenderState
    var isPlaying: Bool
    /// Only here so a moved playhead updates the view while nothing plays.
    var playhead: Int64
    var editor: EditorViewModel

    func makeNSView(context: Context) -> WaveformNSView {
        let view = WaveformNSView()
        view.actions = actions
        return view
    }

    func updateNSView(_ view: WaveformNSView, context: Context) {
        view.actions = actions
        if view.state != state {
            view.state = state
            view.window?.invalidateCursorRects(for: view)
        }
        view.isPlaying = isPlaying
        if !isPlaying { view.placePlayhead() }
    }

    private var actions: WaveformActions {
        let editor = editor
        return WaveformActions(
            seek: { editor.seek(to: $0) },
            setStart: { editor.setSelectionStart($0) },
            setEnd: { editor.setSelectionEnd($0) },
            moveSelection: { editor.moveSelection(toStart: $0) },
            selectSpan: { editor.selectSpan($0, $1) },
            zoom: { editor.zoom(by: $0, anchor: $1) },
            scroll: { editor.scroll(byPoints: $0) },
            widthChanged: { width in Task { @MainActor in editor.viewWidthChanged(width) } },
            playhead: { editor.livePlayhead })
    }
}

private struct OverviewRepresentable: NSViewRepresentable {
    var state: WaveformRenderState
    var moveClip: (Int64) -> Void

    func makeNSView(context: Context) -> WaveformOverviewNSView { WaveformOverviewNSView() }

    func updateNSView(_ view: WaveformOverviewNSView, context: Context) {
        view.moveClip = moveClip
        view.state = state
    }
}
