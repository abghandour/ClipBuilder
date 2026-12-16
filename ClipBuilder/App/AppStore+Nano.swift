import Foundation

/// The Nano tab's actions. See docs/Nano-Wizard-Plan.md.
extension AppStore {
    // MARK: Opening

    func nanoLoadSources() async {
        if nano.generation != profileGeneration { nano.reset(generation: profileGeneration) }
        if nano.settingsProfile != activeProfile.profileName {
            nano.settings = NanoSettings.remembered(profile: activeProfile)
            nano.settingsProfile = activeProfile.profileName
        }
        nanoSyncRecipe()
        guard let database, let projectID = activeProjectID else {
            nano.videos = []
            nano.videoID = nil
            return
        }
        let generation = profileGeneration
        nano.sourcesLoad &+= 1
        let load = nano.sourcesLoad
        nano.isLoadingSources = true
        defer { if nano.sourcesLoad == load { nano.isLoadingSources = false } }
        do {
            let all = try await database.fetchVideos(projectID: projectID)
            guard !Task.isCancelled, generation == profileGeneration, activeProjectID == projectID else { return }
            // Step 1 lists interviews, podcasts, talking heads and videos with
            // no type yet; the rest are counted for the Express line.
            let split = NanoVideoFilter.split(all)
            let listed = split.listed.filter(\.isLocal)
            let states = await transcriptReviewState(videos: listed.map(\.id))
            guard !Task.isCancelled, generation == profileGeneration, activeProjectID == projectID else { return }
            nano.videos = listed
            nano.otherVideos = split.others
            nano.spokenReview = states.mapValues { languages in
                languages.first { !$0.key.isTranslation }?.value ?? .missing
            }
            nano.sourcesError = nil
            if nano.sourcesProjectID != projectID {
                nano.sourcesProjectID = projectID
                nano.step = .video
                let key = NanoSettings.videoKey(profileName: activeProfile.profileName, projectID: projectID)
                let path = UserDefaults.standard.string(forKey: key)
                // Another project: whatever was open belongs to the one left,
                // even when the same video is in both.
                nanoOpen(nano.videos.first { $0.path == path && path != nil }, force: true)
            } else if nano.videoID != nil, nano.video == nil {
                nanoOpen(nil)
            }
            nanoClampStep()
        } catch {
            guard !Task.isCancelled, generation == profileGeneration else { return }
            nano.sourcesError = "Could not load this project's videos: \(error.logged())"
        }
    }

    /// `force` opens it afresh even when it is the open video (another project).
    func nanoOpen(_ video: VideoRecord?, force: Bool = false) {
        guard force || nano.videoID != video?.id else { return }
        // A voice check for the video left would hold Continue until it ends.
        cancelGenerateCheck(panels: [.nano])
        nano.playback.tearDown()
        nano.loadedVideoPath = nil
        nano.playingClip = nil
        nano.videoID = video?.id
        nano.content = .init()
        nano.contentVideoID = nil
        nano.contentError = nil
        nano.draft = NanoDraft()
        nano.draftKey = nil
        nano.clearSelection()
        nano.anchor = 0
        nano.watchingID = nil
        nano.previewClipID = nil
        nano.previewTime = nil
        nano.suggestError = nil
        nano.draftIsNew = false
        // The headline and the overlay's words are this reel's, not the next
        // video's: the overlay goes back to the recipe's own words, and the
        // video's remembered words fill it once its content is read.
        let recipeWords = nanoRecipe?.settings[OverlayTextFill.textsKey]
        if nano.settings.headline != nil || nano.settings.fields[OverlayTextFill.textsKey] != recipeWords {
            nano.settings.headline = nil
            nano.settings.fields[OverlayTextFill.textsKey] = recipeWords
            nanoSettingsChanged()
        }
        if reviewedGenerateOffer?.panel == .nano { reviewedGenerateOffer = nil }
        if let projectID = activeProjectID {
            let key = NanoSettings.videoKey(profileName: activeProfile.profileName, projectID: projectID)
            UserDefaults.standard.setIfChanged(video?.path, forKey: key)
        }
        nanoApplyDefaultRecipe(for: video)
    }

    /// A Talking Head video with no recipe in use, or one not made for Talking
    /// Head videos, takes the newest "Talking head" recipe in the profile. A
    /// Talking head recipe the user chose is left alone.
    private func nanoApplyDefaultRecipe(for video: VideoRecord?) {
        guard video?.type == .talkingHead, nano.settingsProfile == activeProfile.profileName,
              nanoRecipe.map({ !VideoRecipes.pickable($0, type: .talkingHead) }) ?? true,
              let recipe = profileTalkingHeadRecipe else { return }
        nanoApply(recipe)
    }

    /// The open video's transcript, questions, moments and saved reel.
    func nanoLoadContent() async {
        // Until the project's sources are read, `nano.video` is the last project's.
        guard let database, let projectID = activeProjectID, nano.sourcesProjectID == projectID,
              let video = nano.video else { return }
        let generation = profileGeneration
        func current() -> Bool {
            !Task.isCancelled && generation == profileGeneration && activeProjectID == projectID && nano.videoID == video.id
        }
        nano.isLoadingContent = true
        nano.contentError = nil
        defer { if nano.videoID == video.id { nano.isLoadingContent = false } }
        do {
            let key = NanoModel.DraftKey(generation: generation, projectID: projectID, videoID: video.id)
            var seedsWholeClip = false
            if nano.draftKey != key {
                await nano.saveTask?.value
                let clips = try await database.nanoDraft(projectID: projectID, videoID: video.id)
                guard current() else { return }
                nano.draft = NanoDraft(clips: clips ?? [])
                nano.draftKey = key
                nano.draftIsNew = clips == nil
                // A Talking Head video never drafted starts as its whole clip
                // once the steps reach it (Open in Nano lands on step 4); on
                // steps 1 and 2 the recipe, and so the trim, may still change,
                // and step 3 seeds it (`nanoSuggestIfNew`). A reel the user
                // cleared stays empty.
                seedsWholeClip = clips == nil && video.type == .talkingHead && nano.step >= .transcript
            }
            let rows = try await database.fetchTranscripts(videoID: video.id)
            let scenes = try await database.fetchScenes(projectID: projectID, scope: .active, includeExcluded: true)
                .filter { $0.videoID == video.id }
            let speakers = await speakerTurns(videoID: video.id)
            guard current() else { return }
            let people = people
            let content = await Task.detached(priority: .userInitiated) {
                let turns = TranscriptSpeakers.named(speakers.turns, roster: speakers.roster)
                let labels = rows.reduce(into: [Int64: String]()) { labels, row in
                    labels[row.id] = TranscriptSpeakers.label(for: row, turns: turns, roster: speakers.roster, people: people)
                }
                return NanoModel.Content(rows: rows, labels: labels, roster: speakers.roster,
                    transcript: .init(.init(rows: rows, labels: labels, videoID: video.id,
                                            speakerSpans: TranscriptSpeakers.spans(turns: turns, roster: speakers.roster))),
                    questions: TranscriptQASections.sections(scenes: scenes, rows: rows, labels: labels),
                    doubts: TranscriptWordRules.doubts(in: rows))
            }.value
            guard current() else { return }
            nano.content = content
            nano.contentVideoID = video.id
            if seedsWholeClip, nano.draft.clips.isEmpty, nano.draftKey == key, rows.contains(where: { !$0.isTranslation }) {
                let range = TalkingHeadRange.seed(duration: video.duration, rows: rows,
                                                  trimEdges: nano.settings.fields["trimEdges"]?.bool == true)
                nano.draft = NanoDraft(clips: [NanoClip(start: range.lowerBound, end: range.upperBound)])
                nano.draftIsNew = false
                nanoSaveDraft()
            }
            nanoClampStep()
            nanoLoadPicture()
            nanoFillOverlayWords()
        } catch {
            guard current() else { return }
            let reason = error.logged()
            // With the transcript already on screen, an error must not replace it.
            if nano.contentVideoID == video.id { presentError("Could not read \(video.filename) again", error) }
            else { nano.contentError = reason }
        }
    }

    /// Open the recording in the player, unless it already is.
    func nanoLoadPicture() {
        guard let video = nano.video, let path = video.path, nano.loadedVideoPath != path, video.isPresent else { return }
        nano.loadedVideoPath = path
        nano.playback.load(url: video.url, range: 0...max(0.1, video.duration), autoplay: false)
    }

    // MARK: The reel

    /// Change the reel and save it.
    func nanoEdit(_ change: (inout NanoDraft) -> Void) {
        guard nano.draftKey != nil else { return }
        let before = nano.draft.clips
        change(&nano.draft)
        guard nano.draft.clips != before else { return }
        nano.playingClip = nil
        if let id = nano.selectedClipID, nano.draft.number(of: id) == nil { nano.clearSelection() }
        nanoSaveDraft()
    }

    private func nanoSaveDraft() {
        guard let database, let key = nano.draftKey, key.generation == profileGeneration else { return }
        let clips = nano.draft.clips, previous = nano.saveTask
        nano.saveTask = Task {
            await previous?.value
            do { try await database.saveNeoDraft(projectID: key.projectID, videoID: key.videoID, clips: clips) }
            catch { if key.generation == profileGeneration { presentError("Could not save the reel", error) } }
        }
    }

    func nanoAdd(_ range: ClosedRange<Double>, title: String? = nil) {
        let range = TranscriptQATrim.clamped(range, limits: nano.limits)
        let clip = NanoClip(start: range.lowerBound, end: range.upperBound, title: title)
        nano.clearSelection()
        nanoEdit { $0.add(clip) }
        if nano.draft.number(of: clip.id) != nil { nano.selectedClipID = clip.id }
    }

    /// Select a clip and show it in the transcript and on the picture.
    func nanoSelect(_ id: UUID, jumps: Bool = true) {
        guard let clip = nano.draft.clips.first(where: { $0.id == id }) else { return }
        nano.wordRange = nil
        nano.trimRange = nil
        nano.selectedClipID = id
        if jumps { nano.jump += 1 }
        nano.watchingID = nil
        nano.playback.pause()
        nano.playback.seek(to: clip.start)
    }

    /// The words let go: a drag over several is a clip, one word is only selected.
    func nanoCommitWords() {
        if nano.isSpanning {
            nano.isSpanning = false
            guard let range = nano.wordRange else { return }
            if NanoWords.count(in: range, words: nano.words) > 1 {
                nanoAdd(range)
            } else {
                nano.selectedClipID = nil
            }
            nano.watchingID = nil
            nano.playback.seek(to: range.lowerBound)
        } else if let range = nano.trimRange {
            nano.trimRange = nil
            if let id = nano.selectedClipID { nanoEdit { $0.trim(id, to: range) } }
            nano.playback.seek(to: range.lowerBound)
        }
    }

    func nanoMoveEdge(_ edge: TranscriptQATrim.Edge, to word: TranscriptQATrim.Word) {
        let range = TranscriptQATrim.range(nano.markedRange, moving: edge, to: word, words: nano.words, limits: nano.limits)
        if nano.wordRange != nil { nano.wordRange = range }
        else if nano.selectedClipID != nil { nano.trimRange = range }
    }

    /// One word more or less at an end of the selection or the selected clip.
    func nanoStep(_ step: TranscriptQATrim.Step) {
        guard nano.wordRange != nil || nano.selectedClipID != nil,
              let range = TranscriptQATrim.stepped(nano.markedRange, by: step, words: nano.words, limits: nano.limits) else { return }
        if nano.wordRange != nil { nano.wordRange = range }
        else if let id = nano.selectedClipID { nanoEdit { $0.trim(id, to: range) } }
    }

    // MARK: Fixing words and speakers

    /// Replace a word with what was said; nil keeps it as heard.
    func nanoFixWord(_ id: TranscriptWordRules.WordID, to text: String?) {
        guard let database, let video = nano.video, let row = nano.content.rows.first(where: { $0.id == id.rowID }) else { return }
        let tokens = TranscriptWordRules.tokens(row.text)
        guard tokens.indices.contains(id.index) else { return }
        let token = tokens[id.index]
        nano.wordRange = nil
        let generation = profileGeneration
        Task {
            defer { if generation == profileGeneration { nano.contentRevision += 1 } }
            do {
                if let text {
                    let fixes = [id.index: TranscriptWordRules.replacement(for: token, with: text)]
                    // A reviewed language stays reviewed after the user's own fix.
                    let language = TranscriptReview.language(of: row, in: nano.content.rows)
                    try await restampingTranscriptReviews(videoID: video.id, transcriptionKey: row.transcriptionKey,
                                                          languages: [language]) {
                        try await database.updateTranscriptTexts([(row.id, TranscriptWordRules.replacing(text: row.text, fixes: fixes))],
                                                                 fixes: [row.id: fixes])
                    }
                    // A profile switch meanwhile: the video id is another profile's now.
                    guard generation == profileGeneration else { return }
                    await transcriptTextsChanged(videoID: video.id, transcriptionKey: row.transcriptionKey, rowIDs: [row.id])
                } else {
                    try await database.updateTranscriptTexts([], confirming: [row.id: [id.index: token]])
                    guard generation == profileGeneration else { return }
                    transcriptEdited(videoID: video.id)
                }
            } catch {
                guard generation == profileGeneration else { return }
                presentError("Could not fix the word", error)
            }
        }
    }

    /// The rows said without a break by whoever says this one.
    func nanoTurn(around row: TranscriptRow) -> [TranscriptRow] {
        let rows = nano.content.rows.filter { !$0.isTranslation }
        guard let index = rows.firstIndex(where: { $0.id == row.id }) else { return [row] }
        let label = nano.content.labels[row.id]
        var first = index, last = index
        while first > 0, nano.content.labels[rows[first - 1].id] == label { first -= 1 }
        while last + 1 < rows.count, nano.content.labels[rows[last + 1].id] == label { last += 1 }
        return Array(rows[first...last])
    }

    func nanoSetSpeaker(_ speaker: TranscriptRow.SpeakerAttribution, rows: [TranscriptRow]) {
        guard let video = nano.video, !rows.isEmpty else { return }
        let generation = profileGeneration
        Task {
            await setTranscriptSpeaker(rowIDs: rows.map(\.id), videoID: video.id, speaker: speaker)
            guard generation == profileGeneration else { return }
            nano.contentRevision += 1
        }
    }

    // MARK: The look

    func nanoSettingsChanged() {
        guard nano.settingsProfile == activeProfile.profileName else { return }
        nano.settings.remember(profileName: activeProfile.profileName)
    }

    func nanoSet(_ key: String, _ value: JSONSetting) {
        nano.settings.set(key, value)
        nanoSettingsChanged()
    }

    var nanoRecipe: VideoRecipe? { videoRecipe(id: nano.settings.recipeID) }

    func nanoApply(_ recipe: VideoRecipe) {
        cancelGenerateCheck(panels: [.nano])
        nano.settingsBefore = nano.settings
        nano.settings = nano.settings.applying(recipe, profile: activeProfile)
        nanoSettingsChanged()
        nanoFillOverlayWords()
        // The reviewed Generate was for the other recipe.
        if reviewedGenerateOffer?.panel == .nano { reviewedGenerateOffer = nil }
    }

    /// The recipe in use was changed in Recipes since it was applied: its
    /// new version takes over. The open video's overlay words stay, unless
    /// the recipe writes its own or the overlay design changed.
    func nanoSyncRecipe() {
        guard nano.settingsProfile == activeProfile.profileName, let recipe = nanoRecipe,
              recipe.version != nano.settings.recipeVersion else { return }
        // A check for the version before ends with it.
        cancelGenerateCheck(panels: [.nano])
        let before = nano.settings
        var next = before.applying(recipe, profile: activeProfile)
        let ownWords = recipe.settings[OverlayTextFill.textsKey]?.string?.isEmpty == false
        if !ownWords, next.string("fixedOverlayTemplate") == before.string("fixedOverlayTemplate"),
           let words = before.fields[OverlayTextFill.textsKey] {
            next.fields[OverlayTextFill.textsKey] = words
        }
        nano.settings = next
        nanoSettingsChanged()
        nanoFillOverlayWords()
        if reviewedGenerateOffer?.panel == .nano { reviewedGenerateOffer = nil }
    }

    /// The fixed overlay's design and the open video, when the design has
    /// words to fill in.
    func nanoOverlayKey(videoID: Int64?) -> OverlayWords.Key? {
        let settings = nano.settings
        guard let videoID, settings.bool("fixedOverlayEnabled"),
              let template = OverlayTextFill.template(named: settings.string("fixedOverlayTemplate"),
                                                      in: OverlayTemplateStore.list()) else { return nil }
        let design = WizardFixedOverlay.dynamicTexts(in: template.composition)
        return design.isEmpty ? nil
            : .init(profile: activeProfile.profileName, template: template.name, design: design, videoIDs: [videoID])
    }

    /// The headline as the Headline row shows it: the overlay's first text
    /// when its design has words (one value), else the typed headline.
    var nanoHeadline: String? {
        nano.settings.headline(overlayDesign: nanoOverlayKey(videoID: nano.videoID)?.design ?? [])
    }

    /// Fills the overlay's empty or example words for the open video by
    /// itself, so a recipe's title arrives without the Look panel open.
    /// Words the user typed are left alone (`OverlayWords.step`).
    func nanoFillOverlayWords() {
        // Until this project's sources are read, the open video is the last project's.
        guard nano.sourcesProjectID == activeProjectID, let video = nano.video,
              let key = nanoOverlayKey(videoID: video.id) else { return }
        switch OverlayWords.step(texts: nano.settings.overlayWords, key: key, entries: OverlayWords.entries(profile: key.profile)) {
        case .none:
            break
        case .use(let words):
            nanoSet(OverlayTextFill.textsKey, .string(WizardExpressExtras.joinedTexts(words)))
        case .infer:
            guard !overlayWords.failed.contains(key), !overlayWords.running.contains(key) else { return }
            let generation = profileGeneration
            Task {
                guard await fillOverlayWords(key) != nil, generation == profileGeneration,
                      nano.videoID == video.id, nanoOverlayKey(videoID: video.id) == key else { return }
                // Now remembered for this video: the step applies them.
                nanoFillOverlayWords()
            }
        }
    }

    func nanoUndoRecipe() {
        guard let before = nano.settingsBefore else { return }
        nano.settings = before
        nano.settingsBefore = nil
        nanoSettingsChanged()
    }

    /// The recipe's fields take the look on screen, as its next version.
    func nanoUpdateRecipe() {
        guard let current = nanoRecipe else { return }
        let recipe = RecipeDiff.updating(current, rows: nano.settings.changes(from: current), current: nano.settings.fields)
        guard saveVideoRecipe(recipe) else { return }
        nano.settings.recipeVersion = recipe.version
        nanoSettingsChanged()
    }

    /// `languages`: the project's languages as the run was asked for; nil
    /// reads the active project's now. A recipe set to Project's languages
    /// dubs into them.
    func nanoOptions(_ settings: NanoSettings, video: VideoRecord, languages: ProjectLanguages? = nil) -> WizardOptions {
        var options = Self.nanoReelOptions(settings, video: video, profile: activeProfile,
                                           conversational: nanoConversational(video), bumpers: bumpers,
                                           languages: languages ?? projectLanguages,
                                           transcriptLanguage: transcriptFacts[video.id]?.language)
        options.accountBenchmarks = igBenchmarks
        options.localHashtags = OnDevicePolicy.isEnabled(item: "hashtags", config: self.settings.ai)
        return options
    }

    /// Nano reads a conversation's recipe as a podcast.
    func nanoConversational(_ video: VideoRecord) -> Bool {
        video.type == .podcast || video.type == .interview || video.type == .talkingHead || !nano.content.questions.isEmpty
    }

    /// What a Nano reel draws with, from values captured on the main actor:
    /// pure (JSON work), so step 4's preview builds it off the main actor.
    nonisolated static func nanoReelOptions(_ settings: NanoSettings, video: VideoRecord, profile: BrandProfile,
                                            conversational: Bool, bumpers: [BumperAsset],
                                            languages: ProjectLanguages, transcriptLanguage: String?) -> WizardOptions {
        var options = settings.options(profile: profile, conversational: conversational, bumpers: bumpers)
        let transcripts = transcriptLanguage.map { [video.id: $0] } ?? [:]
        options = LanguageTarget.resolvingProjectDubs(options, project: languages,
                                                      spoken: LanguageTarget.runSpokenLanguages(videos: [video], project: languages,
                                                                                                transcriptLanguages: transcripts))
        options.sourceVideoPaths = [video.path ?? ""]
        options.sourcesRestricted = true
        return options
    }

    /// The typed title as `nanoHeadline` reads it, off the main actor (it
    /// reads the overlay templates).
    nonisolated static func nanoReelHeadline(_ settings: NanoSettings, templates: [OverlayTemplate]) -> String? {
        var design: [String] = []
        if settings.bool("fixedOverlayEnabled"),
           let template = OverlayTextFill.template(named: settings.string("fixedOverlayTemplate"), in: templates) {
            design = WizardFixedOverlay.dynamicTexts(in: template.composition)
        }
        return settings.headline(overlayDesign: design)
    }

    // MARK: Making the reel

    /// Generate, Rough Cut or Builder on the reel as it is now. While a
    /// reel renders, Generate lines this one up behind it.
    /// `languages` picks which language versions Generate makes (the split
    /// Generate button's menu); nil makes every language the look asks for.
    /// A queued Generate keeps the choice. `projectLanguages`: the
    /// languages Generate's checks were made with; nil reads them now.
    func nanoMake(_ mode: WizardBatchMode, languages: [LanguageTarget]? = nil, projectLanguages: ProjectLanguages? = nil) {
        guard let projectID = activeProjectID, let video = nano.video, !nano.draft.clips.isEmpty else { return }
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        nano.playback.pause()
        let headline = nanoHeadline
        let request = NanoReelRequest(projectID: projectID, video: video, clips: nano.draft.clips, settings: nano.settings,
            title: NanoPlan.title(clips: nano.draft.clips, words: nano.words, headline: headline), headline: headline,
            targets: languages, projectLanguages: projectLanguages ?? self.projectLanguages)
        if mode == .render, isWizardRunning || nano.running != nil {
            nano.queue.append(request)
            if nano.running == nil { nanoStartQueueWhenFree() }
        } else {
            nanoStart(request, mode: mode)
        }
    }

    /// Roughly what a render and its intermediate files need.
    nonisolated static let nanoMinimumFreeBytes: Int64 = 2_000_000_000

    private func nanoStart(_ request: NanoReelRequest, mode: WizardBatchMode) {
        guard request.projectID == activeProjectID else { return }
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: SettingsStore.dataDirectory.path)[.systemFreeSize]) as? Int64
        if let free, free < Self.nanoMinimumFreeBytes {
            presentError("Not enough room to make the reel: \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) is free. Free up at least 2 GB and try again.")
            return
        }
        var options = nanoOptions(request.settings, video: request.video, languages: request.projectLanguages)
        options.projectID = request.projectID
        if mode == .render { options.voiceOverBedLevel = nil }
        let step1 = options.step1
        let generation = profileGeneration
        generateWizardBatch(projectID: request.projectID, options: options, oneReel: true,
                            cameraFocus: options.formatPreset == "podcast", formatName: options.formatPreset,
                            stopMessage: "Nano: stopped.", failureTitle: "Could not make the reel",
                            gatherTakes: { [try await $0.nanoTake(request, options: step1)] },
                            combine: { _, takes in takes[0] },
                            mode: mode,
                            nano: NanoBatch { [weak self] reels in self?.nanoShow(reels, of: request, generation: generation) },
                            languages: request.targets)
        guard mode == .render, isWizardRunning else { return }
        nano.running = request
        nano.madeReel = false
        let task = wizardTask
        Task {
            await task?.value
            guard generation == profileGeneration else { return }
            nano.running = nil
            // After a failure or Stop the rest waits for the user.
            if nano.madeReel { nanoStartQueueWhenFree() }
        }
    }

    private func nanoShow(_ reels: [GeneratedVideoRecord], of request: NanoReelRequest, generation: Int) {
        guard generation == profileGeneration else { return }
        nano.madeReel = true
        for reel in reels { nano.finishedVideoIDs[reel.id] = request.video.id }
        let ids = Set(reels.map(\.id))
        let isNew = !nano.finished.contains { ids.contains($0.id) }
        nano.finished = reels + nano.finished.filter { !ids.contains($0.id) }
        guard isNew, let reel = reels.first else { return }
        // Show it only when that takes nothing away from the user.
        let idle = activeProjectID == request.projectID && nano.videoID == request.video.id
            && nano.draft.clips == request.clips && nano.settings == request.settings
            && nano.wordRange == nil && nano.trimRange == nil && !nano.playback.isPlaying && nano.watchingID == nil
            && nano.step == .preview
        if idle { nanoWatch(reel.id); nano.readyID = nil } else { nano.readyID = reel.id }
    }

    /// Show a finished reel in step 4, in place of the preview.
    func nanoWatch(_ id: Int64) {
        cancelGenerateCheck(panels: [.nano])
        nano.playingClip = nil
        nano.playback.pause()
        nano.step = .preview
        nano.watchingID = id
        if nano.readyID == id { nano.readyID = nil }
    }

    /// The next reel starts once nothing else is rendering.
    func nanoStartQueueWhenFree() {
        let generation = profileGeneration
        Task {
            while isWizardRunning, generation == profileGeneration { try? await Task.sleep(for: .seconds(1)) }
            guard generation == profileGeneration, nano.running == nil, !isWizardRunning,
                  let index = nano.queue.firstIndex(where: { $0.projectID == activeProjectID }) else { return }
            nanoStart(nano.queue.remove(at: index), mode: .render)
        }
    }
}

// MARK: - Steps (docs/Nano-Steps-Plan.md)

extension AppStore {
    /// What each step needs, as things are now.
    var nanoFacts: NanoStep.Facts {
        let video = nano.video
        let recipe = nanoRecipe
        let offered = recipe.map { recipe in
            !videoRecipesReady || NanoRecipeFilter.offered(videoRecipes, type: video?.type).contains { $0.id == recipe.id }
        } ?? false
        return NanoStep.Facts(
            hasVideo: video != nil,
            typed: NanoVideoFilter.isNanoType(video?.type),
            hasTranscript: video.map { transcriptFacts[$0.id] != nil } ?? false,
            hasRecipe: offered,
            // Until the reel is read, it is not known to be empty.
            hasPassages: nano.draftKey == nil || !nano.draft.clips.isEmpty,
            passagesRead: nano.draftKey != nil)
    }

    /// The finished reel step 4 shows, when it is one of this project's.
    var nanoWatchingReel: GeneratedVideoRecord? {
        guard let id = nano.watchingID else { return nil }
        return nano.finished.first { $0.id == id && $0.projectID == activeProjectID }
    }

    /// The open step falls back when what it needs went away. A finished
    /// reel being watched stays on step 4, whatever video is picked.
    func nanoClampStep() {
        if nano.step == .preview, nanoWatchingReel != nil { return }
        let clamped = NanoStep.clamped(nano.step, nanoFacts)
        guard clamped != nano.step else { return }
        // Leaving step 4: its Generate check ends with it, as on a step change.
        if nano.step == .preview { cancelGenerateCheck(panels: [.nano]) }
        nano.step = clamped
        if clamped != .preview { nano.watchingID = nil }
    }

    /// The recipe in use dubs into the project's languages.
    var nanoDubsFollowProject: Bool {
        let fields = nano.settings.fields
        return RecipeDiff.dubOn(fields) && LanguageTarget.followsProject(fields[WizardPresetBridge.dubLanguagesFromKey]?.string)
    }

    /// The recipe the picked video's reel is made with dubs into these.
    var nanoDubLanguages: [String] {
        guard let video = nano.video else { return [] }
        return nanoOptions(nano.settings, video: video).effectiveDubLanguages
    }

    /// Continue (⌘↩) on steps 1–3.
    func nanoContinue() {
        let facts = nanoFacts
        guard NanoStep.blocker(at: nano.step, facts) == nil else { return }
        switch nano.step {
        case .video:
            if let video = nano.video, nanoRecipe == nil || !facts.hasRecipe,
               let recipe = NanoRecipeFilter.initial(videoRecipes, type: video.type, inUse: nano.settings.recipeID) {
                nanoApply(recipe)
            }
            nanoGo(.recipe)
        case .recipe:
            // A second ⌘↩ while the voices are read does nothing.
            guard let video = nano.video, generateCheckID == nil else { return }
            let recipeID = nano.settings.recipeID
            // Still on this step, video and recipe: Back or another pick meanwhile drops it.
            let stillHere: @MainActor () -> Bool = { [weak self] in
                guard let self else { return false }
                return self.nano.step == .recipe && self.nano.videoID == video.id && self.nano.settings.recipeID == recipeID
            }
            // A dub needs a voice for everyone who speaks (02b-voices).
            checkDubVoices(panel: .nano, videos: [video], dubLanguages: nanoDubLanguages,
                           recipeName: nanoRecipe?.name, stillWanted: stillHere) { [weak self] in
                guard let self, stillHere() else { return }
                self.nanoGo(.transcript)
            }
        case .transcript:
            nanoGo(.preview)
        case .preview:
            break
        }
    }

    /// ⌘[ and Back.
    func nanoBack() {
        cancelGenerateCheck(panels: [.nano])
        if nano.step == .preview, nano.watchingID != nil {
            nano.watchingID = nil
            // Watched with no video (or a reel-less one) picked: back where the steps allow.
            nanoClampStep()
            return
        }
        guard let previous = nano.step.previous else { return }
        nanoGo(previous)
    }

    func nanoGo(_ step: NanoStep) {
        // A voice or review check for the step left behind ends with it.
        cancelGenerateCheck(panels: [.nano])
        nano.playback.pause()
        nano.playingClip = nil
        // Going on to step 4 shows this reel's preview, not a reel watched before.
        if step != .preview || nano.step != .preview { nano.watchingID = nil }
        nano.step = step
        if step == .transcript { nanoSuggestIfNew() }
    }

    /// Another from This Video: the recipe stays, the reel starts again from
    /// the AI's passages, avoiding the ones just used.
    func nanoAnotherFromThisVideo() {
        guard nanoAnotherTargetsWatched else { return }
        let used = nano.draft.clips.map(\.range)
        nano.watchingID = nil
        nano.previewClipID = nil
        nanoGo(.transcript)
        nanoSuggestPassages(avoiding: used)
    }

    /// Another from This Video works on the open video: only when the reel
    /// watched was made from it (or from an unknown one, with a video open).
    var nanoAnotherTargetsWatched: Bool {
        guard let videoID = nano.videoID else { return false }
        guard let id = nano.watchingID, let source = nano.finishedVideoIDs[id] else { return true }
        return source == videoID
    }

    /// New Video: back to step 1; the reel of this video is kept.
    func nanoNewVideo() {
        cancelGenerateCheck(panels: [.nano])
        nano.watchingID = nil
        nanoGo(.video)
    }

    // MARK: Passages

    /// The recipe uses the whole clip (Talking Head): no AI pick.
    var nanoUsesWholeClip: Bool {
        nano.video?.type == .talkingHead
            || nanoRecipe?.matches(kind: VideoRecipes.talkingHeadKind) == true
    }

    private func nanoSuggestJobID(_ videoID: Int64) -> String { "nano-\(videoID)" }

    /// The AI is choosing passages for the open video.
    var nanoIsSuggesting: Bool {
        guard let id = nano.videoID else { return false }
        return jobs.latest(.soundbites, subjectID: nanoSuggestJobID(id))?.status == .running
    }

    /// Step 3 on a reel never saved: the AI's passages, or the whole clip.
    func nanoSuggestIfNew() {
        guard nano.sourcesProjectID == activeProjectID, nano.draftIsNew, nano.draft.clips.isEmpty,
              nano.contentVideoID == nano.videoID,
              !nano.content.rows.isEmpty, !nanoIsSuggesting else { return }
        nano.draftIsNew = false
        nanoSuggestPassages()
    }

    /// Suggest Again: the whole clip for Talking Head, else the AI's
    /// soundbites fitted to the recipe's length, as one Undo step. The AI
    /// call runs as a background job.
    func nanoSuggestPassages(avoiding: [ClosedRange<Double>] = []) {
        guard let video = nano.video, let key = nano.draftKey else { return }
        nano.suggestError = nil
        if nanoUsesWholeClip {
            let range = TalkingHeadRange.seed(duration: video.duration, rows: nano.content.rows,
                                              trimEdges: nano.settings.fields["trimEdges"]?.bool == true)
            nano.clearSelection()
            nanoEdit { $0.replace(with: [NanoClip(start: range.lowerBound, end: range.upperBound)]) }
            return
        }
        let generation = profileGeneration
        let target = nano.settings.targetSeconds
        jobs.start(.soundbites, title: "Pick passages — \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: nanoSuggestJobID(video.id)) { [weak self] log in
            guard let self else { return nil }
            do {
                let outcome = try await self.findSoundbites(in: video, provider: nil, model: nil, log: log)
                guard generation == self.profileGeneration, self.nano.draftKey == key else { return nil }
                let ranges = NanoPassagePick.fit(outcome.value.map { $0.start...$0.end }, target: target, avoiding: avoiding)
                let clips = ranges.map { range in
                    let clamped = TranscriptQATrim.clamped(range, limits: self.nano.limits)
                    return NanoClip(start: clamped.lowerBound, end: clamped.upperBound)
                }
                self.nano.clearSelection()
                self.nanoEdit { $0.replace(with: clips) }
                log("Picked \(clips.count) passage\(clips.count == 1 ? "" : "s")")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if generation == self.profileGeneration, self.nano.videoID == video.id {
                    self.nano.suggestError = error.localizedDescription
                }
                throw error
            }
            return nil
        }
    }

    // MARK: Generate

    /// Step 4's Generate (⌘↩): checks voices and reviews first (the dubbing
    /// alert may skip a language); `languages` is the split button's choice.
    func nanoGenerate(languages: [LanguageTarget]? = nil) {
        guard let video = nano.video, !nano.draft.clips.isEmpty else { return }
        // Read once: a project's languages changed while a prompt holds the
        // run do not reach it; it makes what was checked.
        let checkedLanguages = projectLanguages
        let options = nanoOptions(nano.settings, video: video, languages: checkedLanguages)
        let all = options.effectiveDubLanguages
        let dubs = (languages ?? LanguageTarget.all(for: options)).compactMap(\.dubLanguage)
        let settings = nano.settings
        // Only while step 4 is still open: Generate left for another step neither prompts nor renders.
        let onPreview: @MainActor () -> Bool = { [weak self] in self?.nano.step == .preview }
        generateCheckingTranscripts(panel: .nano, videos: [video], captions: options.addCaptions,
                                    dubLanguages: dubs, recipeName: nanoRecipe?.name, stillWanted: onPreview) { [weak self] skipped in
            guard let self, self.nano.step == .preview else { return }
            // Held by a prompt meanwhile: what was checked is what is made.
            // (The title may be edited; it is not part of the checks.)
            guard self.nano.videoID == video.id, self.nano.settings.recipeID == settings.recipeID,
                  self.nano.settings.recipeVersion == settings.recipeVersion else {
                self.presentNotice("Generate", "The video or its recipe changed since Generate was pressed. Press Generate again.")
                return
            }
            self.nanoMake(.render, languages: UnreviewedTranscriptNotice.targets(requested: languages, allDubs: all,
                                                                                  skipping: skipped),
                          projectLanguages: checkedLanguages)
        }
    }

    /// Open Express from step 1's line.
    func nanoOpenExpress() { wizardMode = .express }

    /// Edit Recipe in Recipes…: the recipe is selected there.
    func nanoEditRecipe(_ recipe: VideoRecipe) {
        requestedRecipeID = recipe.id
        requestedSection = .recipes
    }

    /// New Recipe for <Type> in a recipe picker: Resources › Recipes opens a
    /// new recipe of the type's kind.
    func requestNewRecipe(for type: VideoType) {
        requestedNewRecipeKind = VideoRecipes.kind(for: type)
        requestedSection = .recipes
    }
}
