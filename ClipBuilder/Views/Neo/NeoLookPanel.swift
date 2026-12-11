import SwiftUI

/// How the reel looks: the recipe, the settings people change most, and
/// what differs from the recipe.
struct NeoLookPanel: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    @State private var choosing = false
    @State private var saving = false
    @State private var updating = false
    @State private var tracks: [String] = []

    var body: some View {
        let neo = store.neo
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            recipe
            HStack {
                Text("Headline").lineLimit(1).fixedSize()
                TextField("None", text: Binding(get: { neo.settings.headline ?? "" }, set: { text in
                    neo.settings.headline = text.isEmpty ? nil : text
                    // A headline typed is a headline wanted.
                    if !text.isEmpty, !neo.settings.bool("fixedOverlayEnabled") { neo.settings.set("includeHeadline", .bool(true)) }
                    store.neoSettingsChanged()
                }))
                .textFieldStyle(.roundedBorder)
                .help("Shown on the reel. Leave empty for none.")
            }
            overlayWords
            row("Captions", key: "addCaptions") { captionMenu }
            row("Name tags", key: "nameTags") { EmptyView() }
            row("Music", key: "useMusic") { musicMenu }
            row("Logo", key: "includeWatermark") { EmptyView() }
            row("End card", key: "includeOutro") { EmptyView() }
            paid
            changes
        }
        .confirmationDialog(store.activeProfile.teamID == nil ? "Replace “\(store.neoRecipe?.name ?? "")”?"
                            : "Replace “\(store.neoRecipe?.name ?? "")” for everyone?", isPresented: $updating) {
            Button("Replace") { store.neoUpdateRecipe() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(store.activeProfile.teamID == nil ? "The recipe takes this look."
                 : "The recipe takes this look, and the team gets it through sync.")
        }
        .task {
            tracks = await Task.detached { await WizardEngine.availableMusic(inFolder: nil).map(\.name) }.value
        }
        .sheet(isPresented: $choosing) { NeoRecipeSheet(video: video).environment(store) }
        .sheet(isPresented: $saving) {
            RecipeSaveSheet(mode: .new, current: neo.settings.fields, runVideoIDs: [video.id],
                            replaceable: neo.settings.recipeID) { saved in
                neo.settings.recipeID = saved.id
                neo.settings.recipeVersion = saved.version
                store.neoSettingsChanged()
            }
        }
    }

    // MARK: Recipe

    private var recipe: some View {
        let neo = store.neo
        return HStack(spacing: Theme.spaceM) {
            if let recipe = store.neoRecipe {
                let size = RecipePoster.size(aspect: recipe.aspect, fitting: CGSize(width: 64, height: 80))
                RecipePoster(recipe: recipe, role: "hook", source: .run, runVideoIDs: [video.id])
                    .frame(width: size.width, height: size.height)
            }
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text(store.neoRecipe?.name ?? "No recipe").font(.headline).lineLimit(1).truncationMode(.tail)
                Text(store.neoRecipe == nil ? "A recipe sets the whole look at once." : "Recipe")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: Theme.spaceS) {
                    Button(store.neoRecipe == nil ? "Choose…" : "Change…") { choosing = true }
                    if neo.settingsBefore != nil {
                        Button("Undo") { store.neoUndoRecipe() }.help("Go back to the look before this recipe")
                    }
                }
                .controlSize(.small).lineLimit(1).fixedSize()
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: The overlay's words

    private var wordsKey: OverlayWords.Key? {
        let settings = store.neo.settings
        guard settings.bool("fixedOverlayEnabled"),
              let template = OverlayTextFill.template(named: settings.string("fixedOverlayTemplate"), in: OverlayTemplateStore.list()) else { return nil }
        let design = WizardFixedOverlay.dynamicTexts(in: template.composition)
        return design.isEmpty ? nil : .init(profile: store.activeProfile.profileName, template: template.name, design: design, videoIDs: [video.id])
    }

    private var words: [String] { WizardExpressExtras.splitTexts(store.neo.settings.string(OverlayTextFill.textsKey)) }

    private func setWords(_ words: [String]) {
        store.neoSet(OverlayTextFill.textsKey, .string(WizardExpressExtras.joinedTexts(words)))
    }

    /// The design's replaceable words, filled in from the video.
    @ViewBuilder
    private var overlayWords: some View {
        if let key = wordsKey {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text(key.template).lineLimit(1).truncationMode(.tail)
                ForEach(Array(key.design.enumerated()), id: \.offset) { index, example in
                    NewlineTextField(prompt: example, text: Binding(get: { words[safe: index] ?? example }, set: { value in
                        var updated = words
                        while updated.count < key.design.count { updated.append(key.design[updated.count]) }
                        updated[index] = value
                        setWords(updated)
                    }))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Overlay text \(index + 1)")
                }
                OverlayWordsButton(key: key, apply: setWords)
            }
            .fillsOverlayWords(key, texts: words, apply: setWords)
        }
    }

    // MARK: Rows

    private func row<Detail: View>(_ title: String, key: String, @ViewBuilder detail: () -> Detail) -> some View {
        HStack(spacing: Theme.spaceS) {
            Text(title).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            if store.neo.settings.bool(key) { detail() }
            Toggle(title, isOn: Binding(get: { store.neo.settings.bool(key) }, set: { store.neoSet(key, .bool($0)) }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
    }

    /// Parts of a recipe that take long or spend credits; shown only when on.
    @ViewBuilder
    private var paid: some View {
        let options = store.neoOptions(store.neo.settings, video: video)
        if let language = options.dubLanguage, !language.isEmpty {
            paidRow("Dub: \(DubLanguageChoices.name(language))", help: "Generate dubs the reel. ElevenLabs voices use credits.") {
                // Lip sync is only for a dub; left on, it would come back
                // with the next one.
                if options.lipSync == true { store.neoSet("lipSync", .bool(false)) }
                store.neoSet("dubLanguage", .null)
            }
            if options.lipSync == true {
                paidRow("Lip sync", help: "Generate re-draws the speaker's mouth to fit the dub. This can use credits.") {
                    store.neoSet("lipSync", .bool(false))
                }
            }
        }
    }

    private func paidRow(_ title: String, help: String, off: @escaping () -> Void) -> some View {
        HStack(spacing: Theme.spaceS) {
            Text(title).lineLimit(1).truncationMode(.tail)
            Image(systemName: "creditcard").font(.caption).foregroundStyle(.secondary).help(help).accessibilityLabel(help)
            Spacer(minLength: 0)
            Toggle(title, isOn: Binding(get: { true }, set: { if !$0 { off() } }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
        .help(help)
    }

    private var captionMenu: some View {
        let styles = store.activeProfile.captionStyles ?? []
        let current = store.neo.settings.string("captionStyleID")
        return Picker("Caption style", selection: Binding(get: { current ?? "" }, set: {
            store.neoSet("captionStyleID", $0.isEmpty ? .null : .string($0))
        })) {
            Text("Default").tag("")
            ForEach(styles) { Text($0.name).tag($0.id.uuidString) }
            if let current, !styles.contains(where: { $0.id.uuidString == current }) { Text("From the recipe").tag(current) }
        }
        .labelsHidden().controlSize(.small).frame(maxWidth: 140)
    }

    private var musicMenu: some View {
        let current = store.neo.settings.string("musicTrack")
        return Picker("Music track", selection: Binding(get: { current ?? "" }, set: {
            store.neoSet("musicTrack", $0.isEmpty ? .null : .string($0))
        })) {
            Text("Any track").tag("")
            ForEach(tracks, id: \.self) { Text($0).tag($0) }
            if let current, !tracks.contains(current) { Text("\(current) (missing)").tag(current) }
        }
        .labelsHidden().controlSize(.small).frame(maxWidth: 140)
    }

    // MARK: Changes

    @ViewBuilder
    private var changes: some View {
        let neo = store.neo
        let rows = store.neoRecipe.map { neo.settings.changes(from: $0) } ?? []
        if let recipe = store.neoRecipe, !rows.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                SectionLabel("Changed from the recipe (\(rows.count))")
                ForEach(rows) { row in
                    HStack(spacing: Theme.spaceS) {
                        Text(row.label).font(.callout).lineLimit(1)
                        Spacer(minLength: 0)
                        Button("Revert") { revert(row, recipe: recipe) }
                            .buttonStyle(.borderlessHover).controlSize(.small)
                            .help("Put back what the recipe says")
                    }
                }
                HStack(spacing: Theme.spaceS) {
                    Button("Update Recipe…") { updating = true }
                        .disabled(!store.videoRecipesReady)
                        .help("Save these changes into \(recipe.name)")
                    Button("Save as New…") { saving = true }
                }
                .controlSize(.small).lineLimit(1).fixedSize()
            }
        } else if store.neoRecipe == nil {
            Button("Save Look as Recipe…") { saving = true }
                .controlSize(.small).lineLimit(1).fixedSize()
        }
    }

    private func revert(_ row: RecipeDiff.Row, recipe: VideoRecipe) {
        if RecipeDiff.linkedKeys[row.key] != nil {
            // One menu in the Full wizard, separate switches here.
            store.neoSet(row.key, recipe.settings[row.key] ?? .null)
            return
        }
        store.neo.settings.fields = RecipeDiff.reverting(row, in: store.neo.settings.fields, recipe: recipe)
        store.neoSettingsChanged()
    }
}
