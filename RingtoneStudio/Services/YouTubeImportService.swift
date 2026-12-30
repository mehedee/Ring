import AVFoundation
import Foundation
import Darwin

struct YouTubeImportError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum YouTubeImportProgress: Equatable {
    case preparing
    case downloading(bytes: Int64, total: Int64?, rate: Int64?, eta: Int?)
    case checking
    case choosingCompatibleAudio
}

@MainActor
struct YouTubeImportService {
    let helpers: URL
    private static let directoryPrefix = "Ring-YouTube-"
    private static var activeDownloads: Set<String> = []

    init(helpers: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers", directoryHint: .isDirectory)) {
        self.helpers = helpers
    }

    /// Accept only a single YouTube video and discard tracking and playlist parameters.
    static func videoURL(_ input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let parts = URLComponents(string: candidate),
              ["http", "https"].contains(parts.scheme?.lowercased()), parts.user == nil, parts.password == nil,
              parts.port == nil, let host = parts.host?.lowercased() else { return nil }
        let path = parts.path.split(separator: "/")
        let id: String?
        switch host {
        case "youtu.be":
            id = path.count == 1 ? path.first.map(String.init) : nil
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
            if path == ["watch"] || path == ["playlist"] {
                id = parts.queryItems?.first(where: { $0.name == "v" })?.value
            } else if path.count == 2, let kind = path.first, ["shorts", "live", "embed"].contains(kind) {
                id = String(path[1])
            } else {
                id = nil
            }
        default:
            return nil
        }
        guard let id, id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=" + id)
    }

    /// Download a single native audio stream. If YouTube only offers AAC inside
    /// an MP4, extract an audio-only M4A using the macOS export session.
    func download(_ video: URL, progress: (YouTubeImportProgress) -> Void = { _ in }) async throws -> (file: URL, directory: URL) {
        let manager = FileManager.default
        let downloader = helpers.appending(path: "yt-dlp")
        let runtime = helpers.appending(path: "deno")
        guard manager.isExecutableFile(atPath: downloader.path), manager.isExecutableFile(atPath: runtime.path) else {
            throw YouTubeImportError(message: "The YouTube helpers are missing. Install Ring again from its disk image.")
        }
        let directory = manager.temporaryDirectory.appending(path: Self.directoryPrefix + "\(getpid())-" + UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        Self.activeDownloads.insert(directory.standardizedFileURL.path)
        var keepDirectory = false
        defer { if !keepDirectory { Self.releaseDownload(directory) } }

        progress(.preparing)
        var file = try await fetch(video, format: "bestaudio[ext=m4a]/best[ext=mp4][acodec!=none]",
                                   downloader: downloader, runtime: runtime, directory: directory, progress: progress)
        if file.pathExtension.lowercased() == "mp4" {
            progress(.choosingCompatibleAudio)
            file = try await extractAudio(from: file)
        }
        progress(.checking)
        guard try await canDecode(file) else {
            throw YouTubeImportError(message: "The audio YouTube provided could not be opened by macOS.")
        }
        try Task.checkCancellation()
        keepDirectory = true
        return (file, directory)
    }

    static func releaseDownload(_ directory: URL) {
        activeDownloads.remove(directory.standardizedFileURL.path)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Clear Ring-owned temporary downloads from terminated instances. Active
    /// imports and open documents are leased until the editor releases them.
    static func clearInactiveDownloads() throws {
        for item in try inactiveDownloads() { try FileManager.default.removeItem(at: item) }
    }

    static func inactiveDownloads() throws -> [URL] {
        var inactive: [URL] = []
        let manager = FileManager.default
        let directory = manager.temporaryDirectory
        for item in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
            guard item.lastPathComponent.hasPrefix(directoryPrefix),
                  !activeDownloads.contains(item.standardizedFileURL.path) else { continue }
            let tail = String(item.lastPathComponent.dropFirst(directoryPrefix.count))
            let values = try item.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            if let separator = tail.firstIndex(of: "-"),
               let pid = Int32(tail[..<separator]), pid > 0,
               UUID(uuidString: String(tail[tail.index(after: separator)...])) != nil {
                if pid != getpid(), kill(pid, 0) == 0 || errno == EPERM { continue }
            } else {
                guard UUID(uuidString: tail) != nil,
                      let modified = values.contentModificationDate,
                      Date().timeIntervalSince(modified) > 24 * 60 * 60 else { continue }
            }
            inactive.append(item)
        }
        return inactive
    }

    private func extractAudio(from file: URL) async throws -> URL {
        let asset = AVURLAsset(url: file)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw YouTubeImportError(message: "macOS couldn’t prepare the video’s audio track.")
        }
        let audio = file.deletingPathExtension().appendingPathExtension("m4a")
        try await session.export(to: audio, as: .m4a)
        try FileManager.default.removeItem(at: file)
        return audio
    }

    private func canDecode(_ file: URL) async throws -> Bool {
        do {
            _ = try await AudioImportService().importAudio(at: file)
            return true
        } catch {
            try Task.checkCancellation()
            return false
        }
    }

    /// Run one downloader attempt and read machine-formatted progress independently
    /// from the final path. A regular file avoids filling a subprocess pipe.
    private func fetch(_ video: URL, format: String, downloader: URL, runtime: URL, directory: URL,
                       progress: (YouTubeImportProgress) -> Void) async throws -> URL {
        let output = directory.appending(path: "result.txt")
        let progressFile = directory.appending(path: "progress.txt")
        try Data().write(to: progressFile)
        let writer = try FileHandle(forWritingTo: progressFile)
        let reader = try FileHandle(forReadingFrom: progressFile)
        defer {
            try? writer.close()
            try? reader.close()
            try? FileManager.default.removeItem(at: progressFile)
            try? FileManager.default.removeItem(at: output)
        }
        let process = Process()
        process.executableURL = downloader
        process.arguments = [
            "--ignore-config", "--no-playlist", "--no-plugin-dirs", "--no-cache-dir",
            "--js-runtimes", "deno:" + runtime.path, "--format", format,
            "--newline", "--progress", "--progress-template",
            "download:ring:%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s",
            "--windows-filenames", "--trim-filenames", "120",
            "--paths", directory.path, "--output", "%(title)s [%(id)s].%(ext)s",
            "--print-to-file", "after_move:filepath", output.path, "--no-simulate", "--", video.absoluteString
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["DENO_DIR"] = directory.appending(path: "deno-cache").path
        process.environment = environment
        process.standardOutput = writer
        process.standardError = writer
        try Task.checkCancellation()
        try process.run()
        var partial = ""
        func readProgress() throws {
            guard let chunk = try reader.read(upToCount: 64 * 1024), !chunk.isEmpty else { return }
            let lines = (partial + String(decoding: chunk, as: UTF8.self)).components(separatedBy: "\n")
            partial = lines.last ?? ""
            if let latest = lines.dropLast().reversed().lazy.compactMap(Self.parseProgress).first {
                progress(latest)
            }
        }
        do {
            while process.isRunning {
                try readProgress()
                try await Task.sleep(for: .milliseconds(150))
            }
            try readProgress()
            try Task.checkCancellation()
        } catch {
            if process.isRunning { process.terminate() }
            await Task.detached { process.waitUntilExit() }.value
            throw error
        }
        guard process.terminationStatus == 0 else {
            let diagnostics = (try? String(contentsOf: progressFile, encoding: .utf8))?.lowercased() ?? ""
            if diagnostics.contains("requested format is not available") {
                throw YouTubeImportError(message: "YouTube didn’t offer a Mac-compatible audio format for this video.")
            }
            if diagnostics.contains("sign in") || diagnostics.contains("login required") {
                throw YouTubeImportError(message: "YouTube requires sign-in for this video. Open an accessible video or import a local copy.")
            }
            if diagnostics.contains("unavailable") || diagnostics.contains("private video") {
                throw YouTubeImportError(message: "YouTube reports that this video is unavailable.")
            }
            throw YouTubeImportError(message: "Couldn’t download audio from YouTube. Check your connection and try again.")
        }
        guard let result = try? String(contentsOf: output, encoding: .utf8),
              let path = result.split(whereSeparator: \.isNewline).last else {
            throw YouTubeImportError(message: "Couldn’t download an available audio track. Check the link and your connection, then try again.")
        }
        let file = URL(fileURLWithPath: String(path)).resolvingSymlinksInPath()
        guard file.deletingLastPathComponent() == directory.resolvingSymlinksInPath(),
              FileManager.default.isReadableFile(atPath: file.path) else {
            throw YouTubeImportError(message: "The download did not produce an audio file.")
        }
        return file
    }

    static func parseProgress(_ line: String) -> YouTubeImportProgress? {
        guard line.hasPrefix("ring:") else { return nil }
        let fields = line.dropFirst(5).split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 5, let bytes = Int64(fields[0]), bytes >= 0 else { return nil }
        let total = (Int64(fields[1]) ?? Int64(fields[2])).flatMap { $0 > 0 ? $0 : nil }
        let rate = Double(fields[3]).flatMap { $0 >= 0 && $0 < Double(Int64.max) ? Int64($0) : nil }
        let eta = Int(fields[4]).flatMap { $0 >= 0 ? $0 : nil }
        return .downloading(bytes: bytes, total: total, rate: rate, eta: eta)
    }
}
