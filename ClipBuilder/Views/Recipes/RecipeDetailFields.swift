import SwiftUI

/// The kinds a recipe is for (docs/Recipe-Kinds-Plan.md): the chosen ones as
/// removable tokens, a Kinds menu with a checkmark per known kind, and a
/// field for another. Shared by Save as Recipe and the recipe editor.
struct RecipeKindsField: View {
    @Environment(AppStore.self) private var store
    @Binding var kinds: [String]
    var showsLabel = true
    @State private var otherKind = ""

    /// Every kind the menu offers: the video types' kinds, then every kind
    /// already used in the profile.
    private var knownKinds: [String] {
        VideoRecipes.cleanedKinds(VideoType.allCases.map(VideoRecipes.kind(for:))
            + store.videoRecipes.flatMap(\.kindList) + kinds)
    }

    private func hasKind(_ value: String) -> Bool {
        kinds.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
    }

    private func toggleKind(_ value: String) {
        if hasKind(value) { kinds.removeAll { $0.caseInsensitiveCompare(value) == .orderedSame } }
        else { kinds = VideoRecipes.cleanedKinds(kinds + [value]) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            // The tokens wrap onto more lines; the Kinds menu stays at the end of the first.
            HStack(alignment: .top, spacing: Theme.spaceS) {
                if showsLabel { Text("For").foregroundStyle(.secondary).lineLimit(1).fixedSize() }
                FlowLayout(spacing: Theme.spaceS, rowSpacing: Theme.spaceXS) {
                    if kinds.isEmpty {
                        Text("Not sorted by type").foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                    ForEach(kinds, id: \.self) { value in
                        HStack(spacing: 2) {
                            Text(value).lineLimit(1).fixedSize()
                            Button { toggleKind(value) } label: {
                                Image(systemName: "xmark").font(.caption2)
                            }
                            .buttonStyle(.borderlessHover)
                            .help("Remove \(value)")
                            .accessibilityLabel("Remove \(value)")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Menu("Kinds") {
                    ForEach(knownKinds, id: \.self) { value in
                        Toggle(value, isOn: Binding(get: { hasKind(value) }, set: { _ in toggleKind(value) }))
                    }
                }
                .fixedSize()
                .help("The video types this recipe is for; it is offered for each of them")
            }
            TextField("Other kind", text: $otherKind, prompt: Text("Other… (press Return to add)"))
                .onSubmit {
                    let value = otherKind.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else { return }
                    if !hasKind(value) { kinds = VideoRecipes.cleanedKinds(kinds + [value]) }
                    otherKind = ""
                }
        }
    }
}

/// "What the recipe sets": every setting by tab, each Set, Ask or Leave out.
/// Shared by Save as Recipe and the recipe editor, which adds Edit links to
/// the tab that changes a setting.
struct RecipeChoiceList: View {
    @Environment(AppStore.self) private var store
    /// Every setting listed, left-out ones included.
    let fields: [String: JSONSetting]
    let choice: (String) -> RecipeChoice
    let choose: (RecipeChoice, String) -> Void
    /// Dub into the project's languages (docs/Dub-Project-Languages-Plan.md), or the recipe's own list.
    let followProjectDubs: (Bool) -> Void
    let summary: String
    /// The heading a setting is listed under.
    var group: (String) -> WizardSettingsTab = { RecipeFields.field($0).tab }
    /// The tab that changes a setting; nil shows no link.
    var editTab: (String) -> WizardSettingsTab? = { _ in nil }
    var onEdit: (WizardSettingsTab) -> Void = { _ in }

    var body: some View {
        let names = RecipeFields.names(profile: store.activeProfile)
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack {
                Text("What the recipe sets").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            List {
                ForEach(WizardSettingsTab.allCases, id: \.self) { tab in
                    let keys = RecipeSaveRules.listedKeys(fields.keys.filter { group($0) == tab }, fields: fields)
                        .sorted { RecipeFields.field($0).label.localizedCaseInsensitiveCompare(RecipeFields.field($1).label) == .orderedAscending }
                    if !keys.isEmpty {
                        Section(tab.label) {
                            ForEach(keys, id: \.self) { key in row(key, names: names) }
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(_ key: String, names: [String: String]) -> some View {
        let label = RecipeFields.field(key).label
        let current = choice(key)
        return HStack(spacing: Theme.spaceS) {
            Text(label).lineLimit(1)
            Text(key == dubRowKey ? dubDisplay : RecipeFields.display(fields[key], key: key, names: names))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .opacity(current == .omit ? 0.5 : 1)
            Spacer(minLength: Theme.spaceS)
            if key == dubRowKey { dubSourcePicker }
            if let tab = editTab(key) {
                Button { onEdit(tab) } label: {
                    HStack(spacing: 2) {
                        Text("Edit")
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .lineLimit(1).fixedSize()
                }
                .buttonStyle(.borderlessHover)
                .help("Change it in \(tab.label)")
                .accessibilityLabel("Edit \(label) in \(tab.label)")
            }
            Picker(label, selection: Binding(get: { choice(key) }, set: { choose($0, key) })) {
                ForEach(RecipeChoice.allCases.filter { $0 != .ask || RecipeFields.askable(key, fields[key]) }) {
                    Text($0.label).tag($0)
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            // Orange, as Ask reads on the Recipes page.
            .tint(current == .ask ? .orange : nil)
        }
    }

    // MARK: Dub languages

    /// The row that carries the dub languages editor: the list, else the
    /// one language; nil when the recipe does not dub.
    private var dubRowKey: String? { RecipeSaveRules.dubRowKey(fields) }

    /// The source the dub row holds. Leave out on the row leaves the whole
    /// row out but keeps the source for Set to bring back.
    private var dubsFollowProject: Bool {
        LanguageTarget.followsProject(fields[WizardPresetBridge.dubLanguagesFromKey]?.string)
    }

    private var fixedDubNames: [String] {
        RecipeDescription.dubLanguages(fields).map(DubLanguageChoices.languageName)
    }

    /// "Project's languages (Spanish, Portuguese)" or the fixed list.
    private var dubDisplay: String {
        guard dubsFollowProject else { return fixedDubNames.joined(separator: ", ") }
        let names = LanguageTarget.runDubLanguages(from: LanguageTarget.fromProject, fixed: [], project: store.projectLanguages)
            .map(DubLanguageChoices.languageName)
        return "Project's languages (\(names.isEmpty ? "none set" : names.joined(separator: ", ")))"
    }

    /// Project's languages, or the fixed list the recipe stores.
    private var dubSourcePicker: some View {
        let omitted = choice(dubRowKey ?? "dubLanguage") == .omit
        return Picker("Dub languages", selection: Binding(get: { dubsFollowProject }, set: followProjectDubs)) {
            Text("Project's languages").tag(true)
            Text("Fixed: " + (fixedDubNames.isEmpty ? "none" : fixedDubNames.joined(separator: ", "))).tag(false)
        }
        .pickerStyle(.menu).labelsHidden().fixedSize()
        .disabled(omitted)
        .help(omitted ? "The recipe leaves dubbing out; choose Set to pick where its languages come from"
              : "Project's languages: each Generate dubs into the languages of the project it runs in")
    }
}
