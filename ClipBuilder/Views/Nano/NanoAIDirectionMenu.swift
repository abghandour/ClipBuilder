import SwiftUI

/// A Nano AI button with a mood menu (docs: user request 2026-12-16): a
/// press runs it again with the mood used last; the menu picks a mood, or
/// Prompt… opens a field for the user's own instructions.
struct NanoAIDirectionMenu: View {
    /// Nil draws the sparkles icon alone (beside a text field).
    let title: String?
    let current: NanoAIDirection
    /// What Prompt…'s field suggests typing.
    let promptExample: String
    let help: String
    /// Passages ready per mood (Suggest Passages); a mood never looked for is missing.
    var ready: [NanoMood: Int] = [:]
    /// Asks the AI for others of the current mood, though some are ready.
    var askAgain: (() -> Void)?
    /// Finds every mood's passages at once; `findingAll` while it runs.
    var findAll: (() -> Void)?
    var findingAll = false
    /// False leaves the mood out of the button, where there is no room for
    /// it; the menu still ticks it.
    var showsMood = true
    /// Opens the prompt field elsewhere, where this menu is built once per
    /// width; nil opens it here.
    var onPrompt: (() -> Void)?
    /// Opens the choice of AI model.
    var onModel: (() -> Void)?
    /// Nil: again with `current`; else the menu's new choice.
    let run: (NanoAIDirection?) -> Void

    @State private var prompting = false

    var body: some View {
        menu
            .fixedSize()
            .help(help)
            .popover(isPresented: $prompting, arrowEdge: .bottom) {
                NanoPromptPanel(example: promptExample, text: current.prompt ?? "",
                                close: { prompting = false }, run: { run(NanoAIDirection(prompt: $0)) })
            }
    }

    @ViewBuilder
    private var menu: some View {
        let base = Menu {
            Section("Mood") {
                ForEach(NanoMood.allCases) { mood in
                    Toggle(isOn: Binding(get: { current.prompt == nil && current.mood == mood },
                                         set: { _ in run(NanoAIDirection(mood: mood)) })) {
                        Label(label(mood), systemImage: mood.symbol)
                    }
                }
            }
            Divider()
            Toggle(isOn: Binding(get: { current.prompt != nil }, set: { _ in open() })) {
                Label("Prompt…", systemImage: "text.bubble")
            }
            if let findAll {
                Divider()
                if let askAgain, let mood = current.savedMood, ready[mood, default: 0] > 0 {
                    Button("Find More \(mood.label)", systemImage: "arrow.clockwise", action: askAgain)
                }
                Button(findingAll ? "Finding All Moods…" : "Find All Moods", systemImage: "square.stack.3d.up", action: findAll)
                    .disabled(findingAll)
            }
            if let onModel {
                Divider()
                Button("AI Model…", systemImage: "gearshape", action: onModel)
            }
        } label: {
            if let title {
                Label(current.isDefault || !showsMood ? title : "\(title) · \(current.label)", systemImage: "sparkles")
                    .lineLimit(1)
            } else {
                Label("Write with AI", systemImage: "sparkles").labelStyle(.iconOnly)
            }
        } primaryAction: {
            run(nil)
        }
        // AppKit can keep the items it first built, with the old counts and
        // tick: a new identity rebuilds them.
        .id(Contents(title: title, current: current, ready: ready, findingAll: findingAll))
        if title == nil {
            base.menuStyle(.borderlessButton).menuIndicator(.visible)
                .accessibilityLabel("Write with AI")
        } else {
            base.menuStyle(.button)
        }
    }

    private struct Contents: Hashable {
        var title: String?
        var current: NanoAIDirection
        var ready: [NanoMood: Int]
        var findingAll: Bool
    }

    private func label(_ mood: NanoMood) -> String {
        guard let count = ready[mood] else { return mood.label }
        return count == 0 ? "\(mood.label) (none found)" : "\(mood.label) (\(count))"
    }

    private func open() {
        if let onPrompt { onPrompt() } else { prompting = true }
    }
}

/// Prompt…'s field: the user's own instructions in place of a mood.
struct NanoPromptPanel: View {
    let example: String
    @State var text: String
    let close: () -> Void
    let run: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Text("Tell the AI what you want").font(.headline)
            TextField(example, text: $text, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Instructions for the AI")
            Text("Used instead of a mood, until you pick one.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Run") {
                    run(text)
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.spaceM)
        .frame(width: 340)
    }
}
