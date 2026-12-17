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
    /// Nil: again with `current`; else the menu's new choice.
    let run: (NanoAIDirection?) -> Void

    @State private var prompting = false
    @State private var text = ""

    var body: some View {
        menu
            .fixedSize()
            .help(help)
            .popover(isPresented: $prompting, arrowEdge: .bottom) { promptPanel }
    }

    @ViewBuilder
    private var menu: some View {
        let base = Menu {
            Section("Mood") {
                ForEach(NanoMood.allCases) { mood in
                    Toggle(isOn: Binding(get: { current.prompt == nil && current.mood == mood },
                                         set: { _ in run(NanoAIDirection(mood: mood)) })) {
                        Label(mood.label, systemImage: mood.symbol)
                    }
                }
            }
            Divider()
            Toggle(isOn: Binding(get: { current.prompt != nil }, set: { _ in open() })) {
                Label("Prompt…", systemImage: "text.bubble")
            }
        } label: {
            if let title {
                Label(current.isDefault ? title : "\(title) · \(current.label)", systemImage: "sparkles")
                    .lineLimit(1)
            } else {
                Label("Write with AI", systemImage: "sparkles").labelStyle(.iconOnly)
            }
        } primaryAction: {
            run(nil)
        }
        if title == nil {
            base.menuStyle(.borderlessButton).menuIndicator(.visible)
                .accessibilityLabel("Write with AI")
        } else {
            base.menuStyle(.button)
        }
    }

    private func open() {
        text = current.prompt ?? ""
        prompting = true
    }

    private var promptPanel: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Text("Tell the AI what you want").font(.headline)
            TextField(promptExample, text: $text, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Instructions for the AI")
            Text("Used instead of a mood, until you pick one.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { prompting = false }.keyboardShortcut(.cancelAction)
                Button("Run") {
                    run(NanoAIDirection(prompt: text))
                    prompting = false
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
