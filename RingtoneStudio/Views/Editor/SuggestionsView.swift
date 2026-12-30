import SwiftUI

/// The best parts of the song, and a way to ask for something else.
struct SuggestionsView: View {
    var editor: EditorViewModel
    @State private var isAsking = false

    var body: some View {
        HStack(spacing: 10) {
            if editor.isFindingSuggestions {
                note { ProgressView().controlSize(.small); Text("Finding the best parts") }
            } else if let failure = editor.suggestionFailure {
                note {
                    Text("The song couldn’t be analyzed. \(failure)")
                    Button("Try Again") { editor.findClipSuggestions(editor.clipRequest, selectBest: true) }.buttonStyle(.link)
                }
            } else if let clips = editor.clipSuggestions, !clips.isEmpty {
                ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in card(index, clip) }
            } else if editor.clipSuggestions != nil {
                note { Text(emptyMessage) }
            } else {
                note {
                    Text("Ring can find the best parts of this song.")
                    Button("Find Them") { editor.findClipSuggestions(selectBest: true) }.buttonStyle(.link)
                }
            }
            if editor.clipSuggestions != nil, !fitsWhole {
                Button { isAsking = true } label: {
                    Label("Find Another", systemImage: "sparkles").frame(maxHeight: .infinity).padding(.horizontal, 6)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
                .glassPanel(cornerRadius: 14, interactive: true)
                .disabled(editor.isFindingSuggestions)
                .popover(isPresented: $isAsking, arrowEdge: .top) { AskView(editor: editor) }
            }
        }
        .frame(height: 50)
    }

    private var fitsWhole: Bool { editor.totalFrames <= (editor.rules?.maximumFrames ?? 0) }

    private var emptyMessage: String {
        fitsWhole ? "This song is \(Int(Double(editor.totalFrames) / editor.sampleRate)) seconds, so the whole thing fits as a ringtone."
            : "Nothing matched. Try a different description."
    }

    private func note(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) { content() }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .glassPanel(cornerRadius: 14)
    }

    private func card(_ index: Int, _ clip: ClipSuggestion) -> some View {
        let selected = clip.selection == editor.selection
        let time = TimeCode.compact(seconds: Double(clip.selection.start) / editor.sampleRate, fractionDigits: 0)
        return Button { editor.playSuggestedClip(clip) } label: {
            HStack(spacing: 10) {
                Text("\(index + 1)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .frame(width: 22, height: 22)
                    .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(index == 0 ? "Best pick, \(time)" : time).fontWeight(.semibold).monospacedDigit()
                    Text(clip.reason).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassPanel(cornerRadius: 14, interactive: true)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.accentColor, lineWidth: selected ? 1.5 : 0))
        .help("Play from \(time). \(clip.reason).")
        .accessibilityLabel("Suggestion \(index + 1), starts at \(time). \(clip.reason)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AskView: View {
    var editor: EditorViewModel
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let request = editor.clipRequest
        VStack(alignment: .leading, spacing: 12) {
            Text("What kind of clip do you want?").font(.headline)
            TextField("Something calmer, about 15 seconds", text: $text)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($focused)
                .onSubmit {
                    if !text.trimmingCharacters(in: .whitespaces).isEmpty { editor.findClipSuggestions(describedAs: text) }
                }
            HStack(spacing: 6) {
                mood("The catchy part", .catchy)
                mood("More energy", .energetic)
                mood("Calmer", .calm)
                chip("Later in the song", on: request.part == .ending) { $0.part = request.part == .ending ? .any : .ending }
                chip("15 seconds", on: request.length == 15) { $0.length = request.length == 15 ? nil : 15 }
            }
            Text(status).font(.caption).foregroundStyle(.secondary).accessibilityAddTraits(.updatesFrequently)
        }
        .padding(18)
        .fixedSize()
        .onAppear { focused = true }
    }

    /// Says what was understood, so a misread request is easy to spot.
    private var status: String {
        if editor.isFindingSuggestions { return "Looking…" }
        let request = editor.clipRequest
        guard !request.isEmpty else { return text.isEmpty ? "Runs on this Mac. Your audio never leaves it." : "Try words like calmer, more energy, catchy, later, or a length in seconds." }
        var parts: [String] = []
        if request.mood != .any { parts.append(request.mood.rawValue) }
        if request.part != .any { parts.append("from the \(request.part.rawValue)") }
        if let length = request.length { parts.append("\(length.formatted()) seconds") }
        let found = editor.clipSuggestions?.count ?? 0
        return (found == 0 ? "Nothing matched: " : "Showing \(found): ") + parts.joined(separator: ", ")
    }

    private func mood(_ title: String, _ mood: ClipRequest.Mood) -> some View {
        chip(title, on: editor.clipRequest.mood == mood) { $0.mood = $0.mood == mood ? .any : mood }
    }

    private func chip(_ title: String, on: Bool, change: @escaping (inout ClipRequest) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: { _ in
            var request = editor.clipRequest
            change(&request)
            editor.findClipSuggestions(request, selectBest: true)
        }))
        .toggleStyle(.button)
        .buttonBorderShape(.capsule)
        .fixedSize()
    }
}
