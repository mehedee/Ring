import SwiftUI

/// Menu bar commands. Only modifier shortcuts live here; single-key shortcuts are handled by
/// `KeyboardShortcutHandler` so they never steal keystrokes from text fields.
struct AppCommands: Commands {
    let editor: EditorViewModel
    let preferences: PreferencesStore

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Task { await UpdateService.checkAndReport() } }
        }

        CommandGroup(replacing: .newItem) {
            Button("Open Song…") { editor.presentOpenPanel() }
                .keyboardShortcut("o", modifiers: .command)
            Menu("Open Recent") {
                ForEach(preferences.recentFiles, id: \.self) { url in
                    Button(url.lastPathComponent) { editor.open(url) }
                }
                if !preferences.recentFiles.isEmpty {
                    Divider()
                    Button("Clear Menu") { preferences.clearRecents() }
                }
            }
            Divider()
            Button("Export Ringtone…") { editor.presentExport() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!editor.hasDocument)
            Button("Close Song") { editor.closeDocument() }
                .disabled(!editor.hasDocument)
        }

        CommandGroup(after: .toolbar) {
            Button("Zoom In") { editor.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!editor.hasDocument)
            Button("Zoom In") { editor.zoomIn() }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(!editor.hasDocument)
            Button("Zoom Out") { editor.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!editor.hasDocument)
            Button("Show the Clip") { editor.frameSelection() }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(!editor.hasDocument)
            Button("Show the Whole Song") { editor.fitToWindow() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!editor.hasDocument)
            Divider()
            Button(editor.showInspector ? "Hide Sound and Details" : "Show Sound and Details") { editor.showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(!editor.hasDocument)
            Divider()
        }

        CommandMenu("Playback") {
            Group {
                Button(editor.isPlaying ? "Pause  (Space)" : "Play  (Space)") { editor.togglePlayPause() }
                Button("Stop") { editor.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                Button("Play from the Start  (Return)") { editor.restartSelection() }
                Toggle("Loop  (L)", isOn: Binding(get: { editor.loopSelection }, set: { _ in editor.toggleLoop() }))
                Divider()
                Picker("What You Hear", selection: Binding(get: { editor.previewMode }, set: { editor.previewMode = $0 })) {
                    ForEach(PreviewMode.allCases) { Text($0.label).tag($0) }
                }
            }
            .disabled(!editor.hasDocument)
        }

        CommandMenu("Selection") {
            Group {
                Button("Set Start at Playhead  (I)") { editor.setStartAtPlayhead() }
                Button("Set End at Playhead  (O)") { editor.setEndAtPlayhead() }
                Divider()
                Button("Nudge Start Earlier  (⌥←)") { editor.nudgeStart(by: -1) }
                Button("Nudge Start Later  (⌥→)") { editor.nudgeStart(by: 1) }
                Button("Nudge End Earlier  (⌥⇧←)") { editor.nudgeEnd(by: -1) }
                Button("Nudge End Later  (⌥⇧→)") { editor.nudgeEnd(by: 1) }
                Divider()
                Picker("Nudge Step", selection: Binding(get: { editor.nudgeStep }, set: { editor.nudgeStep = $0 })) {
                    ForEach(NudgeStep.allCases) { Text($0.label).tag($0) }
                }
            }
            .disabled(!editor.hasDocument)
        }
    }
}
