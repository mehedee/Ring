import AppKit

/// Looks for a newer release on GitHub when asked. It downloads nothing and sends nothing about this Mac or its songs.
struct UpdateService: Sendable {
    struct Release: Decodable, Equatable, Sendable {
        let tag_name: String
        let html_url: URL
        var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }
    }

    enum Outcome: Equatable, Sendable { case upToDate, available(Release) }

    struct Failure: LocalizedError { let errorDescription: String? }

    static let releases = "https://github.com/mehedee/Ring/releases"
    static let latest = URL(string: "https://api.github.com/repos/mehedee/Ring/releases/latest")!

    static var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    func check() async throws -> Outcome {
        var request = URLRequest(url: Self.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        return try Self.outcome(data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0, current: Self.currentVersion)
    }

    static func outcome(data: Data, status: Int, current: String) throws -> Outcome {
        guard status == 200 else {
            throw Failure(errorDescription: status == 404 ? "No release has been published yet." : "GitHub didn’t answer as expected (\(status)). Try again later.")
        }
        let release = try JSONDecoder().decode(Release.self, from: data)
        // Only ever send the user to this project's own release page.
        guard release.html_url.absoluteString.hasPrefix(releases + "/") else {
            throw Failure(errorDescription: "The release information isn’t valid.")
        }
        return release.version.compare(current, options: .numeric) == .orderedDescending ? .available(release) : .upToDate
    }

    @MainActor
    static func checkAndReport() async {
        let alert = NSAlert()
        do {
            switch try await UpdateService().check() {
            case .upToDate:
                alert.messageText = "Ring is up to date"
                alert.informativeText = "You have version \(currentVersion), the newest one."
            case .available(let release):
                alert.messageText = "Ring \(release.version) is available"
                alert.informativeText = "You have version \(currentVersion). The release page shows what changed and has the download."
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.html_url) }
                return
            }
        } catch {
            alert.messageText = "Couldn’t check for updates"
            alert.informativeText = error.localizedDescription
        }
        alert.runModal()
    }
}
