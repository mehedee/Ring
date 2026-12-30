import SwiftUI

@main
struct RingtoneStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var preferences: PreferencesStore
    @State private var editor: EditorViewModel

    init() {
        let preferences = PreferencesStore()
        _preferences = State(initialValue: preferences)
        _editor = State(initialValue: EditorViewModel(preferences: preferences))
    }

    var body: some Scene {
        Window("Ring", id: "main") {
            ContentView(editor: editor)
                .onAppear {
                    appDelegate.editor = editor
                    preferences.applyAppearance()
                    preferences.applyAppIcon()
                    preferences.pruneMissingRecents()
                }
        }
        .defaultSize(width: 1180, height: 700)
        .commands { AppCommands(editor: editor, preferences: preferences) }

        Settings {
            SettingsView(preferences: preferences, clearCache: editor.clearCache, cacheSize: editor.cacheSize)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var editor: EditorViewModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        editor?.applicationWillTerminate()
    }

    /// Files opened from Finder ("Open With") or dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { editor?.open(url) }
    }
}
