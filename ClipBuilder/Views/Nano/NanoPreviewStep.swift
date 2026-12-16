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
/// order with the typed title. Watch Rough Cut shows it moving.
private struct NanoPreviewStill: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    /// Built in the task below, off the main actor and a moment after the
    /// last edit (a typed title), never per redraw.
    @State private var reel: RecipeStepReel?
    /// The source `reel` was built from; nil until the first build lands.
    @State private var builtFor: ReelSource?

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

        var scope: Scope {
            Scope(videoID: videoID, profileName: profileName, generation: generation, projectID: projectID, ready: ready)
        }
    }

    private var source: ReelSource {
        ReelSource(videoID: video.id, passages: store.nano.draft.clips.filter(\.isPlayable).map(\.range),
                   settings: store.nano.settings, profileName: store.activeProfile.profileName,
                   generation: store.profileGeneration, projectID: store.activeProjectID, ready: ready,
                   languages: store.projectLanguages, conversational: store.nanoConversational(video),
                   scenes: store.scenesVersion, videos: store.videosVersion, bumpers: store.bumpers,
                   templates: AssetCatalogChanges.shared.revision,
                   styles: RecipeSnapshotPlanner.Styles(store.activeProfile))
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
                if !scope.ready {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let reel, builtFor?.scope == scope {
                    let aspect = reel.options.renderSettings.aspectRatio
                    // Room for the chevrons, the label, the strip and the buttons.
                    let height = max(120, min(geometry.size.height - 150, (geometry.size.width - 60) / max(aspect, 0.1)))
                    RecipeStepPreview(recipe: store.nanoRecipe ?? VideoRecipe(id: "nano-reel", name: "Reel", settings: [:]),
                                      reel: reel, fitting: CGSize(width: height * aspect, height: height))
                        .frame(width: max(240, height * aspect + 60))
                    Text("Preview with the recipe. The file is made when you generate.")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if builtFor?.scope != scope {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("No still for this video", systemImage: "photo")
                    } description: {
                        Text(nano.draft.clips.isEmpty ? "Add a passage in step 3 first."
                             : "The video is not on this Mac. Watch Rough Cut shows the reel moving once it is.")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: source) { await build(source) }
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
            let options = AppStore.nanoReelOptions(wanted.settings, video: video, profile: profile,
                                                   conversational: wanted.conversational, bumpers: wanted.bumpers,
                                                   languages: wanted.languages, transcriptLanguage: transcriptLanguage)
            let headline = AppStore.nanoReelHeadline(wanted.settings, templates: OverlayTemplateStore.list())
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
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceL) {
                    title
                    languages(options)
                    recipe
                }
                .padding(Theme.spaceL)
            }
            Divider()
            NanoMakeBar(video: video, options: options)
                .padding(Theme.spaceL)
        }
    }

    // MARK: Title

    private var overlayKey: OverlayWords.Key? { store.nanoOverlayKey(videoID: video.id) }

    @ViewBuilder
    private var title: some View {
        let nano = store.nano
        let design = overlayKey?.design ?? []
        // An overlay with no words to fill (a static design) shows no typed
        // title; only the headline card would.
        let hasTitle = !design.isEmpty || nano.settings.bool("includeHeadline")
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                Text("Title").font(.headline).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                if let key = overlayKey {
                    if store.overlayWords.running.contains(key) {
                        ProgressView().controlSize(.small)
                        Text("Writing…").font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    } else {
                        Button { writeAnother(key) } label: {
                            Label("Write Another", systemImage: "sparkles").lineLimit(1).fixedSize()
                        }
                        .buttonStyle(.borderlessHover)
                        .help("Let the AI write the title again from the video")
                    }
                }
            }
            if hasTitle {
                TextField(design.first ?? "Title", text: Binding(get: {
                    design.isEmpty ? nano.settings.headline ?? "" : nano.settings.overlayWords.first ?? ""
                }, set: { text in
                    nano.settings.setHeadline(text, overlayDesign: design)
                    store.nanoSettingsChanged()
                    // The words are this video's: remembered for it, so the
                    // next video does not take them and this one gets them back.
                    if let key = overlayKey { OverlayWords.remember(nano.settings.overlayWords, for: key) }
                }))
                .textFieldStyle(.roundedBorder)
                .font(.title3.weight(.semibold))
                .accessibilityLabel("Title")
                Text(design.isEmpty ? "Shown on the reel. Leave it empty for none."
                     : "Written by AI from what is said. The recipe's overlay shows it.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("This recipe shows no title. Change the recipe to add one.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func writeAnother(_ key: OverlayWords.Key) {
        let generation = store.profileGeneration
        let videoID = video.id
        Task {
            guard let words = await store.fillOverlayWords(key) else { return }
            // Another video, recipe or profile meanwhile: the words are not its.
            guard generation == store.profileGeneration, store.nano.videoID == videoID,
                  store.nanoOverlayKey(videoID: videoID) == key else { return }
            store.nanoSet(OverlayTextFill.textsKey, .string(WizardExpressExtras.joinedTexts(words)))
        }
    }

    // MARK: Languages and recipe

    private func languages(_ options: WizardOptions) -> some View {
        let spokenCode = store.runSpokenLanguages(videos: [video]).first
        let spoken = spokenCode.map(DubLanguageChoices.languageName)
        // The video's own language is never dubbed (WizardEngine drops it too).
        let dubs = options.effectiveDubLanguages.filter { code in
            spokenCode.map { ProjectLanguageResolver.languageCode($0).lowercased()
                != ProjectLanguageResolver.languageCode(code).lowercased() } ?? true
        }
        return VStack(alignment: .leading, spacing: Theme.spaceXS) {
            SectionLabel("Languages")
            FlowLayout(spacing: Theme.spaceXS) {
                chip("\(spoken ?? "Original"), original")
                ForEach(dubs, id: \.self) { chip("\(DubLanguageChoices.languageName($0)) dub") }
            }
            if options.muteSource, RecipeDiff.dubOn(store.nano.settings.fields) {
                Text("The recipe mutes the source sound, so there is no speech to dub.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if store.nanoDubsFollowProject {
                Text(dubs.isEmpty ? "The recipe dubs into this project's languages, and it has none."
                     : "The recipe dubs into this project's languages. The title is translated for each dub.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(dubs.isEmpty ? "From the recipe." : "From the recipe. The title is translated for each dub.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func chip(_ text: String) -> some View {
        Label(text, systemImage: "checkmark").font(.callout).lineLimit(1).fixedSize()
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .overlay { Capsule().strokeBorder(Color.accentColor.opacity(0.5)) }
    }

    @ViewBuilder
    private var recipe: some View {
        if let recipe = store.nanoRecipe {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                SectionLabel("From the recipe")
                HStack(spacing: Theme.spaceS) {
                    Text(recipe.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button("Change") { store.nanoGo(.recipe) }
                        .buttonStyle(.borderlessHover).lineLimit(1).fixedSize()
                        .help("Back to step 2 to pick another recipe")
                }
                NanoRecipeRows(rows: store.nanoRecipeRows(recipe.settings, video: video)
                    .filter { $0.label != "Title" && $0.label != "Languages" }, trailingValues: true)
            }
        }
    }
}

/// Generate (⌘↩, split for languages), Watch Rough Cut and Open in
/// Builder, and how the reel being made is getting on.
private struct NanoMakeBar: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let options: WizardOptions

    var body: some View {
        let nano = store.nano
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
                Button("Make the Waiting Reels") { store.nanoStartQueueWhenFree() }.controlSize(.small)
            }
            ReviewedGenerateBar(panel: .nano, videoIDs: [video.id])
            let dubs = options.effectiveDubLanguages
            if dubs.isEmpty, store.nanoDubsFollowProject, !options.muteSource { NoProjectDubLanguagesNotice() }
            let base = store.isWizardRunning ? "Generate Next" : "Generate"
            Group {
                if dubs.isEmpty {
                    Button { store.nanoGenerate() } label: {
                        Text(base).lineLimit(1).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                } else {
                    GenerateLanguagesButton(base: base, controlSize: .large, fullWidth: true,
                                            shortcut: KeyboardShortcut(.return, modifiers: .command),
                                            help: store.isWizardRunning ? "Make this reel in every language after the one being made (⌘↩)"
                                                : "Make the reel in every language (⌘↩)",
                                            videoIDs: [video.id], dubLanguages: dubs) { languages in
                        store.nanoGenerate(languages: languages)
                    }
                }
            }
            .controlSize(.large)
            .disabled(empty || (busy && !store.isWizardRunning))
            .help(empty ? "Add a passage first" : store.isWizardRunning ? "Make this reel after the one being made (⌘↩)" : "Make the reel (⌘↩)")
            HStack(spacing: Theme.spaceS) {
                Button { store.nanoMake(.roughCut) } label: {
                    Text("Watch Rough Cut").lineLimit(1).frame(maxWidth: .infinity)
                }
                .help("A quick plain render to check the framing in motion")
                // Open In (docs/Nano-Open-In-Plan.md): the main part opens the
                // Builder, the menu also sets the reel up in Express or Full.
                SplitActionButton(title: "Open in Builder", icon: "hammer", fullWidth: true,
                                  help: NanoOpenIn.Target.builder.help,
                                  menuHelp: "Open this reel in the Builder, AI Wizard Express or the Full AI Wizard",
                                  menuAccessibilityLabel: "Open In") {
                    Section("Open In") {
                        ForEach(NanoOpenIn.Target.allCases) { target in
                            Button { store.nanoOpenIn(target) } label: {
                                Label(target.title, systemImage: target.systemImage).lineLimit(1).fixedSize()
                            }
                            .help(target.help)
                        }
                    }
                } action: {
                    store.nanoOpenIn(.builder)
                }
            }
            .disabled(empty || busy || store.isWizardRunning)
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
