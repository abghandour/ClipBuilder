import SwiftUI

/// "Fill with AI…" in a Fixed Overlay header row (Full, Express, Nano): the
/// user ticks the fields the model fills and adds an optional prompt, then
/// reviews each proposal before Apply writes them as one undo step.
struct OverlayFillButton: View {
    @Environment(AppStore.self) private var store
    /// Which form the rows belong to, for the flash ("full", "express", "neo").
    let form: String
    /// The form's overlay now.
    let state: OverlayFormState
    /// The Full form shows its per-clip style picker.
    var showsClipStyle = true
    let videoIDs: [Int64]
    var recipeName: String?
    var recipeKind: String?
    /// Writes the whole overlay at once (template and texts together).
    let write: (OverlayFormState) -> Void
    @State private var showing = false

    var body: some View {
        Button("Fill with AI…", systemImage: "sparkles") { showing = true }
            .buttonStyle(.borderlessHover)
            .controlSize(.small)
            .lineLimit(1).fixedSize()
            .help("Let AI propose the overlay's design, words, timing and position. You review each change before it is applied.")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                OverlayFillPanel(form: form, state: state, showsClipStyle: showsClipStyle, videoIDs: videoIDs,
                                 recipeName: recipeName, recipeKind: recipeKind, write: write) { showing = false }
                    .environment(store)
            }
    }
}

/// Highlights a row of a Fixed Overlay form briefly after Fill with AI changed it.
extension View {
    func overlayFillFlash(_ form: String, _ keys: String...) -> some View {
        modifier(OverlayFillFlash(form: form, keys: keys))
    }

    func overlayFillFlash(_ form: String, keys: [String]) -> some View {
        modifier(OverlayFillFlash(form: form, keys: keys))
    }
}

private struct OverlayFillFlash: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let form: String
    let keys: [String]

    func body(content: Content) -> some View {
        let on = !reduceMotion && !(store.overlayFill.flashed[form] ?? []).isDisjoint(with: keys)
        content.background {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.accentColor.opacity(on ? 0.2 : 0))
                .padding(-3)
                .animation(.easeOut(duration: 0.45), value: on)
                .allowsHitTesting(false)
        }
    }
}

/// Registers Fill with AI's write so ⌘Z puts the overlay back, and ⇧⌘Z redoes it.
@MainActor
private final class OverlayFillUndo {
    static let target = OverlayFillUndo()

    /// `isCurrent` is false once the profile it was made in is gone: the
    /// step then does nothing, so it never writes one profile's overlay
    /// into another's settings.
    static func register(_ manager: UndoManager?, restore: OverlayFormState, redo: OverlayFormState,
                         isCurrent: @escaping () -> Bool, write: @escaping (OverlayFormState) -> Void) {
        guard let manager else { return }
        manager.registerUndo(withTarget: target) { _ in
            MainActor.assumeIsolated {
                guard isCurrent() else { return }
                write(restore)
                register(manager, restore: redo, redo: restore, isCurrent: isCurrent, write: write)
            }
        }
        manager.setActionName("Fill with AI")
    }
}

private struct OverlayFillPanel: View {
    @Environment(AppStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    let form: String
    let state: OverlayFormState
    let showsClipStyle: Bool
    let videoIDs: [Int64]
    let recipeName: String?
    let recipeKind: String?
    let write: (OverlayFormState) -> Void
    let close: () -> Void

    private struct ContextKey: Equatable {
        var profileGeneration: Int
        var videoIDs: [Int64]
    }

    private enum Step: Equatable {
        case choose
        case working
        case review
    }

    @State private var step = Step.choose
    @State private var ticked: Set<String> = []
    @State private var tickedReady = false
    @State private var prompt = ""
    @State private var context: OverlayFormFill.Context?
    @State private var asked: [OverlayFormFill.Field] = []
    @State private var proposals: [String: OverlayFormFill.Proposal] = [:]
    /// Review ticks and edited proposals, by field key.
    @State private var applying: Set<String> = []
    @State private var edited: [String: String] = [:]
    @State private var reasonShown: String?
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    private var templates: [OverlayTemplate] { OverlayTemplateStore.list().filter { !$0.composition.isEmpty } }
    private var fields: [OverlayFormFill.Field] {
        OverlayFieldCatalog.fields(state, templates: templates, showsClipStyle: showsClipStyle)
    }
    private var current: OverlayFormFill.Values { OverlayFieldCatalog.values(state, templates: templates) }
    private var modelLabel: String {
        TaskModelPickers.routingSummary(task: AITask.overlayFill.rawValue, config: store.effectiveAIConfig)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text("Fill with AI").font(.headline)
                Text(step == .review ? "Untick what you want to keep. Proposed words can be edited."
                     : "Pick what the AI should fill. Nothing changes until you apply.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch step {
            case .choose: choose
            case .working: working
            case .review: review
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 440)
        // A stray click must not close it mid-call or lose a proposal.
        .interactiveDismissDisabled(step != .choose)
        .onAppear {
            guard !tickedReady else { return }
            ticked = Set(fields.filter(\.startsTicked).map(\.key))
            tickedReady = true
        }
        .task(id: ContextKey(profileGeneration: store.profileGeneration, videoIDs: videoIDs)) {
            context = nil
            let generation = store.profileGeneration
            let loaded = await store.overlayFillContext(videoIDs: videoIDs, recipeName: recipeName, recipeKind: recipeKind,
                                                     templates: templates,
                                                     currentDesign: OverlayFieldCatalog.design(state, templates: templates)?.name)
            guard !Task.isCancelled, store.profileGeneration == generation else { return }
            context = loaded
        }
        // Another profile: its overlay is not the one this panel was opened on.
        .onChange(of: store.profileGeneration) { close() }
        .onDisappear { task?.cancel() }
    }

    // MARK: Step 1

    @ViewBuilder
    private var choose: some View {
        let fields = fields
        let current = current
        HStack(spacing: Theme.spaceS) {
            Text("Fill:").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            Button("Empty") { ticked = Set(fields.filter(\.startsTicked).map(\.key)) }
                .help("Tick the fields that are empty or at their default")
            Button("All") { ticked = Set(fields.map(\.key)) }
            Button("None") { ticked = [] }
            Spacer(minLength: 0)
        }
        .buttonStyle(.borderlessHover).controlSize(.small).lineLimit(1).fixedSize(horizontal: false, vertical: true)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                ForEach(fields) { field in
                    Toggle(isOn: Binding(get: { ticked.contains(field.key) }, set: { on in
                        if on { ticked.insert(field.key) } else { ticked.remove(field.key) }
                    })) {
                        HStack(spacing: Theme.spaceS) {
                            Text(field.label).lineLimit(1).fixedSize()
                            Spacer(minLength: Theme.spaceS)
                            Text(field.display(current[field.key]))
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 380)
        .fixedSize(horizontal: false, vertical: true)
        TextField("Prompt", text: $prompt,
                  prompt: Text("Optional: what are you after? e.g. 'punchy, name the fighter, under 5 words'"),
                  axis: .vertical)
            .lineLimit(3, reservesSpace: true)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("What the AI should aim for")
        contextLine
        if let error { errorRow(error) }
        HStack(spacing: Theme.spaceS) {
            Button("Close") { close() }
            Spacer(minLength: 0)
            Button("Propose") { propose(fields: fields.filter { ticked.contains($0.key) }) }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!canPropose)
                .help("Ask \(modelLabel) for the ticked fields (⌘↩)")
        }
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
    }

    private var canPropose: Bool {
        guard let context else { return false }
        return OverlayFormFill.canPropose(ticked: ticked, context: context, userPrompt: prompt)
    }

    @ViewBuilder
    private var contextLine: some View {
        if let context {
            let blocked = !context.hasTranscript && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            FormCaption(context.usesLine + (blocked ? " Add a prompt to propose." : ""), tone: blocked ? .warning : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: Theme.spaceS) {
                ProgressView().controlSize(.small)
                Text("Reading the transcript…").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    // MARK: Working

    private var working: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            HStack(spacing: Theme.spaceS) {
                ProgressView().controlSize(.small)
                Text("Asking \(modelLabel)…").lineLimit(1).truncationMode(.tail)
            }
            HStack {
                Spacer(minLength: 0)
                Button("Cancel") {
                    task?.cancel()
                    task = nil
                    step = .choose
                }
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func propose(fields chosen: [OverlayFormFill.Field]) {
        guard let context, !chosen.isEmpty else { return }
        let current = current
        // Try Again from the review keeps the last proposals on a failure.
        let fromReview = step == .review && asked == chosen
        error = nil
        asked = chosen
        if !fromReview { proposals = [:] }
        step = .working
        task?.cancel()
        let generation = store.profileGeneration
        let templates = templates
        let parseFields = OverlayFieldCatalog.parseFields(asked: chosen, templates: templates, state: state)
        task = Task {
            do {
                let answer = try await store.proposeOverlayFill(
                    fields: chosen, parseFields: parseFields,
                    current: current, context: context, userPrompt: prompt)
                guard !Task.isCancelled, store.profileGeneration == generation else { return }
                proposals = answer
                edited = [:]
                // Ticked from the start: every row that changes something,
                // with the proposed design taken (its row starts ticked too).
                let design = OverlayFieldCatalog.newDesign(template: answer[OverlayFieldCatalog.templateKey]?.value,
                                                           state: state, templates: templates)
                applying = Set(OverlayFieldCatalog.reviewFields(asked: chosen, newDesign: design, state: state,
                                                                templates: templates, showsClipStyle: showsClipStyle)
                    .filter { OverlayFieldCatalog.changes($0.key, proposal: answer[$0.key]?.value, current: current,
                                                          newDesign: design != nil) }
                    .map(\.key))
                step = .review
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self.error = error.localizedDescription
                step = fromReview ? .review : .choose
            }
            task = nil
        }
    }

    // MARK: Step 2

    /// The value Apply writes for a field, nil when nothing changes.
    private func proposed(_ field: OverlayFormFill.Field) -> String? {
        guard let value = proposals[field.key]?.value else { return nil }
        if let text = edited[field.key] {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : field.normalize(trimmed)
        }
        return value
    }

    /// The design Apply switches to, when the design row is ticked and
    /// proposes another one.
    private var incomingDesign: OverlayTemplate? {
        guard applying.contains(OverlayFieldCatalog.templateKey) else { return nil }
        return OverlayFieldCatalog.newDesign(template: proposals[OverlayFieldCatalog.templateKey]?.value,
                                             state: state, templates: templates)
    }

    /// The rows under review: text rows follow the incoming design's slots.
    private var reviewFields: [OverlayFormFill.Field] {
        OverlayFieldCatalog.reviewFields(asked: asked, newDesign: incomingDesign, state: state,
                                         templates: templates, showsClipStyle: showsClipStyle)
    }

    private func changes(_ field: OverlayFormFill.Field, current: OverlayFormFill.Values) -> Bool {
        OverlayFieldCatalog.changes(field.key, proposal: proposals[field.key]?.value, current: current,
                                    newDesign: incomingDesign != nil)
    }

    private var appliedValues: OverlayFormFill.Values {
        let current = current
        var values: OverlayFormFill.Values = [:]
        for field in reviewFields where applying.contains(field.key) && changes(field, current: current) {
            if let value = proposed(field) { values[field.key] = value }
        }
        return values
    }

    @ViewBuilder
    private var review: some View {
        let current = current
        let values = appliedValues
        // Shown only while Apply would turn an overlay that is off on.
        let turnsOn = !state.enabled && OverlayFieldCatalog.applying(values, to: state, templates: templates).enabled
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                if turnsOn {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Fixed overlay", isOn: .constant(true))
                            .toggleStyle(.checkbox).disabled(true)
                            .help("Follows the rows below: applying any of them turns the fixed overlay on")
                        Text("Off → On").font(.callout).foregroundStyle(.secondary).padding(.leading, 20)
                    }
                    Divider()
                }
                ForEach(reviewFields) { field in reviewRow(field, current: current) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 380)
        .fixedSize(horizontal: false, vertical: true)
        if let error { errorRow(error) }
        HStack(spacing: Theme.spaceS) {
            Button("Back") { error = nil; step = .choose }
                .help("Keep your ticks and prompt and change them")
            Button("Try Again") { propose(fields: asked) }
                .help("Ask again for the same fields")
            Spacer(minLength: 0)
            Button("Close") { close() }
            Button("Apply") { apply() }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(values.isEmpty)
        }
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func reviewRow(_ field: OverlayFormFill.Field, current: OverlayFormFill.Values) -> some View {
        let proposal = proposals[field.key]
        let changing = changes(field, current: current)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Theme.spaceS) {
                // A row with nothing to change (the design unticked) reads unticked.
                Toggle(field.label, isOn: Binding(get: { changing && applying.contains(field.key) }, set: { on in
                    if on { applying.insert(field.key) } else { applying.remove(field.key) }
                }))
                .toggleStyle(.checkbox).lineLimit(1).fixedSize()
                .disabled(!changing)
                if let reason = proposal?.reason, !reason.isEmpty {
                    Button("Why", systemImage: "info.circle") { reasonShown = reasonShown == field.key ? nil : field.key }
                        .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
                        .help(reason)
                        .popover(isPresented: Binding(get: { reasonShown == field.key }, set: { if !$0 { reasonShown = nil } })) {
                            Text(reason).padding(Theme.spaceM).frame(width: 280, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                if let value = proposal?.value, changing {
                    Text(field.display(current[field.key])).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary).accessibilityLabel("becomes")
                    if case .text = field.kind {
                        TextField(field.label, text: Binding(get: { edited[field.key] ?? value },
                                                             set: { edited[field.key] = $0 }), axis: .vertical)
                            .textFieldStyle(.roundedBorder).lineLimit(1...3)
                            .accessibilityLabel("Proposed \(field.label)")
                    } else {
                        Text(field.display(value)).lineLimit(1).truncationMode(.tail)
                    }
                } else {
                    Text("No change suggested").foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.leading, 20)
        }
    }

    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Try Again") { propose(fields: asked.isEmpty ? fields.filter { ticked.contains($0.key) } : asked) }
                .controlSize(.small).lineLimit(1).fixedSize()
                .disabled(context == nil)
        }
    }

    private func apply() {
        let values = appliedValues
        guard !values.isEmpty else { return }
        let before = state
        let after = OverlayFieldCatalog.applying(values, to: before, templates: templates)
        guard after != before else { close(); return }
        write(after)
        let generation = store.profileGeneration
        OverlayFillUndo.register(undoManager, restore: before, redo: after,
                                 isCurrent: { [weak store] in store?.profileGeneration == generation }, write: write)
        let now = OverlayFieldCatalog.values(after, templates: templates)
        var changed = Set(now.keys.filter { now[$0] != current[$0] })
        if after.enabled != before.enabled { changed.insert(OverlayFieldCatalog.enabledKey) }
        store.flashOverlayFill(form: form, keys: changed)
        close()
    }
}
