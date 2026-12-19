import SwiftUI

/// Start / end / duration fields, nudge increment and fade summary.
struct SelectionControlsView: View {
    @Bindable var editor: EditorViewModel

    private func ms(_ frames: Int64) -> Int64 { TimeCode.milliseconds(fromFrames: frames, sampleRate: editor.sampleRate) }

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            TimeCodeField(title: "Start", milliseconds: ms(editor.selection.start),
                          onCommit: { editor.applyTypedTime($0, field: .start) },
                          onStep: { editor.nudgeStart(by: $0) })
            TimeCodeField(title: "End", milliseconds: ms(editor.selection.end),
                          onCommit: { editor.applyTypedTime($0, field: .end) },
                          onStep: { editor.nudgeEnd(by: $0) })
            TimeCodeField(title: "Duration", milliseconds: ms(editor.selection.length),
                          onCommit: { editor.applyTypedTime($0, field: .duration) },
                          onStep: { editor.nudgeLength(by: $0) })

            VStack(alignment: .leading, spacing: 3) {
                Text("Step")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Step", selection: $editor.nudgeStep) {
                    ForEach(NudgeStep.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 220)
                .help("Increment used by the steppers, ↑/↓ in a field, and ⌥←/→ (start) or ⌥⇧←/→ (end)")
            }

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 3) {
                Text("Limits")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("1 – 30 s")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}
