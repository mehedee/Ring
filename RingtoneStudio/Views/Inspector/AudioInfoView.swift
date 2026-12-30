import SwiftUI

struct AudioInfoSections: View {
    let info: AudioSourceInfo
    @State private var isExpanded = false

    var body: some View {
            Section("Source file", isExpanded: $isExpanded) {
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
                if let title = info.title { row("Title", title) }
                if let artist = info.artist { row("Artist", artist) }
            }
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
        }
    }
}
