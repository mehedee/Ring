import SwiftUI

/// SwiftUI host for the AppKit waveform plus overview strip and zoom controls.
struct WaveformEditorView: View {
    @Bindable var editor: EditorViewModel

    private var renderState: WaveformRenderState {
        let fades = editor.fades.frameLengths(regionFrames: editor.selection.length, sampleRate: editor.sampleRate)
        return WaveformRenderState(
            waveform: editor.waveform, raw: editor.rawWindow, sampleRate: editor.sampleRate,
            totalFrames: editor.totalFrames, selection: editor.selection,
            fadeIn: (fades.fadeIn, editor.fades.fadeInCurve), fadeOut: (fades.fadeOut, editor.fades.fadeOutCurve),
            playhead: editor.playheadFrame, showPlayhead: true,
            visibleStart: editor.visibleStart, framesPerPoint: editor.framesPerPoint)
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                WaveformRepresentable(state: renderState, editor: editor)
                if editor.waveform == nil {
                    VStack(spacing: 8) {
                        ProgressView(value: editor.waveformProgress)
                            .frame(width: 220)
                        Text("Generating waveform…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .frame(minHeight: 180)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))

            HStack(spacing: 10) {
                OverviewRepresentable(state: renderState, viewportFrames: editor.visibleFrames) { editor.scroll(toStart: $0) }
                    .frame(height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
                    .accessibilityLabel("Waveform overview")
                ZoomControls(editor: editor)
            }
        }
    }
}

private struct ZoomControls: View {
    var editor: EditorViewModel

    var body: some View {
        HStack(spacing: 2) {
            Button { editor.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                .help("Zoom Out (⌘−)")
                .accessibilityLabel("Zoom out")
            Button { editor.fitToWindow() } label: { Image(systemName: "arrow.left.and.right.square") }
                .help("Fit Waveform to Window (⌘0)")
                .accessibilityLabel("Fit waveform to window")
            Button { editor.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Zoom In (⌘+)")
                .accessibilityLabel("Zoom in")
            Text(zoomLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 92, alignment: .trailing)
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
    }

    private var zoomLabel: String {
        let secondsVisible = editor.visibleFrames / editor.sampleRate
        if secondsVisible >= 1 { return String(format: "%.1f s visible", secondsVisible) }
        return String(format: "%.1f ms visible", secondsVisible * 1000)
    }
}

private struct WaveformRepresentable: NSViewRepresentable {
    var state: WaveformRenderState
    var editor: EditorViewModel

    func makeNSView(context: Context) -> WaveformNSView {
        let view = WaveformNSView()
        view.actions = actions
        return view
    }

    func updateNSView(_ view: WaveformNSView, context: Context) {
        view.actions = actions
        view.state = state
        view.window?.invalidateCursorRects(for: view)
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
            widthChanged: { width in Task { @MainActor in editor.viewWidthChanged(width) } })
    }
}

private struct OverviewRepresentable: NSViewRepresentable {
    var state: WaveformRenderState
    var viewportFrames: Double
    var scrollTo: (Double) -> Void

    func makeNSView(context: Context) -> WaveformOverviewNSView { WaveformOverviewNSView() }

    func updateNSView(_ view: WaveformOverviewNSView, context: Context) {
        view.scrollTo = scrollTo
        view.state = state
        view.viewportFrames = viewportFrames
    }
}
