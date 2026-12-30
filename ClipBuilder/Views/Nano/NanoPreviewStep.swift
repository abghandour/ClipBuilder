import AVKit
import SwiftUI

/// Step 4 (mockups 04-preview, 05-ready): a still of the reel with the
/// recipe on, the AI's title to edit, the recipe's languages and a summary
/// of what the recipe sets, then Generate. After rendering, the same screen
/// shows the finished reels with a language switch, the Instagram caption,
/// Post, Another from This Video and New Video.
struct NanoPreviewStep: View {
    @Environment(AppStore.self) private var store
    /// Nil only while a finished reel is watched with no video picked.
    let video: VideoRecord?

    var body: some View {
        let watching = store.nanoWatchingReel
        HStack(spacing: 0) {
            Group {
                if let watching {
                    NanoFinishedPlayer(reel: watching)
                } else if let video {
                    NanoPreviewStill(video: video)
                }
            }
            .padding(Theme.spaceL)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            Group {
                if let watching {
                    NanoFinishedPanel(reel: watching)
                } else if let video {
                    NanoPreviewPanel(video: video)
                }
            }
            .frame(width: 360)
        }
    }
}

// MARK: - Before rendering

/// The reel step by step (docs/Recipe-Preview-Steps-Plan.md): one still each
/// time something the recipe adds appears or leaves, walking the passages in
/// order with the typed title. Play under it renders a rough cut and plays
/// it in the still's place.
private struct NanoPreviewStill: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    /// Built in the task below, off the main actor and a moment after the
    /// last edit (a typed title), never per redraw.
    @State private var reel: RecipeStepReel?
    /// The source `reel` was built from; nil until the first build lands.
    @State private var builtFor: ReelSource?
    @State private var roughCut = NanoRoughCutPlayback()

    /// Whose reel it is: a video id repeats across profiles, and a video
    /// sits in several projects. A reel built for another scope is never
    /// shown or handed on to be rendered under this one's keys.
    private struct Scope: Equatable {
        var videoID: Int64
        var profileName: String
        var generation: Int
        var projectID: Int64?
        /// Nano's sources and draft are this project's and video's. Until
        /// they are, `nano.video` and the passages may be the project left
        /// (a project switch) or not read yet (Open in Nano), so nothing is built.
        var ready: Bool
    }

    /// What the reel is built from; cheap to compare.
    private struct ReelSource: Equatable {
        var videoID: Int64
        var passages: [ClosedRange<Double>]
        var settings: NanoSettings
        var profileName: String
        var generation: Int
        var projectID: Int64?
        var ready: Bool
        var languages: ProjectLanguages
        var conversational: Bool
        var scenes: Int
        var videos: Int
        var bumpers: [BumperAsset]
        var templates: UInt64
        /// The profile's defaults a recipe inherits (format, pacing) and its styles.
        var styles: RecipeSnapshotPlanner.Styles
        /// The language open above the picture, and its title words.
        var language: LanguageTarget?
        var added: [String]
        var translations: [String: String]

        var scope: Scope {
            Scope(videoID: videoID, profileName: profileName, generation: generation, projectID: projectID, ready: ready)
        }
    }

    private var source: ReelSource {
        ReelSource(videoID: video.id, passages: store.nano.shownClips.filter(\.isPlayable).map(\.range),
                   settings: store.nano.settings, profileName: store.activeProfile.profileName,
                   generation: store.profileGeneration, projectID: store.activeProjectID, ready: ready,
                   languages: store.projectLanguages, conversational: store.nanoConversational(video),
                   scenes: store.scenesVersion, videos: store.videosVersion, bumpers: store.bumpers,
                   templates: AssetCatalogChanges.shared.revision,
                   styles: RecipeSnapshotPlanner.Styles(store.activeProfile),
                   language: store.nano.language.map { .dub($0) } ?? .native,
                   added: store.nano.addedLanguages[video.id] ?? [],
                   translations: store.nano.titleTranslations)
    }

    /// The open draft is this video's in the open project and profile, and
    /// a new one is not still being seeded (a Talking Head's whole clip is
    /// written once its transcript is read; until then it would show as empty).
    private var ready: Bool {
        let nano = store.nano
        guard let projectID = store.activeProjectID, !(nano.draftIsNew && nano.isLoadingContent) else { return false }
        return nano.sourcesProjectID == projectID && nano.generation == store.profileGeneration
            && nano.draftKey == NanoModel.DraftKey(generation: store.profileGeneration, projectID: projectID, videoID: video.id)
    }

    var body: some View {
        let nano = store.nano
        let scope = source.scope
        GeometryReader { geometry in
            VStack(spacing: Theme.spaceS) {
                let picked = store.nanoSelectedLanguages(store.nanoOptions(nano.settings, video: video), video: video)
                if picked.count > 1 { NanoLanguageTabs(video: video, languages: picked.map(\.dubLanguage)) }
                if !scope.ready {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let reel, builtFor?.scope == scope {
                    let aspect = reel.options.renderSettings.aspectRatio
                    // Room for the chevrons, the label, the strip and the buttons.
                    let height = max(120, min(geometry.size.height - 225, (geometry.size.width - 60) / max(aspect, 0.1)))
                    if nano.roughCutShown, let url = store.nanoRoughCutURL {
                        NanoRoughCutPicture(url: url, playback: roughCut)
                            .frame(width: height * aspect, height: height)
                            .frame(width: max(240, height * aspect + 60))
                    } else {
                        RecipeStepPreview(recipe: store.nanoRecipe ?? VideoRecipe(id: "nano-reel", name: "Reel", settings: [:]),
                                          reel: reel, fitting: CGSize(width: height * aspect, height: height))
                            .frame(width: max(240, height * aspect + 60))
                    }
                    NanoRoughCutBar(playback: roughCut)
                        // Leaving step 4 lets the player and its observers go.
                        .onDisappear { roughCut.tearDown() }
                    Text(nano.roughCutShown && store.nanoRoughCutURL != nil
                         ? "Rough cut: plain framing and cuts. The file is made when you generate."
                         : builtFor?.language?.dubLanguage.map { "Preview of the \(DubLanguageChoices.languageName($0)) dub. The file is made when you generate." }
                         ?? "Preview with the recipe. The file is made when you generate.")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if builtFor?.scope != scope {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("No still for this video", systemImage: "photo")
                    } description: {
                        Text(nano.draft.clips.isEmpty ? "Add a passage in step 3 first."
                             : nano.shownClips.isEmpty ? "This language has no passages left. Put one back in step 3."
                             : "The video is not on this Mac. Play shows the reel moving once it is.")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: source) { await build(source) }
        // What is shown is always one of the versions that will be made.
        .onAppear { store.nanoCloseMissingLanguage(video) }
        .onChange(of: store.nanoLanguageTabs(video)) { store.nanoCloseMissingLanguage(video) }
    }

    /// Any of the video's scenes: the steps read its file and set its times
    /// to each passage. A video with no scenes (a Talking Head, or one only
    /// transcribed) stands in as a scene of its own. The options, the title
    /// and the stand-in (a file check) are made off the main actor.
    private func build(_ wanted: ReelSource) async {
        // Not this project's or video's draft yet: show nothing, build nothing.
        guard wanted.ready else { return }
        // Typing a title: wait for a pause, so each keystroke is not planned
        // and rendered. Another video, profile or project builds at once
        // (and shows nothing of the old reel meanwhile).
        if builtFor?.scope == wanted.scope {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
        }
        let video = video
        let profile = store.activeProfile
        let scene = store.scenes.first { $0.videoID == video.id }
        let transcriptLanguage = store.transcriptFacts[video.id]?.language
        let built = await Task.detached(priority: .userInitiated) { () -> RecipeStepReel? in
            guard !wanted.passages.isEmpty,
                  let scene = scene ?? RecipeSnapshotScenes.standIn(for: video) else { return nil }
            var options = AppStore.nanoReelOptions(wanted.settings, video: video, profile: profile,
                                                   conversational: wanted.conversational, bumpers: wanted.bumpers,
                                                   languages: wanted.languages, transcriptLanguage: transcriptLanguage,
                                                   added: wanted.added)
            // A dub first: its captions and its title words, as that version shows them.
            // A recipe that keeps the original words in dubs shows them in every version.
            let translates = DubOverlayTranslation.translates(options)
            let lookup: (String, String) -> String? = { text, code in
                translates ? wanted.translations[DubOverlayTranslation.key(text: text, language: code)] : nil
            }
            options.previewLanguage = wanted.language?.dubLanguage
            options.fixedOverlayTexts = options.fixedOverlayTexts?.map {
                NanoLanguagePick.translated($0, into: wanted.language, lookup: lookup) ?? $0
            }
            let headline = NanoLanguagePick.translated(AppStore.nanoReelHeadline(wanted.settings, templates: OverlayTemplateStore.list()),
                                                       into: wanted.language, lookup: lookup)
            return RecipeStepReel(videoID: video.id, scene: scene, passages: wanted.passages, options: options, headline: headline)
        }.value
        guard !Task.isCancelled, wanted == source else { return }
        reel = built
        builtFor = wanted
    }
}

/// Title, languages, the recipe's summary, and the buttons that make the reel.
private struct NanoPreviewPanel: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    var body: some View {
        let nano = store.nano
        let options = store.nanoOptions(nano.settings, video: video)
        let picked = store.nanoSelectedLanguages(options, video: video)
        let key = store.nanoMadeKey(video, picked: picked)
        let made = store.nanoMadeReels(key)
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceL) {
                    NanoLanguageWarnings(video: video)
                    languages(options, picked: picked)
                    if !made.isEmpty { NanoMadeSection(video: video, made: picked.compactMap { target in made[target].map { (target, $0) } }) }
                    if picked.contains(where: \.isDub) {
                        NanoLipSyncSection(isOn: options.lipSync == true, dubs: picked.count(where: \.isDub),
                                           reelSeconds: dubSeconds(picked), owed: store.nanoLipSyncOwed(key))
                    }
                    title(dubs: picked.compactMap(\.dubLanguage))
                    recipe
                }
                .padding(Theme.spaceL)
            }
            Divider()
            NanoMakeBar(video: video, options: options, picked: picked, made: Set(made.keys))
                .padding(Theme.spaceL)
        }
        // Per profile too: two profiles can each have a video with this id.
        .task(id: "\(store.profileGeneration):\(video.id)") { store.nanoLoadTitleTranslations() }
        .task(id: key) { await store.nanoFindMade(video, key: key) }
    }

    /// The dubs' own length, on average: lip sync is priced over all of them.
    private func dubSeconds(_ picked: [LanguageTarget]) -> Double {
        let lengths = picked.compactMap(\.dubLanguage).map { store.nano.reading($0).seconds }
        return lengths.reduce(0, +) / Double(max(1, lengths.count))
    }

    // MARK: Title

    private var overlayKey: OverlayWords.Key? { store.nanoOverlayKey(videoID: video.id) }

    @ViewBuilder
    private func title(dubs: [String]) -> some View {
        let nano = store.nano
        let design = overlayKey?.design ?? []
        // An overlay with no words to fill (a static design) shows no typed
        // title; only the headline card would.
        let hasTitle = !design.isEmpty || nano.settings.bool("includeHeadline")
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                Text(design.count > 1 ? "Overlay Text" : "Title").font(.headline).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                if hasTitle, design.count > 1 {
                    writeButton(slot: nil, label: "Write All")
                }
            }
            if hasTitle {
                if design.isEmpty {
                    field(placeholder: "Title", slot: 0, text: nano.settings.headline ?? "") { text in
                        nano.settings.setHeadline(text, overlayDesign: [])
                    }
                } else {
                    ForEach(design.indices, id: \.self) { index in
                        let words = nano.settings.overlayWords
                        field(placeholder: design[index], slot: index,
                              text: words.indices.contains(index) ? words[index] : "") { text in
                            var next = nano.settings.overlayWords
                            while next.count < design.count { next.append(design[next.count]) }
                            next[index] = text
                            nano.settings.set(OverlayTextFill.textsKey, .string(WizardExpressExtras.joinedTexts(next)))
                        }
                    }
                }
                if let problem = nano.titleProblem {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
                Text(design.isEmpty ? "Shown on the reel. Leave it empty for none, or let the AI write it from the reel's passages."
                     : "The recipe's overlay shows these. The AI button beside each writes it from the reel's passages.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if store.nanoTranslatesTitle { translations(dubs: dubs, design: design) }
            } else {
                Text("This recipe shows no title. Change the recipe to add one.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    /// A title field with its AI button inside, on the trailing edge.
    private func field(placeholder: String, slot: Int, text: String, set: @escaping (String) -> Void) -> some View {
        HStack(spacing: Theme.spaceXS) {
            TextField(placeholder, text: Binding(get: { text }, set: { value in
                set(value)
                store.nanoSettingsChanged()
                // The words are this video's: remembered for it, so the
                // next video does not take them and this one gets them back.
                if let key = overlayKey { OverlayWords.remember(store.nano.settings.overlayWords, for: key) }
            }))
            .textFieldStyle(.roundedBorder)
            .font(slot == 0 ? .title3.weight(.semibold) : .body)
            .accessibilityLabel(slot == 0 ? "Title" : "Overlay text \(slot + 1)")
            writeButton(slot: slot, label: nil)
        }
    }

    @ViewBuilder
    private func writeButton(slot: Int?, label: String?) -> some View {
        let nano = store.nano
        // The recipe's own fill writing these words now (not a Write here).
        let filling = nano.writingTitle.isEmpty
            && (store.nanoOverlayKey(videoID: nano.video?.id).map { store.overlayWords.running.contains($0) } ?? false)
        if nano.writingTitle.contains(slot ?? -1) {
            ProgressView().controlSize(.small).frame(width: 34)
                .accessibilityLabel("Writing with AI")
        } else {
            NanoAIDirectionMenu(
                title: label, current: nano.titleDirection,
                promptExample: "e.g. a question, under 6 words, name the fighter",
                help: filling ? "The recipe's words are being written now; this waits for them."
                    : nano.draft.clips.isEmpty ? "Add passages first: the AI writes from what they say"
                    : (slot == nil ? "Let the AI write every text from the reel's passages."
                       : "Let the AI write this from the reel's passages.")
                      + " The menu sets the mood, or Prompt… says what you want.",
                run: { store.nanoWriteTitle(slot: slot, direction: $0) })
            .disabled(!nano.writingTitle.isEmpty || filling || nano.draft.clips.isEmpty)
        }
    }

    /// The title in each dub, translated when the AI writes it, for the
    /// user to correct. The dub render uses these words as they are here.
    @ViewBuilder
    private func translations(dubs: [String], design: [String]) -> some View {
        let nano = store.nano
        let originals = store.nanoTitleOriginals
        let shown = originals.indices.filter { !originals[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !dubs.isEmpty, !shown.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                ForEach(dubs, id: \.self) { language in
                    let name = DubLanguageChoices.languageName(language)
                    let missing = shown.contains { store.nanoTitleTranslation(originals[$0], language: language) == nil }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                            VStack(spacing: Theme.spaceXS) {
                                ForEach(shown, id: \.self) { index in
                                    let original = originals[index]
                                    TextField(missing ? "Not translated yet" : original, text: Binding(
                                        get: { store.nanoTitleTranslation(original, language: language) ?? "" },
                                        set: { store.nanoSetTitleTranslation($0, original: original, language: language) }))
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityLabel("\(design.count > 1 ? "Overlay text \(index + 1)" : "Title") in \(name)")
                                }
                            }
                            if nano.translatingTitle.contains(language) {
                                ProgressView().controlSize(.small).frame(width: 22)
                                    .accessibilityLabel("Translating into \(name)")
                            } else {
                                Button(missing ? "Translate into \(name)" : "Translate \(name) Again",
                                       systemImage: missing ? "character.bubble" : "arrow.clockwise") {
                                    store.nanoTranslateTitle(languages: [language], force: !missing)
                                }
                                .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
                                .help(missing ? "Translate the title into \(name)" : "Translate it again, replacing these words")
                            }
                        }
                    }
                }
                Text("Each dub shows its own title. Edit the words here; the dub uses them as written.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Theme.spaceXS)
        }
    }

    // MARK: Languages and recipe

    private func languages(_ options: WizardOptions, picked: [LanguageTarget]) -> some View {
        let spoken = store.runSpokenLanguages(videos: [video]).first.map(DubLanguageChoices.languageName)
        // The video's own language is never dubbed (WizardEngine drops it too).
        let all = store.nanoLanguageTargets(options, video: video)
        let dubs = all.compactMap(\.dubLanguage)
        return VStack(alignment: .leading, spacing: Theme.spaceXS) {
            SectionLabel("Languages")
            FlowLayout(spacing: Theme.spaceXS) {
                ForEach(all, id: \.self) { target in
                    chip(target.dubLanguage.map { "\(DubLanguageChoices.languageName($0)) dub" } ?? "\(spoken ?? "Original"), original",
                         on: picked.contains(target)) { store.nanoToggleLanguage(target, video: video) }
                }
            }
            if picked.isEmpty {
                Text("Pick at least one language to make the reel.")
                    .font(.caption).foregroundStyle(.orange)
            } else if options.muteSource, RecipeDiff.dubOn(store.nano.settings.fields) {
                Text("The recipe mutes the source sound, so there is no speech to dub.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if store.nanoDubsFollowProject {
                Text(dubs.isEmpty ? "The recipe dubs into this project's languages, and it has none."
                     : "The recipe dubs into this project's languages. Click one to leave it out of this reel.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(dubs.isEmpty ? "From the recipe." : "From the recipe. Click one to leave it out of this reel.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func chip(_ text: String, on: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            Label(text, systemImage: on ? "checkmark" : "circle").font(.callout).lineLimit(1).fixedSize()
                .foregroundStyle(on ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .overlay { Capsule().strokeBorder(on ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.35)) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(on ? "Leave \(text) out of this reel" : "Make this reel in \(text) too")
    }

    @ViewBuilder
    private var recipe: some View {
        if let recipe = store.nanoRecipe {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                SectionLabel("From the recipe")
                HStack(spacing: Theme.spaceS) {
                    Text(recipe.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button("Edit") { store.openRecipeEditor(recipe, videoID: video.id, source: .nano) }
                        .buttonStyle(.borderlessHover).lineLimit(1).fixedSize()
                        .disabled(!store.videoRecipesReady)
                        .help("Change \(recipe.name)'s settings and positions; this reel takes the new version")
                    Button("Change") { store.nanoGo(.recipe) }
                        .buttonStyle(.borderlessHover).lineLimit(1).fixedSize()
                        .help("Back to step 2 to pick another recipe")
                }
                NanoRecipeRows(rows: store.nanoRecipeRows(recipe.settings, video: video)
                    .filter { $0.label != "Title" && $0.label != "Languages" && $0.label != "Lip sync" }, trailingValues: true)
            }
        }
    }
}

/// The versions already generated with nothing changed since, each to watch.
private struct NanoMadeSection: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let made: [(target: LanguageTarget, reel: GeneratedVideoRecord)]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            SectionLabel("Already generated")
            ForEach(made, id: \.target) { target, reel in
                HStack(spacing: Theme.spaceS) {
                    Label(store.nanoLanguageName(target.dubLanguage, video: video), systemImage: "checkmark.circle.fill")
                        .font(.callout).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button("Watch") { store.nanoWatchMade(reel, video: video) }
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .help("Watch the version already made")
                }
            }
            Text("Nothing changed since these were made.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Generate (⌘↩, split for languages) and Open in Builder side by side,
/// and how the reel being made is getting on.
private struct NanoMakeBar: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let options: WizardOptions
    /// The languages kept on above; none makes nothing.
    let picked: [LanguageTarget]
    /// Those already generated as the reel is now.
    let made: Set<LanguageTarget>

    var body: some View {
        let nano = store.nano
        let none = picked.isEmpty
        let queue = nano.queue.filter { $0.projectID == store.activeProjectID }
        let ready = nano.finished.first { $0.id == nano.readyID && $0.projectID == store.activeProjectID }
        let empty = nano.draft.clips.isEmpty
        let busy = store.isWizardBatchJobRunning(projectID: store.activeProjectID)
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            if let ready {
                HStack(spacing: Theme.spaceS) {
                    Label("Your reel is ready", systemImage: "checkmark.circle.fill").font(.callout)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button("Watch") { store.nanoWatch(ready.id) }.controlSize(.small).fixedSize()
                }
            }
            if store.isWizardRunning {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: Theme.spaceS) {
                        Text(nano.running == nil ? "Another reel is being made" : store.wizardStatus?.stage ?? "Making your reel")
                            .font(.callout).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                        Button("Stop") { store.cancelWizard() }.controlSize(.small).fixedSize()
                    }
                    ProgressView().progressViewStyle(.linear)
                    if let detail = store.wizardStatus?.detail, !detail.isEmpty, nano.running != nil {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
            ForEach(queue) { request in
                HStack(spacing: Theme.spaceS) {
                    Label("Next: \(request.title)", systemImage: "clock").font(.caption).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button("Remove", systemImage: "xmark") { nano.queue.removeAll { $0.id == request.id } }
                        .labelStyle(.iconOnly).buttonStyle(.borderlessHover).help("Do not make this reel")
                }
            }
            if !queue.isEmpty, nano.running == nil, !store.isWizardRunning {
                if store.nanoQueueIsWaiting {
                    Text("Starts when the current job is done").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Button("Make the Waiting Reels") { store.nanoResumeQueue() }.controlSize(.small)
                }
            }
            ReviewedGenerateBar(panel: .nano, videoIDs: [video.id])
            if options.effectiveDubLanguages.isEmpty, store.nanoDubsFollowProject, !options.muteSource { NoProjectDubLanguagesNotice() }
            let dubs = picked.compactMap(\.dubLanguage)
            let original = picked.contains(.native)
            let again = !none && picked.allSatisfy(made.contains)
            let base = store.isWizardRunning ? "Generate Next" : again ? "Generate Again" : "Generate"
            HStack(spacing: Theme.spaceS) {
                Group {
                    if dubs.isEmpty {
                        Button { store.nanoGenerate(languages: picked) } label: {
                            Text(base).lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                    } else {
                        GenerateLanguagesButton(base: base, controlSize: .large, fullWidth: true,
                                                shortcut: KeyboardShortcut(.return, modifiers: .command),
                                                help: store.isWizardRunning ? "Make this reel in every language after the one being made (⌘↩)"
                                                    : "Make the reel in every language (⌘↩)",
                                                videoIDs: [video.id], dubLanguages: dubs, includesOriginal: original,
                                                compactTitle: true, made: made) { languages in
                            store.nanoGenerate(languages: languages ?? picked)
                        }
                    }
                }
                .disabled(empty || none || (busy && !store.isWizardRunning))
                .help(none ? "Pick a language above first" : empty ? "Add a passage first" : store.isWizardRunning ? "Make this reel after the one being made (⌘↩)" : "Make the reel (⌘↩)")
                // Open In (docs/Nano-Open-In-Plan.md): the Builder, AI Wizard
                // Express or the Full AI Wizard, set up with this reel.
                Menu {
                    ForEach(NanoOpenIn.Target.allCases) { target in
                        Button { store.nanoOpenIn(target) } label: {
                            Label(target.title, systemImage: target.systemImage).lineLimit(1).fixedSize()
                        }
                        .help(target.help)
                    }
                } label: {
                    Text("Open In…").lineLimit(1).frame(maxWidth: .infinity)
                }
                .menuIndicator(.visible)
                .help("Open this reel in the Builder, AI Wizard Express or the Full AI Wizard")
                .disabled(empty || none || busy || store.isWizardRunning)
            }
            .controlSize(.large)
        }
    }
}

// MARK: - After rendering

/// The language versions of one reel: the watched one and its siblings.
@MainActor private func nanoVersions(of reel: GeneratedVideoRecord, store: AppStore) -> [GeneratedVideoRecord] {
    guard let group = reel.languageGroupID else { return [reel] }
    let members = store.nano.finished.filter { $0.languageGroupID == group && $0.projectID == reel.projectID }
    return members.isEmpty ? [reel] : OutputLanguageGroups.ordered(members)
}

/// The finished reel playing, with a switch between its languages.
private struct NanoFinishedPlayer: View {
    @Environment(AppStore.self) private var store
    let reel: GeneratedVideoRecord
    @State private var player: AVPlayer?
    @State private var aspect: CGFloat = 9 / 16

    var body: some View {
        let versions = nanoVersions(of: reel, store: store)
        VStack(spacing: Theme.spaceM) {
            if versions.count > 1 {
                Picker("Language", selection: Binding(get: { reel.id }, set: { store.nanoWatch($0) })) {
                    ForEach(versions) { version in
                        Text(OutputLanguageGroups.languageName(version) ?? OutputLanguageGroups.chip(version)).tag(version.id)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Watch another language of this reel")
            }
            ScrubbingPlayerView(player: player, aspect: aspect, pictureOverlay: { _ in EmptyView() })
                .frame(maxWidth: 420, maxHeight: .infinity)
        }
        .task(id: reel.id) {
            player?.pause()
            player = nil
            guard await DrivePlayback.prepare(reel.url), let asset = try? await DriveLocalAsset.make(reel.url) else { return }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                // Another language picked meanwhile: its own load sets the shape.
                guard !Task.isCancelled else { return }
                let shown = CGRect(origin: .zero, size: size).applying(transform).size
                if abs(shown.height) > 0 { aspect = abs(shown.width) / abs(shown.height) }
            }
            guard !Task.isCancelled else { return }
            player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        }
        .onDisappear { player?.pause() }
    }
}

/// Saved, the caption, Post, and where to go next.
private struct NanoFinishedPanel: View {
    @Environment(AppStore.self) private var store
    let reel: GeneratedVideoRecord
    @State private var verdict = 0
    /// The user rated it here, so a late read must not undo that.
    @State private var rated = false
    @State private var posting = false

    var body: some View {
        let live = store.currentGeneratedVideo(reel)
        let versions = nanoVersions(of: reel, store: store)
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceL) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(versions.count == 1 ? "Your reel is saved to Exports" : "\(versions.count) reels saved to Exports",
                              systemImage: "checkmark")
                            .font(.headline).lineLimit(1)
                        Text(versions.map { version in
                            "\(OutputLanguageGroups.languageName(version) ?? "Reel") \(version.duration.timecode)"
                        }.joined(separator: " · "))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    // Finished while this one is watched, such as a second Try Again.
                    if let ready = store.nano.finished.first(where: { $0.id == store.nano.readyID && $0.projectID == store.activeProjectID }),
                       !versions.contains(where: { $0.id == ready.id }) {
                        HStack(spacing: Theme.spaceS) {
                            Label(OutputLanguageGroups.languageName(ready).map { "Another reel is ready: \($0)" } ?? "Another reel is ready",
                                  systemImage: "checkmark.circle.fill")
                                .font(.callout).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                            Button("Watch") { store.nanoWatch(ready.id) }.controlSize(.small).fixedSize()
                        }
                    }
                    // Every language's, so a dub's shows while the original is watched.
                    ForEach(versions) { version in
                        if let report = version.qualityReport?.lipSync, report.warning != nil {
                            LipSyncReportNotice(report: report, language: versions.count > 1 ? OutputLanguageGroups.languageName(version) : nil,
                                                retrying: store.nanoIsRetryingLipSync(version), blocked: store.nanoRetryIsBlocked,
                                                retry: store.nanoCanRetryLipSync(version) ? { store.nanoRetryLipSync(version) } : nil)
                        }
                    }
                    VStack(alignment: .leading, spacing: Theme.spaceS) {
                        SectionLabel("Instagram caption")
                        if store.isWritingPostText(for: live) {
                            HStack { ProgressView().controlSize(.small); Text("Writing…").foregroundStyle(.secondary) }
                        } else if live.caption.isEmpty {
                            Button("Write Caption", systemImage: "text.quote") { store.writePostText(for: live) }
                                .help("Write the Instagram caption and hashtags")
                        } else {
                            Text(live.caption).font(.callout).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(Theme.spaceS)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                        }
                        HStack(spacing: Theme.spaceS) {
                            Button("Post…") { posting = true }
                                .buttonStyle(.borderedProminent).help("Post this reel to Instagram")
                            Button("Copy Caption") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(live.caption, forType: .string)
                            }
                            .disabled(live.caption.isEmpty)
                            Spacer(minLength: 0)
                            Button("Rewrite") { store.writePostText(for: live) }
                                .buttonStyle(.borderlessHover)
                                .disabled(store.isWritingPostText(for: live) || live.caption.isEmpty)
                                .help("Write the caption again")
                        }
                        .lineLimit(1)
                    }
                    HStack(spacing: Theme.spaceS) {
                        Text("How is it?").font(.callout).foregroundStyle(.secondary)
                        ThumbsToggle(value: Binding(get: { verdict }, set: {
                            verdict = $0
                            rated = true
                            store.saveReviewVerdict($0, for: live)
                        }))
                        Spacer(minLength: 0)
                        Button { store.openInBuilder(live) } label: {
                            Label("Builder", systemImage: "hammer").lineLimit(1).fixedSize()
                        }
                        .buttonStyle(.borderlessHover)
                        .help("Open this reel's timeline in the Builder")
                    }
                }
                .padding(Theme.spaceL)
            }
            Divider()
            HStack(spacing: Theme.spaceS) {
                Button { store.nanoAnotherFromThisVideo() } label: {
                    Text("Another from This Video").lineLimit(1).frame(maxWidth: .infinity)
                }
                .disabled(!store.nanoAnotherTargetsWatched)
                .help(store.nanoAnotherTargetsWatched ? "Keep the recipe and go back to step 3 with new passages"
                      : "This reel was made from another video. Pick that video in step 1 to make another from it.")
                Button { store.nanoNewVideo() } label: {
                    Text("New Video").lineLimit(1).frame(maxWidth: .infinity)
                }
                .help("Back to step 1 to pick another video")
            }
            .controlSize(.large)
            .padding(Theme.spaceL)
        }
        .task(id: reel.id) {
            // Another reel or language: its own rating, or none.
            rated = false
            verdict = 0
            let saved = await store.loadReview(for: reel)?.review.verdict
            guard !Task.isCancelled, !rated else { return }
            verdict = saved ?? 0
        }
        .sheet(isPresented: $posting) { InstagramPublishSheet(video: live) }
    }
}

/// Step 4's still for a video with no scenes (a Talking Head video is only
/// transcribed): the whole video as a scene of its own.
enum NanoStillScene {
    static func standIn(for video: VideoRecord) -> SceneRecord? { RecipeSnapshotScenes.standIn(for: video) }
}

// MARK: - Rough cut in place of the still

/// The inline rough cut's player: Play, the playhead and the speed.
@MainActor @Observable
final class NanoRoughCutPlayback {
    private(set) var player: AVPlayer?
    private(set) var url: URL?
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    /// Play pressed while the rough cut was still being made: it starts once loaded.
    var playWhenLoaded = false
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    /// Let go without leaving step 4 (a profile switch): the observers go
    /// too, without telling observers about properties of an object going away.
    isolated deinit {
        _player?.pause()
        if let observer { _player?.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func load(_ url: URL) {
        guard url != self.url else {
            if playWhenLoaded { playWhenLoaded = false; play() }
            return
        }
        // Play pressed while it was being made survives the old player going.
        let wanted = playWhenLoaded
        tearDown()
        playWhenLoaded = wanted
        self.url = url
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        let player = AVPlayer(playerItem: item)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.time = time.seconds
                if let seconds = self.player?.currentItem?.duration.seconds, seconds.isFinite { self.duration = seconds }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.seek(to: 0)
            }
        }
        self.player = player
        if playWhenLoaded {
            playWhenLoaded = false
            play()
        }
    }

    func play() {
        guard let player else { playWhenLoaded = true; return }
        player.setReviewSpeed(PlaybackSpeed.stored())
        player.playImmediately(atRate: Float(PlaybackSpeed.stored()))
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func seek(to seconds: Double) {
        time = seconds
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setSpeed(_ speed: Double) {
        player?.setReviewSpeed(speed)
    }

    func tearDown() {
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        observer = nil
        endObserver = nil
        player = nil
        url = nil
        isPlaying = false
        playWhenLoaded = false
        time = 0
        duration = 0
    }
}

/// The rough cut where the still was.
private struct NanoRoughCutPicture: View {
    let url: URL
    let playback: NanoRoughCutPlayback

    var body: some View {
        PlayerView(player: playback.player, controlsStyle: .none)
            .background(.black, in: RoundedRectangle(cornerRadius: Theme.mediaRadius))
            .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
            .task(id: url) { playback.load(url) }
            .onDisappear { playback.pause() }
            .accessibilityLabel("Rough cut")
    }
}

/// Under the preview: Play (renders a rough cut of the reel as it is, then
/// plays it in the still's place), the playhead, the speed, and back to the still.
private struct NanoRoughCutBar: View {
    @Environment(AppStore.self) private var store
    let playback: NanoRoughCutPlayback
    @AppStorage(PlaybackSpeed.key) private var speed = 1.0

    var body: some View {
        let nano = store.nano
        let job = store.nanoRoughCutJob
        let making = job?.status == .running
        let url = store.nanoRoughCutURL
        let shown = nano.roughCutShown && url != nil
        HStack(spacing: Theme.spaceS) {
            if making {
                ProgressView().controlSize(.small)
                Text(job.map { $0.statusLine.isEmpty ? "Making the rough cut…" : $0.statusLine } ?? "Making the rough cut…")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Button("Stop") {
                    if let job { store.jobs.cancel(job.id) }
                    playback.playWhenLoaded = false
                }
                .controlSize(.small).fixedSize()
            } else {
                Button(playback.isPlaying && shown ? "Pause" : "Play",
                       systemImage: playback.isPlaying && shown ? "pause.fill" : "play.fill") {
                    if shown, playback.player != nil {
                        playback.isPlaying ? playback.pause() : playback.play()
                    } else if let url, playback.url == url {
                        // Made already and loaded: back in the still's place, playing.
                        store.nano.roughCutShown = true
                        playback.play()
                    } else {
                        playback.playWhenLoaded = store.nanoPlayRoughCut()
                    }
                }
                .lineLimit(1).fixedSize()
                .disabled(nano.draft.clips.isEmpty || store.isWizardBatchJobRunning(projectID: store.activeProjectID))

                .help(url == nil ? "Make a quick rough cut of the reel as it is now and play it here"
                      : "Play the rough cut of the reel")
                if shown {
                    Slider(value: Binding(get: { playback.time }, set: { playback.seek(to: $0) }),
                           in: 0...max(0.1, playback.duration))
                        .controlSize(.small)
                        .accessibilityLabel("Playhead")
                    Text("\(playback.time.timecode) / \(playback.duration.timecode)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                } else if case .failed(let message)? = job?.status {
                    Text("Could not make the rough cut: \(message)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
            PlaybackSpeedControl(rate: $speed)
                .fixedSize()
            if shown {
                Button("Show Still", systemImage: "photo") {
                    playback.pause()
                    store.nano.roughCutShown = false
                }
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover)
                .help("Back to the still with the recipe on")
            }
        }
        .frame(maxWidth: 520)
        .onChange(of: speed) { _, new in playback.setSpeed(new) }
        // Stopped or failed: nothing will load, so nothing waits to play.
        .onChange(of: making) { _, now in
            if !now, store.nanoRoughCutURL == nil { playback.playWhenLoaded = false }
        }
        .onChange(of: url) { _, new in
            // The reel changed: the old rough cut leaves the screen.
            if new == nil { playback.tearDown() }
        }
    }
}
