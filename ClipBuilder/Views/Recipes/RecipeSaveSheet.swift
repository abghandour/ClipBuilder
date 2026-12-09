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
    var onSaved: (VideoRecipe) -> Void = { _ in }

    @State private var name = ""
    @State private var kind = ""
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
    /// The new-recipe draft while "Replace" is chosen, to go back to.
    @State private var newDraft: (name: String, kind: String, description: String, edited: Bool,
                                  choices: [String: Choice], fields: [String: JSONSetting])?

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
        return target.settings != recipe.settings || target.asks != recipe.asks
    }

    private var nextVersion: Int { (replacing?.version ?? 0) + (bumpsVersion ? 1 : 0) }

    private var draft: VideoRecipe {
        var recipe = existing ?? replacing ?? VideoRecipe(id: draftID, name: name, settings: [:])
        recipe.name = VideoRecipes.cleaned(name)
        recipe.kind = kind.isEmpty ? nil : kind
        recipe.settings = fields.filter { (choices[$0.key] ?? .set) != .omit }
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
            newDraft = (name, kind, description, descriptionEdited, choices, fields)
        }
        if let id, let recipe = store.videoRecipe(id: id) ?? (id == replaceOriginal?.id ? replaceOriginal : nil) {
            replaceID = id
            replaceOriginal = recipe
            var next = newDraft?.fields ?? fields
            // What this wizard cannot show (Full-only settings from Express,
            // an empty brief) stays as the recipe has it.
            for (key, value) in recipe.settings where next[key] == nil { next[key] = value }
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
            kind = recipe.kind ?? ""
            choices = picked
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
                (name, kind, description, descriptionEdited, choices, fields) = saved
                newDraft = nil
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            TextField("Name", text: $name, prompt: Text("Fight Impact"))
            HStack(spacing: Theme.spaceS) {
                TextField("Kind", text: $kind, prompt: Text("Fight, Interview, Training…"))
                Menu("Kinds") {
                    ForEach(["Fight", "Interview", "Training", "Talking head"], id: \.self) { value in
                        Button(value) { kind = value }
                    }
                }
                .fixedSize()
            }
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

    private var snapshots: some View {
        let recipe = draft
        // Three in a row beside the form, each in the recipe's own shape.
        let size = RecipePoster.size(aspect: recipe.aspect, fitting: CGSize(width: 110, height: 170))
        return VStack(alignment: .leading, spacing: Theme.spaceXS) {
            Text("Snapshots").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: Theme.spaceS) {
                ForEach(RecipeMoments.roles, id: \.self) { role in
                    RecipePoster(recipe: recipe, role: role, source: .run, runVideoIDs: runVideoIDs, showsTime: true)
                        .frame(width: size.width, height: size.height)
                }
            }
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
                    let keys = RecipeFields.shownKeys(fields.keys.filter { RecipeFields.field($0).tab == tab })
                        .sorted { RecipeFields.field($0).label.localizedCaseInsensitiveCompare(RecipeFields.field($1).label) == .orderedAscending }
                    if !keys.isEmpty {
                        Section(tab.label) {
                            ForEach(keys, id: \.self) { key in
                                HStack(spacing: Theme.spaceS) {
                                    Text(RecipeFields.field(key).label).lineLimit(1)
                                    Text(RecipeFields.display(fields[key], key: key, names: RecipeFields.names(profile: store.activeProfile))).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.tail)
                                    Spacer(minLength: Theme.spaceS)
                                    Picker("", selection: Binding(get: { choices[key] ?? .set }, set: { choice in
                                        // One control's keys are set or left out together.
                                        for linked in RecipeDiff.choiceGroup(key) where linked == key || fields[linked] != nil {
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
            kind = existing.kind ?? ""
            fields = existing.settings
            for key in fields.keys { choices[key] = existing.askedKeys.contains(key) ? .ask : .set }
            description = existing.shownDescription
            descriptionEdited = existing.description != nil
        } else {
            fields = VideoRecipes.recipeFields(current)
            if fields["targetDurationSeconds"] != nil { choices["targetDurationSeconds"] = .ask }
            name = VideoRecipes.uniqueName(store.activeRecipe(express: express).map { $0.name + " 2" } ?? "My Recipe",
                                           in: store.videoRecipes)
            kind = RecipeMigration.kind(fields) ?? ""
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
            // Keep the moments the snapshots were rendered on, so teammates see the same stills.
            let scenes = RecipeSnapshotPlanner.scenes(source: .run, runVideoIDs: runVideoIDs, store: store)
            let moments = RecipeSnapshotPlanner.moments(for: recipe, scenes: scenes, store: store, preferSaved: false)
            recipe.moments = moments.isEmpty ? nil : moments.map(\.0)
        }
        guard store.saveVideoRecipe(recipe) else { return }
        saved = true
        if recipe.id != draftID { RecipeSnapshotCache.shared.forget(recipeID: draftID) }
        onSaved(recipe)
        dismiss()
    }
}
