import SwiftUI

struct PlaybackControlsView: View {
    @Bindable var editor: EditorViewModel

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                Button { editor.togglePlayPause() } label: {
                    Image(systemName: editor.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 22)
                }
                .help(editor.isPlaying ? "Pause (Space)" : "Play (Space)")
                .accessibilityLabel(editor.isPlaying ? "Pause" : "Play")

                Button { editor.stop() } label: { Image(systemName: "stop.fill").frame(width: 22) }
                    .help("Stop")
                    .accessibilityLabel("Stop")
                    .disabled(editor.playbackState == .stopped)

                Button { editor.restartSelection() } label: { Image(systemName: "backward.end.fill").frame(width: 22) }
                    .help("Restart Selection")
                    .accessibilityLabel("Restart selection")
            }
            .controlSize(.large)

            Divider().frame(height: 22)

            Button { editor.playSelection() } label: { Label("Play Selection", systemImage: "play.rectangle") }
                .help("Play the selected region in the current preview mode")
            Button { editor.playEntireSource() } label: { Label("Play All", systemImage: "waveform") }
                .help("Play the entire original source from the playhead")
            Toggle(isOn: Binding(get: { editor.loopSelection }, set: { _ in editor.toggleLoop() })) {
                Label("Loop", systemImage: "repeat")
            }
            .toggleStyle(.button)
            .help("Loop Selection (L)")

            Divider().frame(height: 22)

            Picker("Preview", selection: $editor.previewMode) {
                ForEach(PreviewMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 270)
            .help("Original source, processed ringtone (fades, gain, EQ…), or the actual AAC encoder output")

            if editor.isPreparingPreview {
                ProgressView().controlSize(.small)
            }

            Spacer(minLength: 8)

            Text(TimeCode.format(frames: editor.playheadFrame, sampleRate: editor.sampleRate))
                .font(.title3.monospacedDigit())
                .foregroundStyle(editor.isPlaying ? Color.primary : Color.secondary)
                .accessibilityLabel("Playback position")
                .help("Playback position")

            HStack(spacing: 4) {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary).font(.caption)
                Slider(value: $editor.volume, in: 0...1)
                    .frame(width: 90)
                    .accessibilityLabel("Playback volume")
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).font(.caption)
            }
            .help("Playback volume (does not affect the export)")
        }
        .buttonStyle(.bordered)
    }
}
