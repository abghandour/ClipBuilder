import SwiftUI

/// "Uses 4 rules from your best posts": opens the rules, to read, change
/// and switch off.
struct NanoPostRulesRow: View {
    @Environment(AppStore.self) private var store
    @State private var open = false

    var body: some View {
        if store.activeProfile.postRules?.isEmpty == false || store.igAccounts.contains(where: \.isOwn) {
            Button { open = true } label: {
                Label(PostRules.line(store.activeProfile.postRules, isOff: store.activeProfile.postRulesOff), systemImage: "chart.line.uptrend.xyaxis")
                    .font(.caption).lineLimit(1)
            }
            .buttonStyle(.borderlessHover)
            .help("What works in your Instagram posts, used when the AI suggests passages and writes titles")
            .popover(isPresented: $open, arrowEdge: .bottom) { PostRulesPanel() }
        }
    }
}

struct PostRulesPanel: View {
    @Environment(AppStore.self) private var store

    private var rules: [PostRule] { store.activeProfile.postRules ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Toggle(isOn: Binding(get: { store.activeProfile.postRulesOff != true }, set: {
                store.activeProfile.postRulesOff = $0 ? nil : true
                store.saveActiveProfile()
            })) { Text("Use these in suggestions and titles").font(.headline) }
                .toggleStyle(.switch)
            Text("Read from your own Instagram reels, each compared with its account's usual views.")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if rules.isEmpty, !store.isFindingPostRules {
                Text("Nothing learned yet.").foregroundStyle(.secondary)
            }
            ForEach(rules) { rule in row(rule) }
            if let problem = store.postRulesProblem { FormCaption(problem, tone: .warning) }
            HStack {
                Button("Add Rule", systemImage: "plus") {
                    change { $0.append(PostRule(text: "", isOwn: true)) }
                }
                Spacer()
                if store.isFindingPostRules {
                    ProgressView().controlSize(.small)
                    Text("Reading your posts…").foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Button(rules.isEmpty ? "Learn From My Posts" : "Learn Again", systemImage: "sparkles") { store.findPostRules() }
                        .help("The AI compares your best and weakest posts. Rules you wrote or changed stay.")
                }
            }
            .lineLimit(1)
        }
        .padding(Theme.spaceL)
        .frame(width: 440)
        .onDisappear {
            if rules.contains(where: { $0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
                change { $0.removeAll { $0.text.trimmingCharacters(in: .whitespaces).isEmpty } }
            }
        }
    }

    private func row(_ rule: PostRule) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
            Toggle(rule.text, isOn: Binding(get: { rule.isOn }, set: { on in change(rule) { $0.isOn = on } }))
                .toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                TextField("Write a rule", text: Binding(get: { rule.text }, set: { text in
                    change(rule) {
                        guard $0.text != text else { return }
                        $0.text = text
                        $0.isOwn = true
                        // The numbers were about the AI's words.
                        $0.evidence = ""
                    }
                }), axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...3)
                // A popover would give a long rule one line.
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(rule.isOn ? .primary : .secondary)
                Text(rule.evidence.isEmpty ? "Yours" : rule.evidence).font(.caption)
                    .foregroundStyle(rule.evidence.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green)).lineLimit(1)
            }
            Button("Delete", systemImage: "xmark") { change { $0.removeAll { $0.id == rule.id } } }
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
                .help("Delete this rule")
        }
    }

    private func change(_ rule: PostRule, _ edit: (inout PostRule) -> Void) {
        change { rules in
            if let index = rules.firstIndex(where: { $0.id == rule.id }) { edit(&rules[index]) }
        }
    }

    private func change(_ edit: (inout [PostRule]) -> Void) {
        var rules = rules
        edit(&rules)
        store.activeProfile.postRules = rules.isEmpty ? nil : rules
        store.scheduleActiveProfileSave()
    }
}
