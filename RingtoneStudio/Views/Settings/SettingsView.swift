import SwiftUI

struct SettingsView: View {
    @Bindable var preferences: PreferencesStore
    let clearCache: () async throws -> Void
    let cacheSize: () async -> Int64

    var body: some View {
        TabView {
            GeneralSettings(preferences: preferences, clearCache: clearCache, cacheSize: cacheSize)
                .tabItem { Label("General", systemImage: "gearshape") }
            ClipSettings(preferences: preferences)
                .tabItem { Label("New Clips", systemImage: "waveform") }
            ExportSettings(preferences: preferences)
                .tabItem { Label("Export", systemImage: "square.and.arrow.up") }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(width: 500, height: 470)
        .containerBackground(.thickMaterial, for: .window)
    }
}

private struct GeneralSettings: View {
    @Bindable var preferences: PreferencesStore
    let clearCache: () async throws -> Void
    let cacheSize: () async -> Int64
    @State private var showsStorage = false
    @State private var isClearing = false
    @State private var cacheMessage: String?
    @State private var cacheBytes: Int64?
    @State private var isChecking = false

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $preferences.appearance) {
                    ForEach(AppearancePreference.allCases) { Text($0.label).tag($0) }
                }
                Picker("Waveform color", selection: $preferences.waveformColor) {
                    ForEach(WaveformColor.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent {
                    HStack(spacing: 6) { ForEach(AppIconChoice.allCases) { iconButton($0) } }
                } label: {
                    Text("Icon")
                    Text("In the Dock while Ring is open")
                }
                Toggle("Open the sound panel with each song", isOn: $preferences.showInspectorOnOpen)
            }
            Section {
                LabeledContent("Version \(UpdateService.currentVersion)") {
                    Button("Check for Updates") {
                        isChecking = true
                        Task { await UpdateService.checkAndReport(); isChecking = false }
                    }
                    .disabled(isChecking)
                }
            }
            Section("Storage and reset", isExpanded: $showsStorage) {
                LabeledContent {
                    HStack(spacing: 10) {
                        if let cacheBytes {
                            Text(cacheBytes == 0 ? "Empty" : cacheBytes.formatted(.byteCount(style: .file))).monospacedDigit()
                        }
                        Button("Clear") { clear() }.disabled(isClearing || cacheBytes == 0)
                    }
                } label: {
                    Text("Waveform and download cache")
                    if let cacheMessage { Text(cacheMessage) }
                }
                LabeledContent("Recent songs") {
                    Button("Clear") { preferences.clearRecents() }.disabled(preferences.recentFiles.isEmpty)
                }
                LabeledContent("All settings") { Button("Restore Defaults") { preferences.resetToDefaults() } }
            }
        }
        .task { cacheBytes = await cacheSize() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { cacheBytes = await cacheSize() }
        }
    }

    private func iconButton(_ choice: AppIconChoice) -> some View {
        let selected = preferences.appIcon == choice
        return Button { preferences.appIcon = choice } label: {
            VStack(spacing: 2) {
                Image(choice.imageName).resizable().frame(width: 44, height: 44)
                Text(choice.label).font(.caption)
            }
            .padding(6)
            .background(selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: selected ? 1.5 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(choice.label) icon")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func clear() {
        isClearing = true
        Task {
            do {
                try await clearCache()
                cacheMessage = nil
            } catch {
                cacheMessage = "Some files couldn’t be removed. \(error.localizedDescription)"
            }
            cacheBytes = await cacheSize()
            isClearing = false
        }
    }
}

private struct ClipSettings: View {
    @Bindable var preferences: PreferencesStore

    var body: some View {
        Form {
            Section {
                Toggle("Suggest the best parts when a song opens", isOn: $preferences.suggestClips)
                Toggle("Start on the best pick", isOn: $preferences.startOnBestPick).disabled(!preferences.suggestClips)
            }
            Section {
                Stepper(value: $preferences.defaultDuration, in: SelectionRules.minimumDuration...SelectionRules.maximumDuration, step: 1) {
                    LabeledContent("Length", value: "\(Int(preferences.defaultDuration)) s")
                }
                Picker("Sound", selection: $preferences.processingPreset) {
                    ForEach(ProcessingPreset.allCases) { Text($0.displayName).tag($0) }
                }
                fade("Fade in", isOn: $preferences.fadeInEnabled, length: $preferences.fadeInDuration)
                fade("Fade out", isOn: $preferences.fadeOutEnabled, length: $preferences.fadeOutDuration)
                Picker("Fade curve", selection: $preferences.fadeCurve) {
                    ForEach(FadeCurve.allCases) { Text($0.displayName).tag($0) }
                }
            } footer: {
                Text("Used for the next song you open.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func fade(_ title: String, isOn: Binding<Bool>, length: Binding<Double>) -> some View {
        Toggle(title, isOn: isOn)
        if isOn.wrappedValue {
            Stepper(value: length, in: 0.1...10, step: 0.1) {
                LabeledContent("\(title) length", value: String(format: "%.1f s", length.wrappedValue))
            }
        }
    }
}

private struct ExportSettings: View {
    @Bindable var preferences: PreferencesStore

    var body: some View {
        Form {
            Section {
                LabeledContent("Save to") {
                    Button(preferences.exportDirectory.lastPathComponent) { chooseFolder() }
                        .help(preferences.exportDirectory.path(percentEncoded: false))
                }
                Picker("Quality", selection: $preferences.encodingProfile) {
                    ForEach(EncodingProfile.allCases) { Text($0.displayName).tag($0) }
                }
                if preferences.encodingProfile == .custom {
                    Picker("Bitrate", selection: $preferences.bitrate) {
                        ForEach([128_000, 160_000, 192_000, 224_000, 256_000, 288_000, 320_000], id: \.self) {
                            Text(AudioFormatting.bitrate($0)).tag($0)
                        }
                    }
                }
            }
            Section {
                Toggle(isOn: $preferences.cleanUpAfterExport) {
                    Text("Clean up after each export")
                    Text("Clears the cache and deletes the downloaded song when you close the export window. A downloaded song also closes. Your ringtones and your own files stay.")
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = preferences.exportDirectory
        if panel.runModal() == .OK, let url = panel.url { preferences.exportDirectory = url }
    }
}
