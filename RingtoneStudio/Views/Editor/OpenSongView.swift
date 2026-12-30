import SwiftUI

/// One YouTube download at a time. Owned by the window, so closing the popover doesn't stop it.
@MainActor
@Observable
final class LinkImport {
    var link = ""
    private(set) var failure: String?
    private(set) var progress: YouTubeImportProgress?
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(opening open: @escaping (URL, URL) -> Void) {
        guard progress == nil else { return }
        guard let video = YouTubeImportService.videoURL(link) else {
            failure = link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Paste a YouTube link first."
                : "That isn’t a link to a single YouTube video. Open the video and copy its link."
            return
        }
        failure = nil
        progress = .preparing
        task = Task {
            do {
                let download = try await YouTubeImportService().download(video) { self.progress = $0 }
                if Task.isCancelled {
                    YouTubeImportService.releaseDownload(download.directory)
                } else {
                    link = ""
                    open(download.file, download.directory)
                }
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
            progress = nil
        }
    }

    func cancel() { task?.cancel() }
}

/// Paste a link or choose a file. Shown on the start window and from the + button.
struct OpenSongView: View {
    var editor: EditorViewModel
    @Bindable var link: LinkImport
    var opened: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let progress = link.progress {
                downloading(progress)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "link").foregroundStyle(.secondary)
                    TextField("Paste a YouTube link", text: $link.link)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .onSubmit(start)
                    Button("Get Song", action: start)
                        .glassButton(prominent: true)
                        .controlSize(.large)
                }
                if let failure = link.failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                HStack(spacing: 12) {
                    Button { editor.presentOpenPanel(); opened() } label: { Label("Choose a File", systemImage: "folder") }
                        .glassButton()
                        .controlSize(.large)
                        .help("Choose a File (⌘O)")
                    Text("Only download videos you have the right to use.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 520)
    }

    private func start() {
        link.start { file, directory in
            editor.openDownloaded(file, directory: directory)
            opened()
        }
    }

    private func downloading(_ progress: YouTubeImportProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title(progress)).font(.headline)
                Spacer()
                Button("Cancel") { link.cancel() }.buttonStyle(.link)
            }
            if case let .downloading(bytes, total, rate, eta) = progress {
                ProgressView(value: total.map { min(1, Double(bytes) / Double($0)) })
                Text(details(bytes: bytes, total: total, rate: rate, eta: eta))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
        }
        .padding(4)
    }

    private func title(_ progress: YouTubeImportProgress) -> String {
        switch progress {
        case .preparing: "Reading the video"
        case .downloading: "Downloading audio"
        case .choosingCompatibleAudio: "Keeping only the audio"
        case .checking: "Checking the audio"
        }
    }

    private func details(bytes: Int64, total: Int64?, rate: Int64?, eta: Int?) -> String {
        let downloaded = AudioFormatting.bytes(bytes)
        var details = [total.map { downloaded + " of " + AudioFormatting.bytes($0) } ?? downloaded]
        if let rate { details.append(AudioFormatting.bytes(rate) + "/s") }
        if let eta { details.append(TimeCode.compact(seconds: Double(eta), fractionDigits: 0) + " left") }
        return details.joined(separator: ", ")
    }
}
