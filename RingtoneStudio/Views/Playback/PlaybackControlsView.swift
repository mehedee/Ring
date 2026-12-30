import SwiftUI

struct PlaybackControlsView: View {
    @Bindable var editor: EditorViewModel
    @Binding var showsExactTimes: Bool
    @State private var showsVolume = false

    var body: some View {
        HStack(spacing: 14) {
            Button { editor.togglePlayPause() } label: {
                Image(systemName: editor.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(Color.accentColor.gradient, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(editor.isPlaying ? "Pause (Space)" : "Play the clip (Space)")
            .accessibilityLabel(editor.isPlaying ? "Pause" : "Play the clip")

            Button { editor.restartSelection() } label: { Label("Play from the Start", systemImage: "backward.end.fill").foregroundStyle(Color.primary) }
                .labelStyle(.iconOnly)
                .controlSize(.large)
                .glassButton()
                .help("Play from the start of the clip (Return)")

            clock

            Picker("What you hear", selection: $editor.previewMode) {
                ForEach(PreviewMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .fixedSize()
            .help("Processed is what your iPhone will play. Original is the same clip, untouched.")

            if editor.isPreparingPreview {
                ProgressView().controlSize(.small)
            } else {
                Text(editor.previewMode == .processed ? "What your iPhone will play" : "The same clip, untouched")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button { showsVolume = true } label: { Label("Volume", systemImage: "speaker.wave.2").foregroundStyle(Color.primary) }
                    .help("Playback volume. The export is not affected.")
                    .popover(isPresented: $showsVolume, arrowEdge: .top) {
                        Slider(value: $editor.volume, in: 0...1) { Text("Volume") } minimumValueLabel: { Image(systemName: "speaker") } maximumValueLabel: { Image(systemName: "speaker.wave.3") }
                            .labelsHidden()
                            .frame(width: 200)
                            .padding(14)
                    }
                toggle("Loop", "repeat", isOn: editor.loopSelection, help: "Repeat the clip (L)") { editor.toggleLoop() }
                toggle("Exact Times", "slider.horizontal.3", isOn: showsExactTimes, help: "Type exact times") { showsExactTimes.toggle() }
            }
            .labelStyle(.iconOnly)
            .controlSize(.large)
            .glassButton()
            .fixedSize()
        }
    }

    private var clock: some View {
        let start = min(max(editor.playheadFrame, editor.selection.start), editor.selection.end) - editor.selection.start
        func text(_ frames: Int64) -> String { TimeCode.compact(seconds: (Double(frames) / editor.sampleRate).rounded(.down), fractionDigits: 0) }
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(text(start)).font(.title.weight(.medium))
            Text("of \(text(editor.selection.length))").foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Position in the clip")
    }

    private func toggle(_ title: String, _ symbol: String, isOn: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).foregroundStyle(isOn ? Color.accentColor : Color.primary)
        }
        .help(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
