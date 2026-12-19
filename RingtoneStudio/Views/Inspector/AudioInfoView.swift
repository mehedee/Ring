import SwiftUI

struct AudioInfoView: View {
    let info: AudioSourceInfo

    var body: some View {
        Form {
            Section("Source") {
                row("Filename", info.fileName)
                row("Format", info.containerFormat)
                row("Codec", info.codec + (info.isLossless ? " (lossless)" : " (lossy)"))
                row("Bitrate", info.bitrateDescription)
                row("Sample rate", AudioFormatting.sampleRate(info.sampleRate))
                row("Channels", AudioFormatting.channels(info.channelCount))
                row("Duration", TimeCode.format(frames: info.frameCount, sampleRate: info.sampleRate))
                row("Frames", info.frameCount.formatted())
                row("File size", AudioFormatting.bytes(info.fileSize))
                row("Bit depth", info.bitDepthDescription)
            }
            if info.title != nil || info.artist != nil {
                Section("Tags") {
                    if let title = info.title { row("Title", title) }
                    if let artist = info.artist { row("Artist", artist) }
                }
            }
            Section {
                Text(info.isLossless
                     ? "Lossless source: decoded samples are identical to the original."
                     : "Lossy source: it is decoded to 32-bit float for editing; that is not the original bit depth.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
        }
    }
}
