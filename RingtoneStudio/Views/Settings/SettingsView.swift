import SwiftUI

struct SettingsView: View {
    @Bindable var preferences: PreferencesStore

    var body: some View {
        TabView {
            Form {
                Section("Appearance") {
                    Picker("Appearance", selection: $preferences.appearance) {
                        ForEach(AppearancePreference.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("New selections") {
                    LabeledContent("Default duration") {
                        Stepper(String(format: "%.0f s", preferences.defaultDuration), value: $preferences.defaultDuration,
                                in: SelectionRules.minimumDuration...SelectionRules.maximumDuration, step: 1)
                    }
                    Toggle("Fade in", isOn: $preferences.fadeInEnabled)
                    if preferences.fadeInEnabled {
                        LabeledContent("Fade-in length") {
                            Stepper(String(format: "%.1f s", preferences.fadeInDuration), value: $preferences.fadeInDuration, in: 0.1...10, step: 0.1)
                        }
                    }
                    Toggle("Fade out", isOn: $preferences.fadeOutEnabled)
                    if preferences.fadeOutEnabled {
                        LabeledContent("Fade-out length") {
                            Stepper(String(format: "%.1f s", preferences.fadeOutDuration), value: $preferences.fadeOutDuration, in: 0.1...10, step: 0.1)
                        }
                    }
                    Picker("Fade curve", selection: $preferences.fadeCurve) {
                        ForEach(FadeCurve.allCases) { Text($0.displayName).tag($0) }
                    }
                    Picker("Processing preset", selection: $preferences.processingPreset) {
                        ForEach(ProcessingPreset.allCases) { Text($0.displayName).tag($0) }
                    }
                }
                Section {
                    Button("Clear Recent Files") { preferences.clearRecents() }
                        .disabled(preferences.recentFiles.isEmpty)
                    Button("Restore Defaults") { preferences.resetToDefaults() }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Section("Encoding") {
                    Picker("Profile", selection: $preferences.encodingProfile) {
                        ForEach(EncodingProfile.allCases) { Text($0.displayName).tag($0) }
                    }
                    if preferences.encodingProfile == .custom {
                        Picker("Bitrate", selection: $preferences.bitrate) {
                            ForEach([128_000, 160_000, 192_000, 224_000, 256_000, 288_000, 320_000], id: \.self) {
                                Text(AudioFormatting.bitrate($0)).tag($0)
                            }
                        }
                    } else if let bitrate = preferences.encodingProfile.bitrate {
                        LabeledContent("Bitrate", value: AudioFormatting.bitrate(bitrate))
                    }
                    LabeledContent("Codec", value: "AAC-LC, constrained VBR, max quality")
                }
                Section("Destination") {
                    LabeledContent("Export folder") {
                        HStack {
                            Text(preferences.exportDirectory.path(percentEncoded: false))
                                .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            Button("Choose…") { chooseFolder() }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Export", systemImage: "square.and.arrow.up") }
        }
        .frame(width: 520, height: 520)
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
