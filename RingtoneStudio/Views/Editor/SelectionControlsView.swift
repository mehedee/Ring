import SwiftUI

/// Exact start, end and length. Hidden until asked for.
struct SelectionControlsView: View {
    @Bindable var editor: EditorViewModel

    private func ms(_ frames: Int64) -> Int64 { TimeCode.milliseconds(fromFrames: frames, sampleRate: editor.sampleRate) }

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            TimeCodeField(title: "Start", milliseconds: ms(editor.selection.start),
                          onCommit: { editor.applyTypedTime($0, field: .start) },
                          onStep: { editor.nudgeStart(by: $0) })
            TimeCodeField(title: "End", milliseconds: ms(editor.selection.end),
                          onCommit: { editor.applyTypedTime($0, field: .end) },
                          onStep: { editor.nudgeEnd(by: $0) })
            TimeCodeField(title: "Length", milliseconds: ms(editor.selection.length),
                          onCommit: { editor.applyTypedTime($0, field: .duration) },
                          onStep: { editor.nudgeLength(by: $0) })
            VStack(alignment: .leading, spacing: 3) {
                Text("Step").font(.caption).foregroundStyle(.secondary)
                Picker("Step", selection: $editor.nudgeStep) {
                    ForEach(NudgeStep.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Used by the steppers, ↑ and ↓ in a field, ⌥← and ⌥→ for the start, and ⌥⇧← and ⌥⇧→ for the end")
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .glassPanel(cornerRadius: 14)
        .help("A ringtone is 1 to 30 seconds long")
    }
}
