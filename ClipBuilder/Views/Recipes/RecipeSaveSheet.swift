import SwiftUI

/// Save as Recipe: a run's settings as a new recipe, or written into an
/// existing one as its next version. Name, kinds, a description written from
/// the settings, snapshots on the run's footage, and per setting whether the
/// recipe sets it, asks it each run, or leaves it out. Changing a recipe
/// that exists is the recipe editor's (`RecipeEditorSheet`). Rendering is
/// background work in the snapshot cache; the sheet only shows what has landed.
struct RecipeSaveSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var express = false
    /// The settings to save, in the Full wizard's shape.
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
    @State private var description = ""
    @State private var descriptionEdited = false
    @State private var choices: [String: RecipeChoice] = [:]
    @State private var fields: [String: JSONSetting] = [:]
    @State private var loaded = false
    /// A new recipe's id, fixed for the sheet so its snapshots keep their keys.
    @State private var draftID = UUID().uuidString.lowercased()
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
                                  choices: [String: RecipeChoice], fields: [String: JSONSetting])?
    /// The new-recipe draft's Another Moment while "Replace" is chosen: a
    /// replaced recipe shows its own saved moment.
    @State private var newDraftSeed = 0

    /// The recipe Save as Recipe replaces, when that is chosen.
    private var replacing: VideoRecipe? {
        guard let replaceID else { return nil }
        return store.videoRecipe(id: replaceID) ?? replaceOriginal
    }

    /// Saving writes a new version only when what the recipe sets or asks changes.
    private var bumpsVersion: Bool {
        guard let target = replacing else { return false }
        // Dropping a retired key alone is not a new version.
        return VideoRecipes.bumpsVersion(from: target, to: draft)
    }

    private var nextVersion: Int { (replacing?.version ?? 0) + (bumpsVersion ? 1 : 0) }

    private var draft: VideoRecipe {
        var recipe = replacing ?? VideoRecipe(id: draftID, name: name, settings: [:])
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
        return store.videoRecipes.contains { $0.name.lowercased() == wanted && $0.id != replacing?.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text("Save as Recipe").font(.title3.weight(.semibold))
            target
            HStack(alignment: .top, spacing: Theme.spaceL) {
                form.frame(minWidth: 320)
                snapshots
            }
            RecipeChoiceList(fields: fields, choice: { choices[$0] ?? .set }, choose: { choice, key in
                // One control's keys are set or left out together;
                // the dub row takes the language, list and source.
                for linked in RecipeSaveRules.linkedChoiceKeys(key, fields: fields) { choices[linked] = choice }
            }, followProjectDubs: { useProject in
                let from = WizardPresetBridge.dubLanguagesFromKey
                fields[from] = useProject ? .string(LanguageTarget.fromProject) : nil
                choices[from] = useProject ? choices[RecipeSaveRules.dubRowKey(fields) ?? "dubLanguage"] ?? .set : nil
                // `choices` may not change (the source was already set): the
                // written description follows the switch here.
                refreshDescription()
            }, summary: "\(draft.settings.count) set · \(draft.asks?.count ?? 0) asked")
            HStack {
                if nameTaken { FormCaption("Another recipe has this name.", tone: .warning) }
                if !store.videoRecipesReady { FormCaption("The team's recipes have not arrived yet; sync first.", tone: .warning) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(replacing != nil ? "Replace Recipe…" : "Save Recipe") {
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
            var picked: [String: RecipeChoice] = [:]
            for key in RecipeFields.shownKeys(next.keys) {
                let choice: RecipeChoice = recipe.settings[key] == nil ? .omit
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
            RecipeKindsField(kinds: $kinds)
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
        // `draft` follows the Set / Leave out choices, so the steps do too.
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            Text("Snapshots").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            RecipeStepPreview(recipe: draft, source: .run, runVideoIDs: runVideoIDs,
                              fitting: CGSize(width: 200, height: 200), seed: $seed)
        }
    }

    // MARK: - Actions

    private func load() {
        guard !loaded else { return }
        loaded = true
        fields = VideoRecipes.recipeFields(current)
        if fields["targetDurationSeconds"] != nil { choices["targetDurationSeconds"] = .ask }
        name = VideoRecipes.uniqueName(store.activeRecipe(express: express).map { $0.name + " 2" } ?? "My Recipe",
                                       in: store.videoRecipes)
        kinds = VideoRecipes.cleanedKinds([presetKind ?? RecipeMigration.kind(fields) ?? ""])
        refreshDescription()
    }

    private func refreshDescription() {
        guard !descriptionEdited else { return }
        description = RecipeDescription.sentence(draft.settings)
    }

    private func save() {
        var recipe = draft
        let now = Date()
        if let existing = replacing {
            // The same rule the confirmation shows (`bumpsVersion`).
            if VideoRecipes.bumpsVersion(from: existing, to: recipe) {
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
