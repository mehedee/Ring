import SwiftUI

/// Editable `HH:MM:SS.mmm` field with stepper. The text commits on Return or focus loss;
/// invalid input reverts to the current value. ↑/↓ step by the selected increment.
struct TimeCodeField: View {
    let title: String
    let milliseconds: Int64
    var onCommit: (String) -> Bool
    var onStep: (Int64) -> Void

    @State private var text = ""
    @State private var invalid = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                TextField(title, text: $text)
                    .labelsHidden()
                    .font(.body.monospacedDigit())
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 118)
                    .focused($focused)
                    .onSubmit(commit)
                    .onKeyPress(.upArrow) { onStep(1); return .handled }
                    .onKeyPress(.downArrow) { onStep(-1); return .handled }
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.red, lineWidth: invalid ? 1.5 : 0))
                    .accessibilityLabel(title)
                    .accessibilityValue(TimeCode.format(milliseconds: milliseconds))
                Stepper(title, onIncrement: { onStep(1) }, onDecrement: { onStep(-1) })
                    .labelsHidden()
                    .accessibilityLabel("Adjust \(title.lowercased())")
            }
        }
        .onAppear { text = TimeCode.format(milliseconds: milliseconds) }
        .onChange(of: milliseconds) { _, value in
            // The value only changes through handles, steppers or commits (typing alone never changes it),
            // so mirroring it keeps fields and waveform synchronized.
            text = TimeCode.format(milliseconds: value)
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { commit() }
        }
    }

    private func commit() {
        if TimeCode.parseMilliseconds(text) != nil, onCommit(text) {
            invalid = false
        } else {
            invalid = true
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                invalid = false
            }
        }
        text = TimeCode.format(milliseconds: milliseconds)
    }
}
