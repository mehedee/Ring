import SwiftUI

struct ExportSheet: View {
    @State var model: ExportViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            switch model.phase {
            case .editing, .failed:
                configuration
            case let .exporting(stage, fraction):
                progress(stage: stage, fraction: fraction)
            case .finished(let result):
                ExportResultView(model: model, result: result) {
                    model.stopPlayback()
                    dismiss()
                }
            }
        }
        .frame(width: 520)
        .interactiveDismissDisabled(model.isExporting)
    }

    // MARK: Configuration

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("Ringtone") {
                    TextField("Ringtone name", text: $model.ringtoneName)
                    TextField("File name", text: $model.fileName)
                    if model.fileExists {
                        HStack {
                            Label("A file with this name already exists and will not be overwritten.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange).font(.callout)
                            Spacer()
                            Button("Use Unique Name") { model.useUniqueName() }
                        }
                    }
                    LabeledContent("Destination") {
                        HStack {
                            Text(model.destination.path(percentEncoded: false))
                                .lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(.secondary)
                            Button("Choose…") { model.chooseDestination() }
                        }
                    }
                }
                Section("Encoding") {
                    Picker("Profile", selection: Binding(get: { model.encoding.profile }, set: { model.selectProfile($0) })) {
                        ForEach(EncodingProfile.allCases) { profile in
                            Text(profile.bitrate.map { "\(profile.displayName) — \(AudioFormatting.bitrate($0))" } ?? profile.displayName)
                                .tag(profile)
                        }
                    }
                    if model.encoding.profile == .custom {
                        Picker("Bitrate", selection: $model.encoding.bitrate) {
                            ForEach(model.supportedBitrates, id: \.self) { Text(AudioFormatting.bitrate($0)).tag($0) }
                        }
                    }
                    Picker("Sample rate", selection: $model.encoding.sampleRate) {
                        ForEach(model.sampleRateOptions) { Text($0.label).tag($0) }
                    }
                    Picker("Channels", selection: $model.encoding.channels) {
                        ForEach(ChannelOption.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Codec", value: "MPEG-4 AAC-LC · constrained VBR · max quality")
                    LabeledContent("Output", value: "\(AudioFormatting.sampleRate(model.effectiveSampleRate)) · \(AudioFormatting.channels(model.outputChannels)) · \(String(format: "%.3f s", model.selectionDuration))")
                    LabeledContent("Estimated size", value: model.estimatedSize)
                }
                if let issue = model.configurationIssue {
                    Section {
                        Label(issue, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    }
                }
                if case .failed(let message) = model.phase {
                    Section {
                        Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 430)

            Divider()
            HStack {
                Text("Not bit-identical to Apple's iTunes Plus files; uses the same encoder settings.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export") { model.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.configurationIssue != nil || model.fileExists)
            }
            .padding(16)
        }
    }

    // MARK: Progress

    private func progress(stage: ExportStage, fraction: Double) -> some View {
        VStack(spacing: 16) {
            Text("Exporting “\(model.finalFileName ?? model.fileName)”")
                .font(.headline)
            ProgressView(value: overall(stage: stage, fraction: fraction)) {
                Text(stage.rawValue + "…")
            }
            HStack {
                Spacer()
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
    }

    private func overall(stage: ExportStage, fraction: Double) -> Double {
        switch stage {
        case .rendering: 0.15 * fraction
        case .encoding: 0.15 + 0.8 * fraction
        case .validating: 0.95 + 0.05 * fraction
        }
    }
}

struct ExportResultView: View {
    let model: ExportViewModel
    let result: ExportResult
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.green)
                VStack(alignment: .leading) {
                    Text("Ringtone exported").font(.title3.weight(.semibold))
                    Text(result.url.lastPathComponent).foregroundStyle(.secondary)
                }
            }
            .padding(20)

            Form {
                LabeledContent("File", value: result.url.lastPathComponent)
                LabeledContent("Size", value: AudioFormatting.bytes(result.fileSize))
                LabeledContent("Duration", value: String(format: "%.3f s (selection %.3f s)", result.duration, result.expectedDuration))
                LabeledContent("Codec", value: result.codec)
                LabeledContent("Sample rate", value: AudioFormatting.sampleRate(result.sampleRate))
                LabeledContent("Channels", value: AudioFormatting.channels(result.channels))
                LabeledContent("Bitrate", value: "\(AudioFormatting.bitrate(result.averageBitrate)) average (target \(AudioFormatting.bitrate(result.targetBitrate)), constrained VBR)")
                LabeledContent("Profile", value: result.profileName)
                LabeledContent("Encoder", value: result.encoderPath.rawValue)
                LabeledContent("Priming / padding", value: "\(result.primingFrames) / \(result.remainderFrames) frames (trimmed on playback)")
            }
            .formStyle(.grouped)
            .frame(minHeight: 340)

            Divider()
            HStack {
                Button { model.play(result) } label: { Label("Play Ringtone", systemImage: "play.fill") }
                Button { model.reveal(result) } label: { Label("Reveal in Finder", systemImage: "folder") }
                ShareLink(item: result.url) { Label("Share…", systemImage: "square.and.arrow.up") }
                    .help("Share or AirDrop the ringtone")
                Spacer()
                Button("Export Another") { model.backToEditing() }
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }
}
