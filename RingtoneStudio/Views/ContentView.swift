import SwiftUI

struct ContentView: View {
    @Bindable var editor: EditorViewModel
    @State private var link = LinkImport()
    @State private var isOpening = false
    @State private var isDropTargeted = false

    var body: some View {
        Group {
            if editor.hasDocument {
                EditorView(editor: editor)
            } else {
                StartView(editor: editor, link: link)
            }
        }
        .frame(minWidth: 860, minHeight: 560)
        .containerBackground(.thickMaterial, for: .window)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if editor.isImporting && editor.source == nil {
                ProgressView("Opening").padding(24).glassPanel(cornerRadius: 18)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL) else { return false }
            editor.open(url)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .inspector(isPresented: inspectorBinding) {
            InspectorView(editor: editor)
                .inspectorColumnWidth(min: 300, ideal: 330, max: 440)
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

    private var title: String {
        guard let info = editor.source else { return "Ring" }
        return info.title ?? (info.fileName as NSString).deletingPathExtension
    }

    private var subtitle: String {
        editor.source.map { TimeCode.compact(seconds: $0.duration, fractionDigits: 0) + " song" } ?? ""
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if editor.hasDocument {
            ToolbarItem(placement: .navigation) {
                Button { isOpening = true } label: { Label("Open a Song or Link", systemImage: "plus") }
                    .help("Open a song or link")
                    .popover(isPresented: $isOpening, arrowEdge: .bottom) {
                        OpenSongView(editor: editor, link: link) { isOpening = false }
                    }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            SettingsLink { Label("Settings", systemImage: "gearshape") }.help("Settings (⌘,)")
        }
        if editor.hasDocument {
            ToolbarItem(placement: .primaryAction) {
                Button { editor.showInspector.toggle() } label: { Label("Sound and Details", systemImage: "sidebar.trailing") }
                    .help("Sound and details (⌥⌘I)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { editor.presentExport() } label: { Label("Export", systemImage: "square.and.arrow.up").labelStyle(.titleAndIcon) }
                    .glassButton(prominent: true)
                    .help("Export the ringtone (⌘E)")
            }
        }
    }
}

struct EditorView: View {
    @Bindable var editor: EditorViewModel
    @State private var showsExactTimes = false

    var body: some View {
        VStack(spacing: 12) {
            WaveformEditorView(editor: editor).frame(maxHeight: .infinity)
            SuggestionsView(editor: editor)
            if showsExactTimes { SelectionControlsView(editor: editor) }
            PlaybackControlsView(editor: editor, showsExactTimes: $showsExactTimes)
        }
        .padding([.horizontal, .bottom], 18)
        .padding(.top, 6)
    }
}

struct InspectorView: View {
    @Bindable var editor: EditorViewModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: $editor.inspectorTab) {
                ForEach(InspectorTab.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            switch editor.inspectorTab {
            case .sound: ProcessingPanelView(editor: editor)
            case .details: DetailsView(editor: editor)
            }
        }
        .scrollContentBackground(.hidden)
    }
}

struct StartView: View {
    var editor: EditorViewModel
    var link: LinkImport

    var body: some View {
        VStack(spacing: 22) {
            Image(editor.preferences.appIcon.imageName)
                .resizable()
                .frame(width: 104, height: 104)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Turn any song into a ringtone").font(.largeTitle.weight(.semibold))
                Text("Drop a song anywhere in this window, or paste a link.").font(.title3).foregroundStyle(.secondary)
            }
            OpenSongView(editor: editor, link: link).glassPanel(cornerRadius: 24)
            if !editor.preferences.recentFiles.isEmpty {
                HStack(spacing: 8) {
                    ForEach(editor.preferences.recentFiles.prefix(3), id: \.self) { url in
                        Button { editor.open(url) } label: {
                            Label((url.lastPathComponent as NSString).deletingPathExtension, systemImage: "waveform")
                                .lineLimit(1)
                                .frame(maxWidth: 190)
                        }
                        .glassButton()
                        .controlSize(.large)
                        .help(url.lastPathComponent)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Recent songs")
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
