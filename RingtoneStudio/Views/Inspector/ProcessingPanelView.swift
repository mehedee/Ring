import SwiftUI

/// Preset, loudness and fades, with gain, equalizer and limits under Advanced.
struct ProcessingPanelView: View {
    @Bindable var editor: EditorViewModel
    @State private var showAdvanced = false

    var body: some View {
        Form {
            Section {
                Picker("Preset", selection: Binding(get: { editor.processing.preset }, set: { editor.applyPreset($0) })) {
                    ForEach(ProcessingPreset.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle(isOn: Binding(get: { editor.processing.normalizationEnabled && editor.processing.limiterEnabled },
                                     set: { on in editor.editProcessing { $0.normalizationEnabled = on; $0.limiterEnabled = on } })) {
                    Text("Louder on iPhone")
                    Text("Raises quiet clips and limits peaks")
                }
            } footer: {
                Text(editor.processing.preset.summary).font(.caption).foregroundStyle(.secondary)
            }

            Section {
                fadeRow(title: "Fade in", enabled: $editor.fades.fadeInEnabled, duration: $editor.fades.fadeInDuration, curve: $editor.fades.fadeInCurve)
                fadeRow(title: "Fade out", enabled: $editor.fades.fadeOutEnabled, duration: $editor.fades.fadeOutDuration, curve: $editor.fades.fadeOutCurve)
            }

            Section("Advanced", isExpanded: $showAdvanced) {
                gain
                advanced
            }

            if editor.clippingWarning != nil || !(editor.processedResult?.notes ?? []).isEmpty {
                Section {
                    if let warning = editor.clippingWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                    }
                    ForEach(editor.processedResult?.notes ?? [], id: \.self) { note in
                        Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func fadeRow(title: String, enabled: Binding<Bool>, duration: Binding<Double>, curve: Binding<FadeCurve>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(title, isOn: enabled)
            if enabled.wrappedValue {
                HStack {
                    Slider(value: Binding(get: { duration.wrappedValue }, set: { duration.wrappedValue = ($0 * 10).rounded() / 10 }),
                           in: 0.1...max(0.2, editor.maximumFadeDuration))
                    Text(String(format: "%.1f s", duration.wrappedValue))
                        .font(.callout.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
                Picker("Curve", selection: curve) {
                    ForEach(FadeCurve.allCases) { Text($0.displayName).tag($0) }
                }
            }
        }
    }

    @ViewBuilder
    private var gain: some View {
        LabeledContent("Gain") {
            HStack {
                Slider(value: Binding(get: { editor.processing.gainDB },
                                      set: { v in editor.editProcessing { $0.gainDB = ProcessingSettings.roundedGain(v) } }),
                       in: ProcessingSettings.gainRange)
                Text(String(format: "%+.1f dB", editor.processing.gainDB))
                    .font(.callout.monospacedDigit())
                    .frame(width: 62, alignment: .trailing)
            }
        }
        if editor.processing.gainDB != 0 {
            Button("Reset Gain") { editor.editProcessing { $0.gainDB = 0 } }
        }
    }

    @ViewBuilder
    private var advanced: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Equalizer", isOn: Binding(get: { editor.processing.eqEnabled },
                                              set: { v in editor.editProcessing { $0.eqEnabled = v } }))
            if editor.processing.eqEnabled {
                Toggle(String(format: "High-pass %.0f Hz (12 dB/oct)", editor.processing.highPassFrequency),
                       isOn: Binding(get: { editor.processing.highPassEnabled },
                                     set: { v in editor.editProcessing { $0.highPassEnabled = v } }))
                ForEach(Array(editor.processing.bands.enumerated()), id: \.offset) { index, band in
                    HStack {
                        Text(band.label).font(.callout.monospacedDigit()).frame(width: 56, alignment: .leading)
                        Slider(value: Binding(get: { editor.processing.bands[index].gainDB },
                                              set: { v in editor.editProcessing { $0.bands[index].gainDB = (v * 2).rounded() / 2 } }),
                               in: ProcessingSettings.eqGainRange)
                        Text(String(format: "%+.1f", band.gainDB))
                            .font(.callout.monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(band.label) band")
                }
                Button("Flatten EQ") { editor.editProcessing { $0.bands = ProcessingSettings.flatBands; $0.highPassEnabled = false } }
            }

            Divider()

            Toggle("Loudness normalization", isOn: Binding(get: { editor.processing.normalizationEnabled },
                                                           set: { v in editor.editProcessing { $0.normalizationEnabled = v } }))
            if editor.processing.normalizationEnabled {
                HStack {
                    Text("Target").frame(width: 56, alignment: .leading)
                    Slider(value: Binding(get: { editor.processing.targetLUFS },
                                          set: { v in editor.editProcessing { $0.targetLUFS = v.rounded() } }),
                           in: ProcessingSettings.loudnessRange)
                    Text(String(format: "%.0f LUFS", editor.processing.targetLUFS))
                        .font(.callout.monospacedDigit()).frame(width: 66, alignment: .trailing)
                }
                HStack {
                    Text("Ceiling").frame(width: 56, alignment: .leading)
                    Slider(value: Binding(get: { editor.processing.truePeakCeilingDB },
                                          set: { v in editor.editProcessing { $0.truePeakCeilingDB = (v * 10).rounded() / 10 } }),
                           in: -6...0)
                    Text(String(format: "%.1f dBTP", editor.processing.truePeakCeilingDB))
                        .font(.callout.monospacedDigit()).frame(width: 66, alignment: .trailing)
                }
                Text("Gain only — no compression. Without the limiter the gain stops at the true-peak ceiling.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Divider()

            Toggle("Peak limiter", isOn: Binding(get: { editor.processing.limiterEnabled },
                                                 set: { v in editor.editProcessing { $0.limiterEnabled = v } }))
            if editor.processing.limiterEnabled {
                HStack {
                    Text("Ceiling").frame(width: 56, alignment: .leading)
                    Slider(value: Binding(get: { editor.processing.limiterCeilingDB },
                                          set: { v in editor.editProcessing { $0.limiterCeilingDB = (v * 10).rounded() / 10 } }),
                           in: -6...0)
                    Text(String(format: "%.1f dB", editor.processing.limiterCeilingDB))
                        .font(.callout.monospacedDigit()).frame(width: 66, alignment: .trailing)
                }
            }
        }
        .padding(.top, 6)
    }
}
