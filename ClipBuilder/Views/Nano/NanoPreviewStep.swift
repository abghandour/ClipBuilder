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

    /// What Play makes.
    private var note: String {
        store.nano.roughCutShown && store.nanoRoughCutURL != nil ? "Rough cut: plain framing and cuts. The file is made when you generate."
            : "Play makes a quick rough cut with plain framing. The file is made when you generate."
    }

    var body: some View {
        let nano = store.nano
        let scope = source.scope
        GeometryReader { geometry in
            VStack(spacing: Theme.spaceS) {
                let name = store.nanoLanguageName(nano.language, video: video)
                let pieces = store.nanoSpeedPieces(nano.language, video: video)
                Text("\(Text(name).fontWeight(.semibold).foregroundStyle(.primary)) · \(nano.language == nil ? "original" : "dub"), \(NanoPassagePick.clock(pieces.isEmpty ? nano.reading(nano.language).seconds : ReelSpeed.seconds(pieces)))")
                    .foregroundStyle(.secondary).lineLimit(1)
                if !scope.ready {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let reel, builtFor?.scope == scope {
                    let aspect = reel.options.renderSettings.aspectRatio
                    if let language = nano.language {
                        // The picture on the left, what is said beside it.
                        let side = max(292, min(geometry.size.width * 0.45, (geometry.size.height - 250) * aspect + 60))
                        HStack(alignment: .top, spacing: Theme.spaceL) {
                            VStack(spacing: Theme.spaceS) {
                                picture(reel, height: max(120, min(geometry.size.height - 250, (side - 60) / max(aspect, 0.1))),
                                        dub: store.nanoShownVoices(language, video: video)?.heard ?? [])
                                NanoDubBar(video: video, language: language, playback: roughCut)
                            }
                            .frame(width: side)
                            NanoVoicesList(video: video, language: language, playback: roughCut)
                        }
                        .onDisappear { roughCut.tearDown() }
                    } else {
                        // Room for the chevrons, the strip with its names and the buttons.
                        picture(reel, height: max(120, min(geometry.size.height - 240, (geometry.size.width - 60) / max(aspect, 0.1))), dub: [])
                        NanoRoughCutBar(video: video, playback: roughCut)
                            // Leaving step 4 lets the player and its observers go.
                            .onDisappear { roughCut.tearDown() }
                        Text(note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .lineLimit(2, reservesSpace: true)
                    }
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
        // Another dub's voices stop with it.
        .onChange(of: nano.language) { roughCut.tearDown() }
        // A dub opened here first is translated and checked as in step 3.
        .task(id: "\(nano.contentVideoID ?? 0)|\(nano.language ?? "")") {
            guard nano.language != nil, nano.contentVideoID == video.id, !store.nanoUnchecked(nano.language).isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            store.nanoCheckPassages()
        }
        // What is shown is always one of the versions that will be made.
        .onAppear { store.nanoCloseMissingLanguage(video) }
        .onChange(of: store.nanoLanguageTabs(video)) { store.nanoCloseMissingLanguage(video) }
    }

    @ViewBuilder
    private func picture(_ reel: RecipeStepReel, height: Double, dub: [DubLine]) -> some View {
        let aspect = reel.options.renderSettings.aspectRatio
        if store.nano.roughCutShown, let url = store.nanoRoughCutURL {
            NanoRoughCutPicture(source: .init(url: url, dub: dub, keepsRoom: !dub.isEmpty && store.nanoKeepsRoom(video),
                                              pieces: store.nanoSpeedPieces(store.nano.language, video: video)), playback: roughCut)
                .frame(width: height * aspect, height: height)
                .frame(width: max(240, height * aspect + 60))
        } else {
            RecipeStepPreview(recipe: store.nanoRecipe ?? VideoRecipe(id: "nano-reel", name: "Reel", settings: [:]),
                              reel: reel, fitting: CGSize(width: height * aspect, height: height))
                .frame(width: max(240, height * aspect + 60))
        }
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

/// A card per language version, the recipe in short, and Generate with what
/// it makes and costs.
private struct NanoPreviewPanel: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    let video: VideoRecord
    /// Nil until read, and when the keychain could not be read.
    @State private var hasLipSyncKey: Bool?
    @State private var keyProbe = 0

    var body: some View {
        let options = store.nanoOptions(store.nano.settings, video: video)
        let picked = store.nanoSelectedLanguages(options, video: video)
        let key = store.nanoMadeKey(video, picked: picked)
        let made = store.nanoMadeReels(key)
        let toMake = NanoLanguagePick.toMake(picked, made: Set(made.keys), again: store.nano.makeAgain)
        let syncs = toMake.contains { options.lipSyncs($0.dubLanguage) }
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceL) {
                    versions(options, picked: picked, made: made, toMake: toMake, key: key)
                    recipe
                }
                .padding(Theme.spaceL)
            }
            Divider()
            NanoMakeBar(video: video, options: options, picked: picked, toMake: toMake, madeKey: key, anyMade: !made.isEmpty,
                        hasLipSyncKey: hasLipSyncKey != false,
                        versions: toMake.map { version($0, options: options, made: made, key: key) })
                .padding(Theme.spaceL)
        }
        // Per profile too: two profiles can each have a video with this id.
        .task(id: "\(store.profileGeneration):\(video.id)") { store.nanoLoadTitleTranslations() }
        .task(id: key) { await store.nanoFindMade(video, key: key) }
        .task(id: picked.compactMap(\.dubLanguage).compactMap { store.nanoVoicesKey($0, video: video) }) {
            await store.nanoReadVoices(picked.compactMap(\.dubLanguage).compactMap { store.nanoVoicesKey($0, video: video) })
        }
        // Checked again when the app comes forward: the key is added in Settings.
        // Off reads nothing: a keychain read can raise a password prompt.
        .task(id: "\(syncs)|\(scenePhase)") { if syncs { await readKey() } }
        .onReceive(NotificationCenter.default.publisher(for: LipSyncService.keyChanged)) { _ in
            if syncs { Task { await readKey() } }
        }
    }

    /// Only the newest read counts.
    private func readKey() async {
        keyProbe += 1
        let mine = keyProbe
        let state = await Task.detached { LipSyncService.keyState }.value
        guard mine == keyProbe else { return }
        hasLipSyncKey = state
    }

    /// Its lines are lip-synced or made as they would be said now, so its
    /// voices are paid for too.
    private func voiceReady(_ target: LanguageTarget, made: [LanguageTarget: GeneratedVideoRecord], key: AppStore.NanoMadeKey) -> Bool {
        made[target] != nil || store.nanoVoices(target.dubLanguage, video: video)?.isReady == true
            || store.nanoLipSyncOwed(key, languages: [target]).map { $0 < 0.05 } ?? false
    }

    private func version(_ target: LanguageTarget, options: WizardOptions, made: [LanguageTarget: GeneratedVideoRecord],
                         key: AppStore.NanoMadeKey) -> NanoMakeSummary.Version {
        NanoMakeSummary.Version(
            name: store.nanoLanguageName(target.dubLanguage, video: video), isDub: target.isDub,
            lipSyncSeconds: options.lipSyncs(target.dubLanguage)
                ? store.nanoLipSyncOwed(key, languages: [target]) ?? store.nano.reading(target.dubLanguage).seconds : 0,
            voiceReady: target.isDub && voiceReady(target, made: made, key: key),
            voiceCredits: store.nanoVoices(target.dubLanguage, video: video)?.credits)
    }

    // MARK: Versions and recipe

    private func versions(_ options: WizardOptions, picked: [LanguageTarget], made: [LanguageTarget: GeneratedVideoRecord],
                          toMake: [LanguageTarget], key: AppStore.NanoMadeKey) -> some View {
        // The video's own language is never dubbed (WizardEngine drops it too).
        let all = store.nanoLanguageTargets(options, video: video)
        let dubs = all.compactMap(\.dubLanguage)
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            VStack(alignment: .leading, spacing: 2) {
                Text(all.count > 1 ? "Versions" : "Version").font(.headline).lineLimit(1)
                Group {
                    if options.muteSource, RecipeDiff.dubOn(store.nano.settings.fields) {
                        Text("The recipe mutes the source sound, so there is no speech to dub.")
                    } else if all.count > 1 {
                        Text("One reel for each language you tick. Click a version to see it.")
                    } else if store.nanoDubsFollowProject, dubs.isEmpty {
                        Text("The recipe dubs into this project's languages, and it has none.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(all, id: \.self) { target in
                let isPicked = picked.contains(target)
                NanoVersionCard(video: video, target: target, isPicked: isPicked, isTicked: toMake.contains(target), made: made[target],
                                showsTick: all.count > 1 || made[target] != nil || !isPicked,
                                isOpen: isPicked ? picked.count < 3 || store.nano.language == target.dubLanguage : !target.isDub,
                                lipSyncs: options.lipSyncs(target.dubLanguage),
                                owed: store.nanoLipSyncOwed(key, languages: [target]),
                                voiceReady: target.isDub && voiceReady(target, made: made, key: key), hasLipSyncKey: hasLipSyncKey)
            }
        }
    }

    @ViewBuilder
    private var recipe: some View {
        if let recipe = store.nanoRecipe {
            let style = NanoMakeSummary.style(store.nanoRecipeRows(recipe.settings, video: video))
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                HStack(spacing: Theme.spaceS) {
                    Text("Style").font(.headline).lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                    Button("Edit Recipe…") { store.openRecipeEditor(recipe, videoID: video.id, source: .nano) }
                        .lineLimit(1).fixedSize()
                        .disabled(!store.videoRecipesReady)
                        .help("Change \(recipe.name)'s settings and positions; this reel takes the new version")
                    Button("Pick Another…") { store.nanoGo(.recipe) }
                        .lineLimit(1).fixedSize()
                        .help("Back to step 2 to pick another recipe")
                }
                .controlSize(.small)
                Text(recipe.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                Group {
                    Text(style.on)
                    if let off = style.off { Text(off) }
                    Text("Edit Recipe changes it for future reels too.").padding(.top, 2)
                }
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What Generate makes and costs, Generate (⌘↩) and Open In side by side,
/// and how the reel being made is getting on.
private struct NanoMakeBar: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let options: WizardOptions
    /// The languages kept on above; none makes nothing.
    let picked: [LanguageTarget]
    /// Of those, the ones ticked: not made yet, or made once more.
    let toMake: [LanguageTarget]
    let madeKey: AppStore.NanoMadeKey
    let anyMade: Bool
    let hasLipSyncKey: Bool
    /// `toMake`, for the summary.
    let versions: [NanoMakeSummary.Version]
    /// Generate was pressed before it was known what is made already.
    @State private var isWaiting = false

    private var isBusy: Bool { store.isWizardBatchJobRunning(projectID: store.activeProjectID) }
    private var canGenerate: Bool {
        !store.nano.draft.clips.isEmpty && !toMake.isEmpty && (!isBusy || store.isWizardRunning)
    }

    private func generate() {
        isWaiting = false
        // Asked again after a wait: a rough cut may have started meanwhile.
        guard canGenerate else { return }
        guard store.nanoMadeIsKnown(madeKey) else { isWaiting = true; return }
        store.nanoGenerate(languages: toMake)
    }

    var body: some View {
        let nano = store.nano
        let none = picked.isEmpty
        let queue = nano.queue.filter { $0.projectID == store.activeProjectID }
        let ready = nano.finished.first { $0.id == nano.readyID && $0.projectID == store.activeProjectID }
        let empty = nano.draft.clips.isEmpty
        let busy = isBusy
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
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.spaceS) {
                    Text(NanoMakeSummary.headline(versions)).fontWeight(.semibold)
                    Spacer(minLength: 0)
                    if let cost = NanoMakeSummary.cost(versions, model: LipSync.model(store.settings.ai.lipSync?.model),
                                                       hasLipSyncKey: hasLipSyncKey, engine: store.dubEngine) {
                        Text(cost)
                    }
                }
                .font(.callout).lineLimit(1)
                Text(NanoMakeSummary.detail(versions, anyMade: anyMade, engine: store.dubEngine, hasLipSyncKey: hasLipSyncKey))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: Theme.spaceS) {
                Button(action: generate) {
                    Text(NanoMakeSummary.button(versions, queued: store.isWizardRunning))
                        .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canGenerate)
                .help(none ? "Tick a version above first" : empty ? "Add a passage first"
                      : toMake.isEmpty ? "Tick a version above to make it once more"
                      : store.isWizardRunning ? "Make this after the reel being made (⌘↩)" : "Make the versions ticked above (⌘↩)")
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
        // Pressed for the reel as it was: an edit since then, or another
        // choice of versions, asks for a new press before anything is paid.
        .onChange(of: madeKey) { isWaiting = false }
        .onChange(of: store.nano.makeAgain) { isWaiting = false }
        .onChange(of: canGenerate) { _, can in if !can { isWaiting = false } }
        .onDisappear { isWaiting = false }
        // A moment after the last edit it is known: then only what changed is made.
        .onChange(of: store.nanoMadeIsKnown(madeKey)) { _, known in if known, isWaiting { generate() } }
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
                        if let missing = ReelPart.warning(version.qualityReport?.missing ?? []) {
                            NanoMissingNotice(text: missing, language: versions.count > 1 ? OutputLanguageGroups.languageName(version) : nil,
                                              again: store.nanoCanMakeAgain(version) ? { store.nanoMakeAgain(version) } : nil,
                                              making: store.nanoIsRetryingLipSync(version), blocked: store.nanoRetryIsBlocked)
                        }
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
    private(set) var source: Source?
    var url: URL? { source?.url }
    /// The line being played by itself.
    private(set) var playingLineID: String?
    /// Why the dub is not heard.
    private(set) var problem: String?
    /// The dub, or the original's sound under it.
    var hearsDub = true {
        didSet { if let tracks { player?.currentItem?.audioMix = NanoDubSound.mix(tracks, hearsDub: hearsDub) } }
    }
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    /// Play pressed while the rough cut was still being made: it starts once loaded.
    var playWhenLoaded = false
    @ObservationIgnored private var tracks: NanoDubSound.Tracks?
    @ObservationIgnored private var stopAt: Double?
    @ObservationIgnored private var alone: AVPlayer?
    @ObservationIgnored private var aloneTask: Task<Void, Never>?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    /// Let go without leaving step 4 (a profile switch): the observers go
    /// too, without telling observers about properties of an object going away.
    isolated deinit {
        aloneTask?.cancel()
        alone?.pause()
        _player?.pause()
        if let observer { _player?.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    /// The rough cut, and the voices heard over it.
    struct Source: Equatable {
        var url: URL
        var dub: [DubLine] = []
        /// The rough cut's room under the voices.
        var keepsRoom = false
        /// Played as fast as the reel will be; empty at normal speed.
        var pieces: [ReelSpeed.Piece] = []
    }

    /// Being put together; a later load or teardown makes it nobody's.
    private(set) var isLoading = false
    /// Changed to load what is on screen once more (`retry`).
    private(set) var attempts = 0
    @ObservationIgnored private var loadID = 0

    func retry() {
        problem = nil
        playWhenLoaded = true
        attempts += 1
    }

    func load(_ source: Source) async {
        loadID += 1
        let mine = loadID
        guard source != self.source || player == nil else {
            isLoading = false
            if playWhenLoaded { playWhenLoaded = false; play() }
            return
        }
        isLoading = true
        defer { if mine == loadID { isLoading = false } }
        let item: AVPlayerItem
        var tracks: NanoDubSound.Tracks?
        do {
            if source.dub.isEmpty, source.pieces.isEmpty {
                item = AVPlayerItem(url: source.url)
                item.audioTimePitchAlgorithm = .timeDomain
            } else {
                let made = try await NanoDubSound.item(picture: source.url, lines: source.dub, keepsRoom: source.keepsRoom, pieces: source.pieces)
                item = made.item
                tracks = source.dub.isEmpty ? nil : made.tracks
            }
        } catch {
            guard !Task.isCancelled, mine == loadID else { return }
            // Never the earlier voices under these lines.
            tearDown()
            problem = "\(source.dub.isEmpty ? "The rough cut" : "The dub") could not be played: \(error.localizedDescription)"
            return
        }
        guard !Task.isCancelled, mine == loadID else { return }
        // Play pressed while it was being made survives the old player going,
        // and so does the playhead when only a voice changed.
        let wanted = playWhenLoaded, at = source.url == url ? ReelSpeed.map(ReelSpeed.unmap(time, self.source?.pieces ?? []), source.pieces) : 0
        tearDown()
        playWhenLoaded = wanted
        self.source = source
        self.tracks = tracks
        item.audioMix = tracks.map { NanoDubSound.mix($0, hearsDub: hearsDub) }
        let player = AVPlayer(playerItem: item)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.time = time.seconds
                if let seconds = self.player?.currentItem?.duration.seconds, seconds.isFinite { self.duration = seconds }
                if let stop = self.stopAt, time.seconds >= stop, self.isPlaying { self.pause() }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.pause()
                self?.seek(to: 0)
            }
        }
        self.player = player
        if at > 0 { seek(to: at) }
        if playWhenLoaded {
            playWhenLoaded = false
            play()
        }
    }

    /// One line: over the picture when it is on screen, else the voice alone.
    func play(_ line: DubLine, id: String, overPicture: Bool) {
        pause()
        problem = nil
        if overPicture, player != nil, tracks != nil {
            hearsDub = true
            let pieces = source?.pieces ?? []
            seek(to: ReelSpeed.map(line.start, pieces))
            play()
            stopAt = ReelSpeed.map(line.start + line.duration, pieces)
            playingLineID = id
            return
        }
        playingLineID = id
        aloneTask = Task {
            var line = line
            line.start = 0
            do {
                let item = try await NanoDubSound.item(picture: nil, lines: [line]).item
                guard !Task.isCancelled else { return }
                let voice = AVPlayer(playerItem: item)
                alone = voice
                voice.play()
                // Paused or another line: the task is cancelled.
                try await Task.sleep(for: .seconds(line.duration + 0.15))
                if playingLineID == id { pause() }
            } catch {
                guard !Task.isCancelled else { return }
                problem = "The line could not be played: \(error.localizedDescription)"
                playingLineID = nil
            }
        }
    }

    func play() {
        endLine()
        guard let player else { playWhenLoaded = true; return }
        player.setReviewSpeed(PlaybackSpeed.stored())
        player.playImmediately(atRate: Float(PlaybackSpeed.stored()))
        isPlaying = true
    }

    func pause() {
        endLine()
        player?.pause()
        isPlaying = false
    }

    private func endLine() {
        stopAt = nil
        playingLineID = nil
        aloneTask?.cancel()
        aloneTask = nil
        alone?.pause()
        alone = nil
    }

    func seek(to seconds: Double) {
        time = seconds
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setSpeed(_ speed: Double) {
        player?.setReviewSpeed(speed)
    }

    func tearDown() {
        loadID += 1
        isLoading = false
        endLine()
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        observer = nil
        endObserver = nil
        player = nil
        source = nil
        tracks = nil
        problem = nil
        isPlaying = false
        playWhenLoaded = false
        time = 0
        duration = 0
    }
}

/// The rough cut where the still was.
private struct NanoRoughCutPicture: View {
    private struct Load: Equatable {
        var source: NanoRoughCutPlayback.Source
        var attempt: Int
    }
    let source: NanoRoughCutPlayback.Source
    let playback: NanoRoughCutPlayback

    var body: some View {
        PlayerView(player: playback.player, controlsStyle: .none)
            .background(.black, in: RoundedRectangle(cornerRadius: Theme.mediaRadius))
            .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
            .task(id: Load(source: source, attempt: playback.attempts)) { await playback.load(source) }
            .onDisappear { playback.pause() }
            .accessibilityLabel("Rough cut")
    }
}

/// Under the preview: Play (renders a rough cut of the reel as it is, then
/// plays it in the still's place), the playhead, the speed, and back to the still.
private struct NanoRoughCutBar: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let playback: NanoRoughCutPlayback
    @AppStorage(PlaybackSpeed.key) private var speed = 1.0

    var body: some View {
        let nano = store.nano
        let job = store.nanoRoughCutJob
        let making = job?.status == .running
        let url = store.nanoRoughCutURL
        let shown = nano.roughCutShown && url != nil
        // The player may still hold it at another speed.
        let isLoaded = url.map { playback.source == .init(url: $0, pieces: store.nanoSpeedPieces(nil, video: video)) } ?? false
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
                Button(playback.isPlaying && shown ? "Pause" : shown ? "Play" : "Play Rough Cut",
                       systemImage: playback.isPlaying && shown ? "pause.fill" : "play.fill") {
                    if shown, playback.isPlaying {
                        playback.pause()
                        playback.playWhenLoaded = false
                    } else if isLoaded {
                        // Made already and loaded: back in the still's place, playing.
                        store.nano.roughCutShown = true
                        playback.play()
                    } else if shown, !playback.isLoading {
                        // It could not be put together: tried once more.
                        playback.retry()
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
                if shown, let problem = playback.problem {
                    Text(problem).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(problem)
                }
            }
            if shown {
                PlaybackSpeedControl(rate: $speed)
                    .fixedSize()
                Button("Show Still") {
                    playback.pause()
                    store.nano.roughCutShown = false
                }
                .lineLimit(1).fixedSize()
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
