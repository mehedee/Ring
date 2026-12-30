import Foundation
import FoundationModels
import Testing
@testable import Ringtone_Studio

@Suite(.serialized)
struct ImportSuggestionTests {
    @MainActor
    @Test func onlySingleYouTubeVideoURLsAreAccepted() {
        let expected = "https://www.youtube.com/watch?v=AbCdEf012_-"
        #expect(YouTubeImportService.videoURL("https://youtu.be/AbCdEf012_-?t=17")?.absoluteString == expected)
        #expect(YouTubeImportService.videoURL(expected + "&list=RDAbCdEf012_-&start_radio=1&index=4&t=25")?.absoluteString == expected)
        #expect(YouTubeImportService.videoURL("youtu.be/AbCdEf012_-?si=tracking")?.absoluteString == expected)
        #expect(YouTubeImportService.videoURL("https://www.youtube.com/playlist?list=playlist&v=AbCdEf012_-#track")?.absoluteString == expected)
        #expect(YouTubeImportService.videoURL("https://www.youtube.com/shorts/AbCdEf012_-")?.absoluteString == expected)
        #expect(YouTubeImportService.videoURL("https://youtube.com.evil.example/watch?v=AbCdEf012_-") == nil)
        #expect(YouTubeImportService.videoURL("https://youtube.com/playlist?list=playlist") == nil)
    }

    @Test func tightlyClusteredMarkersFitInOneRowWithoutOverlapping() {
        let width = 450.0
        let markerWidth = 34.0
        let spacing = 3.0
        let starts: [Int64] = [995, 994, 5, 4, 0, 993, 800, 998, 999, 199, 200, 990]
        let centers = SuggestionMarkerLayout.centers(starts: starts, totalFrames: 1_000,
                                                     width: width, markerWidth: markerWidth, spacing: spacing)
        #expect(centers.count == starts.count)
        #expect(centers.allSatisfy { $0 >= markerWidth / 2 && $0 <= width - markerWidth / 2 })
        let ordered = centers.sorted()
        #expect(zip(ordered, ordered.dropFirst()).allSatisfy { $1 - $0 >= markerWidth + spacing - 0.001 })
        #expect(centers[4] < centers[1])
    }

    @MainActor
    @Test func ringtoneNameUpdatesShortUniqueFileName() throws {
        let directory = try Fixtures.newDirectory()
        let prefs = PreferencesStore(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
        prefs.exportDirectory = directory
        let model = ExportViewModel(editor: EditorViewModel(preferences: prefs))
        try Data().write(to: directory.appending(path: "Moonrise.m4r"))
        model.ringtoneName = "Moonrise"
        #expect(model.fileName == "Moonrise 2.m4r")
        model.fileName = "Personal.m4r"
        #expect(model.finalFileName == "Personal.m4r")
        model.ringtoneName = "A long ringtone name that needs a compact filename for this test"
        #expect(model.fileName.count <= 46)
        #expect(model.fileName == "A long ringtone name that needs a compact.m4r")
    }

    @Test func waveformCacheClearsAndCanRegenerate() async throws {
        let directory = try Fixtures.newDirectory()
        let source = try Fixtures.writePCM(Fixtures.signal(seconds: 1, sampleRate: 8_000, channels: 1),
                                           name: "cache.wav", in: directory)
        let folder = directory.appending(path: "Cache")
        let service = WaveformService(cacheDirectory: folder)
        #expect(await service.cacheSize() == 0)
        _ = try await service.waveform(for: source) { _ in }
        #expect(await service.cacheSize() > 0)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        try await service.clearCache()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(await service.cacheSize() == 0)
        #expect(FileManager.default.fileExists(atPath: source.path))
        _ = try await service.waveform(for: source) { _ in }
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @MainActor
    @Test func downloadProgressUsesActualOrEstimatedSize() {
        #expect(YouTubeImportService.parseProgress("ring:1024|NA|4096|512.5|6") ==
                .downloading(bytes: 1024, total: 4096, rate: 512, eta: 6))
        #expect(YouTubeImportService.parseProgress("ring:1024|2048|4096|NA|NA") ==
                .downloading(bytes: 1024, total: 2048, rate: nil, eta: nil))
        #expect(YouTubeImportService.parseProgress("ring:1024|NA|NA|NA|NA") ==
                .downloading(bytes: 1024, total: nil, rate: nil, eta: nil))
    }

    @MainActor
    @Test(arguments: ["m4a", "mp4"])
    func downloadPrefersNativeAudioAndOpensEditor(container: String) async throws {
        let helpers = try Fixtures.newDirectory()
        let wav = try Fixtures.writePCM(Fixtures.signal(seconds: 2, sampleRate: 44_100, channels: 1),
                                         name: "fixture.wav", in: helpers)
        let aac = helpers.appending(path: "fixture.m4a")
        try FileManager.default.copyItem(at: Fixtures.afconvert(wav, to: "youtube-fallback.m4a",
                                                                 arguments: ["-f", "m4af", "-d", "aac "]), to: aac)
        let downloader = helpers.appending(path: "yt-dlp")
        try """
            #!/bin/sh
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    --paths) target="$2"; shift ;;
                    --format) format="$2"; shift ;;
                    --print-to-file) output="$3"; shift 2 ;;
                esac
                shift
            done
            /usr/bin/printf '%s\\n' 'ring:1024|2048|NA|512|2'
            case "$format" in bestaudio*ext=m4a*) ;; *) exit 2 ;; esac
            file="$target/Downloaded file.\(container)"
            /bin/cp "$(dirname "$0")/fixture.m4a" "$file" || exit 1
            /usr/bin/printf '%s\\n' "$file" > "$output"
            """.write(to: downloader, atomically: true, encoding: .utf8)
        let deno = helpers.appending(path: "deno")
        try "#!/bin/sh\nexit 0\n".write(to: deno, atomically: true, encoding: .utf8)
        for url in [downloader, deno] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        let video = try #require(YouTubeImportService.videoURL("https://youtu.be/AbCdEf012_-"))
        var reports: [YouTubeImportProgress] = []
        let download = try await YouTubeImportService(helpers: helpers).download(video) { reports.append($0) }
        #expect(reports.contains(.downloading(bytes: 1024, total: 2048, rate: 512, eta: 2)))
        #expect(reports.contains(.choosingCompatibleAudio) == (container == "mp4"))
        defer { YouTubeImportService.releaseDownload(download.directory) }
        let info = try await AudioImportService().importAudio(at: download.file)
        #expect(info.fileName == "Downloaded file.m4a")
        #expect(!FileManager.default.fileExists(atPath: download.directory.appending(path: "Downloaded file.mp4").path))
        #expect(abs(info.duration - 2) < 0.05)
        let prefs = PreferencesStore(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
        let editor = EditorViewModel(preferences: prefs, waveforms: WaveformService(cacheDirectory: nil))
        defer { editor.closeDocument() }
        editor.openDownloaded(download.file, directory: download.directory)
        for _ in 0..<150 where editor.clipSuggestions == nil && editor.suggestionFailure == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(editor.clipSuggestions?.isEmpty == true, "a two-second song fits whole")
    }
}
