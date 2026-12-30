import AppKit
import SwiftUI

struct ExportSheet: View {
    @State var model: ExportViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var showsFormat = false

    var body: some View {
        // A stack, not a Group: a Group would run `onDisappear` at every phase change.
        VStack(spacing: 0) {
            switch model.phase {
            case .editing, .failed:
                configuration
            case let .exporting(stage, fraction):
                progress(stage: stage, fraction: fraction)
            case .finished(let result):
                ExportResultView(model: model, result: result) { dismiss() }
            }
        }
        .frame(width: 480)
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .interactiveDismissDisabled(model.isExporting)
        .task { await model.suggestName() }
        .onDisappear { model.close() }
    }

    // MARK: Configuration

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Export ringtone").font(.title2.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("Name", text: $model.ringtoneName)
                    LabeledContent("Save to") {
                        Button(model.destination.lastPathComponent) { model.chooseDestination() }
                            .help(model.destination.path(percentEncoded: false))
                    }
                    LabeledContent("\(model.selectionDuration.formatted(.number.precision(.fractionLength(0...1)))) second ringtone", value: model.estimatedSize)
                    if model.fileExists {
                        LabeledContent {
                            Button("Use Another Name") { model.useUniqueName() }
                        } label: {
                            Label("“\(model.finalFileName ?? model.fileName)” already exists there.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                    if let issue = model.configurationIssue { problem(issue) }
                    if case .failed(let message) = model.phase { problem(message) }
                }
                Section("Quality and format", isExpanded: $showsFormat) {
                    Picker("Quality", selection: Binding(get: { model.encoding.profile }, set: { model.selectProfile($0) })) {
                        ForEach(EncodingProfile.allCases) { profile in
                            Text(profile.bitrate.map { "\(profile.displayName), \(AudioFormatting.bitrate($0))" } ?? profile.displayName).tag(profile)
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
                    TextField("File name", text: $model.fileName)
                    LabeledContent("Codec", value: "AAC-LC, constrained VBR")
                }
            }
            .frame(height: showsFormat ? 440 : 230)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .glassButton()
                Button("Export") { model.start() }
                    .keyboardShortcut(.defaultAction)
                    .glassButton(prominent: true)
                    .disabled(model.configurationIssue != nil || model.fileExists)
            }
            .controlSize(.large)
            .padding([.horizontal, .bottom], 20)
        }
    }

    private func problem(_ message: String) -> some View {
        Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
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
    @State private var airDropUnavailable = false
    @State private var showsDetails = false
    let model: ExportViewModel
    let result: ExportResult
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green).padding(.top, 24)
            Text("Ringtone exported").font(.title2.weight(.semibold)).padding(.top, 10)
            Text(result.url.lastPathComponent).foregroundStyle(.secondary).padding(.horizontal, 20)

            Form {
                Section("File details", isExpanded: $showsDetails) {
                    LabeledContent("Size", value: AudioFormatting.bytes(result.fileSize))
                    LabeledContent("Length", value: String(format: "%.3f s (clip %.3f s)", result.duration, result.expectedDuration))
                    LabeledContent("Format", value: "\(result.codec), \(AudioFormatting.sampleRate(result.sampleRate)), \(AudioFormatting.channels(result.channels))")
                    LabeledContent("Bitrate", value: "\(AudioFormatting.bitrate(result.averageBitrate)) average, \(AudioFormatting.bitrate(result.targetBitrate)) target")
                    LabeledContent("Quality", value: result.profileName)
                    LabeledContent("Encoder", value: result.encoderPath.rawValue)
                    LabeledContent("Priming and padding", value: "\(result.primingFrames) and \(result.remainderFrames) frames, trimmed on playback")
                }
            }
            .frame(height: showsDetails ? 330 : 80)

            HStack(spacing: 8) {
                Button("Play File") { model.play(result) }
                Button("Show in Finder") { model.reveal(result) }
                Spacer()
                Button("Done", action: done).keyboardShortcut(.cancelAction)
                Button("Send to iPhone") { sendToPhone() }
                    .keyboardShortcut(.defaultAction)
                    .glassButton(prominent: true)
                    .help("Turn on AirDrop on your iPhone first")
            }
            .glassButton()
            .controlSize(.large)
            .padding(20)
        }
        .alert("AirDrop Unavailable", isPresented: $airDropUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Turn on AirDrop on your Mac and iPhone, then try again.")
        }
    }

    private func sendToPhone() {
        if let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [result.url]) {
            service.perform(withItems: [result.url])
        } else {
            airDropUnavailable = true
        }
    }
}
