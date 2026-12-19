import Charts
import SwiftUI

/// Side-by-side metrics for the original selection and the processed ringtone.
struct AnalysisView: View {
    @Bindable var editor: EditorViewModel

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Measured on the selected region.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if editor.isAnalyzing { ProgressView().controlSize(.small) }
                    Button("Analyze") { editor.runAnalysis() }
                        .disabled(editor.isAnalyzing || editor.isRendering)
                }
            }
            if let original = editor.originalMetrics {
                let processed = editor.processedMetrics
                Section("Levels") {
                    header
                    metric("Peak", original.peakDBFS, processed?.peakDBFS, unit: "dBFS")
                    metric("True peak", original.truePeakDBTP, processed?.truePeakDBTP, unit: "dBTP")
                    metric("RMS (unweighted)", original.rmsDBFS, processed?.rmsDBFS, unit: "dBFS")
                    metric("Integrated loudness", original.integratedLUFS, processed?.integratedLUFS, unit: "LUFS")
                    metric("Crest factor", original.crestFactorDB, processed?.crestFactorDB, unit: "dB")
                    countRow("Samples ≥ 0 dBFS", original.clippedSamples, processed?.clippedSamples)
                    if original.stereoCorrelation != nil {
                        textRow("Stereo correlation",
                                original.stereoCorrelation.map { String(format: "%+.2f", $0) } ?? "—",
                                processed?.stereoCorrelation.map { String(format: "%+.2f", $0) } ?? "—")
                    }
                }
                Section("Spectrum (1/6 octave, long-term average)") {
                    SpectrumChart(original: original.spectrum, processed: processed?.spectrum ?? [])
                        .frame(height: 170)
                }
                Section("Estimated output") {
                    let bitrate = editor.encoding.profile.bitrate ?? editor.encoding.bitrate
                    LabeledContent("Audio data at \(AudioFormatting.bitrate(bitrate))",
                                   value: "≈ " + AudioFormatting.bytes(AudioAnalysisService.estimatedAudioBytes(bitrate: bitrate, duration: original.duration)))
                    Text("Constrained VBR varies with content; container overhead is not included. The exact size is shown after export.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if !editor.isAnalyzing {
                Section {
                    Text("Press Analyze to measure the selection.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if editor.originalMetrics == nil { editor.runAnalysis() } }
    }

    private var header: some View {
        HStack {
            Text("Metric").frame(maxWidth: .infinity, alignment: .leading)
            Text("Original").frame(width: 82, alignment: .trailing)
            Text("Processed").frame(width: 82, alignment: .trailing)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func metric(_ name: String, _ a: Double?, _ b: Double?, unit: String) -> some View {
        textRow(name, a.map { AudioFormatting.decibels($0, unit: unit) } ?? "n/a", b.map { AudioFormatting.decibels($0, unit: unit) } ?? "—")
    }

    private func countRow(_ name: String, _ a: Int, _ b: Int?) -> some View {
        textRow(name, a.formatted(), b.map { $0.formatted() } ?? "—")
    }

    private func textRow(_ name: String, _ a: String, _ b: String) -> some View {
        HStack {
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
            Text(a).frame(width: 82, alignment: .trailing)
            Text(b).frame(width: 82, alignment: .trailing)
        }
        .font(.callout.monospacedDigit())
        .accessibilityElement(children: .combine)
    }
}

private struct SpectrumChart: View {
    let original: [SpectrumPoint]
    let processed: [SpectrumPoint]

    var body: some View {
        Chart {
            ForEach(original) { point in
                LineMark(x: .value("Frequency", log10(point.frequency)), y: .value("Level", max(point.levelDB, -100)),
                         series: .value("Signal", "Original"))
                    .foregroundStyle(by: .value("Signal", "Original"))
            }
            ForEach(processed) { point in
                LineMark(x: .value("Frequency", log10(point.frequency)), y: .value("Level", max(point.levelDB, -100)),
                         series: .value("Signal", "Processed"))
                    .foregroundStyle(by: .value("Signal", "Processed"))
            }
        }
        .chartForegroundStyleScale(["Original": Color.secondary, "Processed": Color.accentColor])
        .chartXScale(domain: log10(20.0)...log10(20_000.0))
        .chartXAxis {
            AxisMarks(values: [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000].map { log10(Double($0)) }) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        let hz = pow(10, v)
                        Text(hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz.rounded()))")
                    }
                }
            }
        }
        .chartYAxisLabel("dB")
        .accessibilityLabel("Frequency spectrum of original and processed audio")
    }
}
