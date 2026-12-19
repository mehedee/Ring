import SwiftUI

struct PlaybackControlsView: View {
    @Bindable var editor: EditorViewModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                transport
                divider
                scopeButtons(compact: false)
                divider
                previewPicker
                preparing
                Spacer(minLength: 8)
                position
                volumeControl
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    transport
                    divider
                    scopeButtons(compact: false)
                    Spacer(minLength: 8)
                    position
                }
                HStack(spacing: 12) {
                    previewPicker
                    preparing
                    Spacer(minLength: 8)
                    volumeControl
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    transport
                    scopeButtons(compact: true)
                    Spacer(minLength: 4)
                    position
                }
                HStack(spacing: 10) {
                    previewPicker
                    preparing
                    Spacer(minLength: 4)
                    volumeControl
                }
            }
        }
        .buttonStyle(.bordered)
    }

    private var divider: some View { Divider().frame(height: 22) }

    private var transport: some View {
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
        .fixedSize()
    }

    private var previewPicker: some View {
        Picker("Preview", selection: $editor.previewMode) {
            ForEach(PreviewMode.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Original source, processed ringtone (fades, gain, EQ…), or the actual AAC encoder output")
        .accessibilityLabel("Preview mode")
    }

    @ViewBuilder
    private var preparing: some View {
        if editor.isPreparingPreview {
            ProgressView().controlSize(.small)
        }
    }

    private var position: some View {
        Text(TimeCode.format(frames: editor.playheadFrame, sampleRate: editor.sampleRate))
            .font(.title3.monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(editor.isPlaying ? Color.primary : Color.secondary)
            .accessibilityLabel("Playback position")
            .accessibilityValue(TimeCode.format(frames: editor.playheadFrame, sampleRate: editor.sampleRate))
            .help("Playback position")
    }

    private var volumeControl: some View {
        HStack(spacing: 4) {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary).font(.caption)
            Slider(value: $editor.volume, in: 0...1)
                .frame(width: 90)
                .accessibilityLabel("Playback volume")
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).font(.caption)
        }
        .fixedSize()
        .help("Playback volume (does not affect the export)")
    }

    private func scopeButtons(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Button { editor.playSelection() } label: {
                Label("Play Selection", systemImage: "play.rectangle")
                    .labelStyle(CompactLabelStyle(compact: compact))
            }
            .help("Play the selected region in the current preview mode")
            Button { editor.playEntireSource() } label: {
                Label("Play All", systemImage: "waveform")
                    .labelStyle(CompactLabelStyle(compact: compact))
            }
            .help("Play the entire original source from the playhead")
            Toggle(isOn: Binding(get: { editor.loopSelection }, set: { _ in editor.toggleLoop() })) {
                Label("Loop", systemImage: "repeat")
                    .labelStyle(CompactLabelStyle(compact: compact))
            }
            .toggleStyle(.button)
            .help("Loop Selection (L)")
        }
        .fixedSize()
    }
}

/// Title + icon when there is room, icon only (title kept for accessibility) when narrow.
private struct CompactLabelStyle: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        if compact {
            Label(configuration).labelStyle(.iconOnly)
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}
