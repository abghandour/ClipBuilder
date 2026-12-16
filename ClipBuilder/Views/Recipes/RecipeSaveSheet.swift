import SwiftUI

/// Save as Recipe (from a run: a new recipe, or these settings written into
/// an existing one as its next version) and Edit Recipe (from
/// the gallery): name, kind, a description written from the settings,
/// snapshots on the run's footage, and per setting whether the recipe sets
/// it, asks it each run, or leaves it out. Rendering is background work in
/// the snapshot cache; the sheet only shows what has landed.
struct RecipeSaveSheet: View {
    enum Mode: Identifiable, Hashable {
        case new
        case edit(String)

        var id: String {
            switch self {
            case .new: "new"
            case .edit(let id): "edit-" + id
            }
        }
    }

    enum Choice: String, CaseIterable, Identifiable {
        case set, ask, omit
        var id: String { rawValue }
        var label: String {
            switch self {
            case .set: "Set"
            case .ask: "Ask"
            case .omit: "Leave out"
            }
        }
    }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    var express = false
    /// The settings to save (new) in the Full wizard's shape; ignored when editing.
    var current: [String: JSONSetting] = [:]
    var runVideoIDs: Set<Int64> = []
    /// Save as Recipe: the recipe "Replace an existing recipe" starts on (the one in use).
    var replaceable: String? = nil
    /// A new recipe's kind to start on (New Recipe for <Type>).
    var presetKind: String? = nil
    var onSaved: (VideoRecipe) -> Void = { _ in }

    @State private var name = ""
    /// The video types the recipe is for; empty is "Not sorted by type".
    @State private var kinds: [String] = []
    @State private var otherKind = ""
    @State private var description = ""
    @State private var descriptionEdited = false
    @State private var choices: [String: Choice] = [:]
    @State private var fields: [String: JSONSetting] = [:]
    @State private var loaded = false
    /// A new recipe's id, fixed for the sheet so its snapshots keep their keys.
    @State private var draftID = UUID().uuidString.lowercased()
    /// The recipe being edited as the sheet opened: a sync deleting it
    /// meanwhile does not turn the edit into a new recipe.
    @State private var original: VideoRecipe?
    @State private var saved = false
    /// Save as Recipe into this existing recipe instead of a new one.
    @State private var replaceID: String?
    /// The replaced recipe as chosen: a sync deleting it meanwhile does not
    /// turn the replace into a new recipe.
    @State private var replaceOriginal: VideoRecipe?
    @State private var confirmReplace = false
    /// The Snapshots' Another Moment: a new recipe saves the moment shown.
    @State private var seed = 0
    /// The new-recipe draft while "Replace" is chosen, to go back to.
    @State private var newDraft: (name: String, kinds: [String], description: String, edited: Bool,
                                  choices: [String: Choice], fields: [String: JSONSetting])?
    /// The new-recipe draft's Another Moment while "Replace" is chosen: a
    /// replaced recipe shows its own saved moment.
    @State private var newDraftSeed = 0

    private var existing: VideoRecipe? {
        guard case .edit(let id) = mode else { return nil }
        return store.videoRecipe(id: id) ?? original
    }

    /// The recipe Save as Recipe replaces, when that is chosen.
    private var replacing: VideoRecipe? {
        guard existing == nil, let replaceID else { return nil }
        return store.videoRecipe(id: replaceID) ?? replaceOriginal
    }

    /// Saving writes a new version only when what the recipe sets or asks changes.
    private var bumpsVersion: Bool {
        guard let target = existing ?? replacing else { return false }
        let recipe = draft
        // Dropping a retired key alone is not a new version.
        return target.settings.filter { !RecipeFields.retiredKeys.contains($0.key) } != recipe.settings
            || target.asks != recipe.asks
    }

    private var nextVersion: Int { (replacing?.version ?? 0) + (bumpsVersion ? 1 : 0) }

    private var draft: VideoRecipe {
        var recipe = existing ?? replacing ?? VideoRecipe(id: draftID, name: name, settings: [:])
        recipe.name = VideoRecipes.cleaned(name)
        recipe.setKinds(kinds)
        // A retired key (`RecipeFields.retiredKeys`) is not listed, so it is
        // never saved: editing an older recipe drops it.
        recipe.settings = fields.filter { (choices[$0.key] ?? .set) != .omit && !RecipeFields.retiredKeys.contains($0.key) }
        let asks = fields.keys.filter { choices[$0] == .ask && RecipeFields.askable($0, fields[$0]) }.sorted()
        recipe.asks = asks.isEmpty ? nil : asks
        let written = RecipeDescription.sentence(recipe.settings)
        recipe.description = description.trimmingCharacters(in: .whitespacesAndNewlines) == written ? nil : description
        return recipe
    }

    private var nameTaken: Bool {
        let wanted = VideoRecipes.cleaned(name).lowercased()
        return store.videoRecipes.contains { $0.name.lowercased() == wanted && $0.id != (existing ?? replacing)?.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text(existing == nil ? "Save as Recipe" : "Edit Recipe").font(.title3.weight(.semibold))
            if existing == nil { target }
            HStack(alignment: .top, spacing: Theme.spaceL) {
                form.frame(minWidth: 320)
                snapshots
            }
            ingredients
            HStack {
                if nameTaken { FormCaption("Another recipe has this name.", tone: .warning) }
                if !store.videoRecipesReady { FormCaption("The team's recipes have not arrived yet; sync first.", tone: .warning) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(existing != nil ? "Save Changes" : replacing != nil ? "Replace Recipe…" : "Save Recipe") {
                    if replacing != nil { confirmReplace = true } else { save() }
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(VideoRecipes.cleaned(name).isEmpty || nameTaken || draft.settings.isEmpty || !store.videoRecipesReady)
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 720, height: 640)
        .onAppear(perform: load)
        // A new recipe's draft posters are not kept once the sheet closes unsaved.
        .onDisappear { if !saved { RecipeSnapshotCache.shared.forget(recipeID: draftID) } }
        .onChange(of: choices) { _, _ in refreshDescription() }
        .confirmationDialog(store.activeProfile.teamID == nil ? "Replace “\(replacing?.name ?? "")”?"
                            : "Replace “\(replacing?.name ?? "")” for everyone?", isPresented: $confirmReplace) {
            Button(bumpsVersion ? "Replace with v\(nextVersion)" : "Replace") { save() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(store.activeProfile.teamID == nil ? "The recipe takes these settings."
                 : "The recipe takes these settings, and the team gets them through sync.")
        }
    }

    /// New recipe, or these settings written into an existing one.
    private var target: some View {
        let others = store.videoRecipes
        return HStack(spacing: Theme.spaceS) {
            Picker("Save as", selection: Binding(get: { replaceID != nil }, set: { replace in
                choose(replace ? (replaceable.flatMap { id in others.first { $0.id == id } } ?? others.first)?.id : nil)
            })) {
                Text("New recipe").tag(false)
                Text("Replace an existing recipe").tag(true)
            }
            .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden().fixedSize()
            .disabled(others.isEmpty && replaceID == nil)
            if replaceID != nil {
                // The chosen recipe stays listed if a sync deletes it meanwhile.
                let options = replacing.map { chosen in others.contains { $0.id == chosen.id } ? others : [chosen] + others } ?? others
                Picker("Recipe", selection: Binding(get: { replaceID ?? "" }, set: { choose($0) })) {
                    ForEach(options) { recipe in
                        Text(recipe.id == replaceable ? "\(recipe.name) (in use)" : recipe.name).tag(recipe.id)
                    }
                }
                .labelsHidden().frame(maxWidth: 260)
                if let replacing {
                    Text(bumpsVersion ? "becomes v\(nextVersion)" : "stays v\(replacing.version)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
        }
    }

    /// Switch between a new recipe and replacing `id`. Replacing starts from
    /// that recipe's name, kind, description and asks, and leaves out what it leaves out.
    private func choose(_ id: String?) {
        if replaceID == nil, id != nil {
            newDraft = (name, kinds, description, descriptionEdited, choices, fields)
            newDraftSeed = seed
        }
        // Another recipe: its own moment, not the last one's re-roll.
        if id != replaceID { seed = 0 }
        if let id, let recipe = store.videoRecipe(id: id) ?? (id == replaceOriginal?.id ? replaceOriginal : nil) {
            replaceID = id
            replaceOriginal = recipe
            // What this wizard cannot show (Full-only settings from Express,
            // an empty brief) stays as the recipe has it; the run's dub is never
            // mixed with the recipe's source or list.
            let next = RecipeSaveRules.replacingFields(run: newDraft?.fields ?? fields, recipe: recipe.settings)
            fields = next
            var picked: [String: Choice] = [:]
            for key in RecipeFields.shownKeys(next.keys) {
                let choice: Choice = recipe.settings[key] == nil ? .omit
                    : recipe.askedKeys.contains(key) && RecipeFields.askable(key, next[key] ?? recipe.settings[key]) ? .ask : .set
                for linked in RecipeDiff.choiceGroup(key) where linked == key || next[linked] != nil {
                    picked[linked] = choice
                }
            }
            for key in next.keys where picked[key] == nil {
                picked[key] = recipe.settings[key] == nil ? .omit : recipe.askedKeys.contains(key) ? .ask : .set
            }
            name = recipe.name
            kinds = recipe.kindList
            // The dub row is one choice: the source goes with the languages shown.
            choices = RecipeSaveRules.syncingDubChoices(picked, fields: next, recipe: recipe.settings)
            if let custom = recipe.description {
                description = custom
                descriptionEdited = true
            } else {
                descriptionEdited = false
                refreshDescription()
            }
        } else {
            replaceID = nil
            replaceOriginal = nil
            if let saved = newDraft {
                (name, kinds, description, descriptionEdited, choices, fields) = saved
                newDraft = nil
                seed = newDraftSeed
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            TextField("Name", text: $name, prompt: Text("Fight Impact"))
            kindsRow
            HStack {
                Text("Description").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("Write from Settings") {
                    descriptionEdited = false
                    refreshDescription()
                }
                .controlSize(.small).lineLimit(1).fixedSize()
                .help("Replace the description with a sentence written from what the recipe sets")
            }
            TextEditor(text: Binding(get: { description }, set: { description = $0; descriptionEdited = true }))
                .font(.callout).frame(height: 84)
                .scrollContentBackground(.hidden)
                .padding(4).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            RecipeChipsRow(chips: RecipeDescription.chips(draft.settings))
        }
    }

    // MARK: - Kinds (docs/Recipe-Kinds-Plan.md)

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

    /// The chosen kinds as removable tokens, a Kinds menu with a checkmark
    /// per known kind, and a field for another.
    private var kindsRow: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            // The tokens wrap onto more lines; the Kinds menu stays at the end of the first.
            HStack(alignment: .top, spacing: Theme.spaceS) {
                Text("For").foregroundStyle(.secondary).lineLimit(1).fixedSize()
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

    // MARK: - Dub languages (docs/Dub-Project-Languages-Plan.md)

    private static let fromKey = WizardPresetBridge.dubLanguagesFromKey

    /// The row that carries the dub languages editor: the list, else the
    /// one language; nil when the recipe does not dub.
    private var dubRowKey: String? { RecipeSaveRules.dubRowKey(fields) }

    /// The source the dub row holds. Leave out on the row leaves the whole
    /// row out (`draft` drops it) but keeps the source for Set to bring back.
    private var dubsFollowProject: Bool {
        LanguageTarget.followsProject(fields[Self.fromKey]?.string)
    }

    private var dubRowOmitted: Bool { choices[dubRowKey ?? "dubLanguage"] == .omit }

    private var projectDubNames: [String] {
        LanguageTarget.runDubLanguages(from: LanguageTarget.fromProject, fixed: [], project: store.projectLanguages)
            .map(DubLanguageChoices.languageName)
    }

    private var fixedDubNames: [String] {
        RecipeDescription.dubLanguages(fields).map(DubLanguageChoices.languageName)
    }

    /// "Project's languages (Spanish, Portuguese)" or the fixed list.
    private func dubDisplay() -> String {
        if dubsFollowProject {
            let names = projectDubNames
            return names.isEmpty ? "Project's languages (none set)" : "Project's languages (\(names.joined(separator: ", ")))"
        }
        return fixedDubNames.joined(separator: ", ")
    }

    /// Project's languages, or the fixed list the recipe stores.
    private var dubSourcePicker: some View {
        Picker("Dub languages", selection: Binding(get: { dubsFollowProject }, set: { useProject in
            if useProject {
                fields[Self.fromKey] = .string(LanguageTarget.fromProject)
                choices[Self.fromKey] = choices[dubRowKey ?? "dubLanguage"] ?? .set
            } else {
                fields[Self.fromKey] = nil
                choices[Self.fromKey] = nil
            }
            // `choices` may not change (the source was already set): the
            // written description follows the switch here.
            refreshDescription()
        })) {
            Text("Project's languages").tag(true)
            Text("Fixed: " + (fixedDubNames.isEmpty ? "none" : fixedDubNames.joined(separator: ", "))).tag(false)
        }
        .pickerStyle(.menu).labelsHidden().fixedSize()
        .disabled(dubRowOmitted)
        .help(dubRowOmitted ? "The recipe leaves dubbing out; choose Set to pick where its languages come from"
              : "Project's languages: each Generate dubs into the languages of the project it runs in")
    }

    private var snapshots: some View {
        // `draft` follows the Set / Leave out choices, so the steps do too.
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            Text("Snapshots").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            RecipeStepPreview(recipe: draft, source: .run, runVideoIDs: runVideoIDs,
                              fitting: CGSize(width: 200, height: 200), seed: $seed)
        }
    }

    private var ingredients: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack {
                Text("What the recipe sets").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(draft.settings.count) set · \(draft.asks?.count ?? 0) asked").font(.caption).foregroundStyle(.secondary)
            }
            List {
                ForEach(WizardSettingsTab.allCases, id: \.self) { tab in
                    let keys = RecipeSaveRules.listedKeys(fields.keys.filter { RecipeFields.field($0).tab == tab }, fields: fields)
                        .sorted { RecipeFields.field($0).label.localizedCaseInsensitiveCompare(RecipeFields.field($1).label) == .orderedAscending }
                    if !keys.isEmpty {
                        Section(tab.label) {
                            ForEach(keys, id: \.self) { key in
                                HStack(spacing: Theme.spaceS) {
                                    Text(RecipeFields.field(key).label).lineLimit(1)
                                    Text(key == dubRowKey ? dubDisplay() : RecipeFields.display(fields[key], key: key, names: RecipeFields.names(profile: store.activeProfile))).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.tail)
                                    Spacer(minLength: Theme.spaceS)
                                    if key == dubRowKey { dubSourcePicker }
                                    Picker("", selection: Binding(get: { choices[key] ?? .set }, set: { choice in
                                        // One control's keys are set or left out together;
                                        // the dub row takes the language, list and source.
                                        for linked in RecipeSaveRules.linkedChoiceKeys(key, fields: fields) {
                                            choices[linked] = choice
                                        }
                                    })) {
                                        ForEach(Choice.allCases.filter { $0 != .ask || RecipeFields.askable(key, fields[key]) }) {
                                            Text($0.label).tag($0)
                                        }
                                    }
                                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    // MARK: - Actions

    private func load() {
        guard !loaded else { return }
        loaded = true
        original = existing
        if let existing {
            name = existing.name
            kinds = existing.kindList
            fields = existing.settings
            for key in fields.keys { choices[key] = existing.askedKeys.contains(key) ? .ask : .set }
            description = existing.shownDescription
            descriptionEdited = existing.description != nil
        } else {
            fields = VideoRecipes.recipeFields(current)
            if fields["targetDurationSeconds"] != nil { choices["targetDurationSeconds"] = .ask }
            name = VideoRecipes.uniqueName(store.activeRecipe(express: express).map { $0.name + " 2" } ?? "My Recipe",
                                           in: store.videoRecipes)
            kinds = VideoRecipes.cleanedKinds([presetKind ?? RecipeMigration.kind(fields) ?? ""])
            refreshDescription()
        }
    }

    private func refreshDescription() {
        guard !descriptionEdited else { return }
        description = RecipeDescription.sentence(draft.settings)
    }

    private func save() {
        var recipe = draft
        let now = Date()
        if let existing = existing ?? replacing {
            if existing.settings != recipe.settings || existing.asks != recipe.asks {
                recipe.version = existing.version + 1
            }
            recipe.updatedAt = now
        } else {
            recipe.createdAt = now
            // Keep the moment the preview was drawn on, so teammates see the same stills.
            let scenes = RecipeSnapshotPlanner.scenes(source: .run, runVideoIDs: runVideoIDs, store: store)
            // The moment the Snapshots show, Another Moment included.
            let moments = RecipeSnapshotPlanner.moments(for: recipe, scenes: scenes, store: store, seed: seed, preferSaved: false)
            // One anchor moment: the step preview walks the reel from it.
            recipe.moments = moments.first.map { [$0.0] }
        }
        guard store.saveVideoRecipe(recipe) else { return }
        saved = true
        if recipe.id != draftID { RecipeSnapshotCache.shared.forget(recipeID: draftID) }
        onSaved(recipe)
        dismiss()
    }
}
