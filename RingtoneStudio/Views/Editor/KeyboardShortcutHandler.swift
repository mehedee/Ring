import AppKit
import SwiftUI

/// Installs a window-local key monitor for single-key editor shortcuts
/// (Space, Return, ←/→, I, O, L, ⌥←/→). Keys pass through untouched while a text field is
/// being edited, while a sheet is open, or when another window is key, so typing is never intercepted.
struct KeyboardShortcutHandler: NSViewRepresentable {
    let editor: EditorViewModel

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.install(view: view, editor: editor)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        private var monitor: Any?

        func install(view: NSView, editor: EditorViewModel) {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
                guard let view, let window = view.window, event.window === window,
                      window.attachedSheet == nil else { return event }
                if window.firstResponder is NSText { return event } // editing a text field
                return Self.handle(event, editor: editor) ? nil : event
            }
        }

        func uninstall() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        static func handle(_ event: NSEvent, editor: EditorViewModel) -> Bool {
            guard editor.hasDocument else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.command) || flags.contains(.control) { return false }
            let shift = flags.contains(.shift)
            let option = flags.contains(.option)

            switch event.keyCode {
            case 49: // Space
                editor.togglePlayPause()
                return true
            case 36, 76: // Return, Enter
                editor.restartSelection()
                return true
            case 123: // ←
                if option { shift ? editor.nudgeEnd(by: -1) : editor.nudgeStart(by: -1) }
                else { editor.movePlayhead(bySeconds: shift ? -1 : -0.1) }
                return true
            case 124: // →
                if option { shift ? editor.nudgeEnd(by: 1) : editor.nudgeStart(by: 1) }
                else { editor.movePlayhead(bySeconds: shift ? 1 : 0.1) }
                return true
            default:
                break
            }
            guard !option, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
            switch key {
            case "i": editor.setStartAtPlayhead(); return true
            case "o": editor.setEndAtPlayhead(); return true
            case "l": editor.toggleLoop(); return true
            default: return false
            }
        }
    }
}
