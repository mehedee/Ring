import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var editor: EditorViewModel
    @State private var isDropTargeted = false

    var body: some View {
        Group {
            if editor.hasDocument {
                EditorView(editor: editor)
            } else {
                EmptyStateView(editor: editor)
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if editor.isImporting && editor.source == nil {
                ProgressView("Opening…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL) else { return false }
            editor.open(url)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .navigationTitle("Ringtone Studio")
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .inspector(isPresented: inspectorBinding) {
            InspectorView(editor: editor)
                .inspectorColumnWidth(min: 300, ideal: 340, max: 460)
        }
        .sheet(isPresented: $editor.isExportPresented) {
            ExportSheet(model: ExportViewModel(editor: editor))
        }
        .alert(item: $editor.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
        .background(KeyboardShortcutHandler(editor: editor))
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(get: { editor.hasDocument && editor.showInspector }, set: { editor.showInspector = $0 })
    }

    private var subtitle: String {
        guard let info = editor.source else { return "" }
        return "\(info.fileName) — \(TimeCode.compact(seconds: info.duration)) · \(info.qualitySummary)"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { editor.presentOpenPanel() } label: { Label("Open Audio", systemImage: "folder") }
                .labelStyle(.titleAndIcon)
                .help("Open Audio (⌘O)")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { editor.presentExport() } label: { Label("Export Ringtone", systemImage: "square.and.arrow.up") }
                .labelStyle(.titleAndIcon)
                .help("Export Ringtone (⌘E)")
                .disabled(!editor.hasDocument)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { editor.showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                .help("Show or hide the inspector")
                .disabled(!editor.hasDocument)
        }
    }
}

struct EditorView: View {
    @Bindable var editor: EditorViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WaveformEditorView(editor: editor)
                .frame(maxHeight: .infinity)
            SelectionControlsView(editor: editor)
            Divider()
            PlaybackControlsView(editor: editor)
        }
        .padding(16)
    }
}

struct InspectorView: View {
    @Bindable var editor: EditorViewModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $editor.inspectorTab) {
                ForEach(InspectorTab.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            Divider()
            switch editor.inspectorTab {
            case .info:
                if let info = editor.source { AudioInfoView(info: info) }
            case .processing:
                ProcessingPanelView(editor: editor)
            case .analysis:
                AnalysisView(editor: editor)
            }
        }
    }
}

struct EmptyStateView: View {
    var editor: EditorViewModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(Color.accentColor)
            VStack(spacing: 6) {
                Text("Drop an audio file here")
                    .font(.title2.weight(.semibold))
                Text("MP3, WAV, M4A, AAC, ALAC, FLAC or AIFF. The original file is never modified.")
                    .foregroundStyle(.secondary)
            }
            Button("Open Audio…") { editor.presentOpenPanel() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut("o", modifiers: .command)
            if !editor.preferences.recentFiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent").font(.caption).foregroundStyle(.secondary)
                    ForEach(editor.preferences.recentFiles.prefix(5), id: \.self) { url in
                        Button { editor.open(url) } label: {
                            Label(url.lastPathComponent, systemImage: "music.note")
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .buttonStyle(.link)
                    }
                }
                .frame(maxWidth: 380)
                .padding(.top, 8)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
