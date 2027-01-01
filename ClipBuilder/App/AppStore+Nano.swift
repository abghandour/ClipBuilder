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
            nano.awayVideos = []
            nano.otherVideos = []
            nano.actionVideos = []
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
            nano.awayVideos = split.listed.filter { !$0.isLocal }
            nano.otherVideos = split.others
            nano.actionVideos = all.filter { $0.isLocal && $0.type != nil && !NanoVideoFilter.isNanoType($0.type) }
            nano.spokenReview = states.mapValues { languages in
                languages.first { !$0.key.isTranslation }?.value ?? .missing
            }
            nano.sourcesError = nil
            if nano.sourcesProjectID != projectID {
                nano.sourcesProjectID = projectID
                nano.step = .video
                // Languages switched off are the left project's reels'.
                nano.skippedLanguages = [:]
                nano.addedLanguages = [:]
                nano.lipSyncChoices = [:]
                nano.roomSoundChoices = [:]
                nano.deliveryChoices = [:]
                nano.speedChoices = [:]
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
            nano.sourcesError = "Could not load this project's videos: \(String(describing: error))"
        }
    }

    /// `force` opens it afresh even when it is the open video (another project).
    func nanoOpen(_ video: VideoRecord?, force: Bool = false) {
        guard force || nano.videoID != video?.id else { return }
        // A voice check for the video left would hold Continue until it ends.
        cancelGenerateCheck(panels: [.nano])
        // Told when they cannot be saved; unseen, they would block the next video's.
        if !nanoSaveWords() { nano.wordsDraft = nil }
        nano.reelPlayTask?.cancel()
        nano.reelPlayTask = nil
        nano.playback.tearDown()
        // The rough cut, the B-roll sheet and any pending question are the video left's.
        if let left = nano.roughCut?.jobID {
            // Still being made: stopped, since nothing will show it now.
            if jobs.items.first(where: { $0.id == left })?.status == .running { jobs.cancel(left) }
            jobs.dismiss(left)
        }
        nano.roughCut = nil
        nano.roughCutShown = false
        nano.severalShown = false
        nano.severalTopics = []
        nano.brollSheet = nil
        nano.passageChange = nil
        nano.titleProblem = nil
        nano.loadedVideoPath = nil
        nano.videoID = video?.id
        // Another video: the steps after this one are opened again by Continue.
        nano.reached = nano.step
        nano.content = .init()
        nano.contentVideoID = nil
        nano.contentError = nil
        nano.isLoadingContent = false
        nano.contentLoad &+= 1
        nano.forgetPicks()
        nano.draft = NanoDraft()
        nano.draftKey = nil
        nano.clearSelection()
        nano.anchor = 0
        nano.watchingID = nil
        nano.previewClipID = nil
        nano.previewTime = nil
        nano.suggestError = nil
        nano.language = nil
        nano.makeAgain = []
        nano.made = nil
        nano.selectedLineID = nil
        nano.checkProblems = [:]
        nano.translateProblems = [:]
        nano.translateAgain = nil
        nano.customLength = nil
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
            nano.customLength = video.flatMap {
                NanoSettings.rememberedLength(profileName: activeProfile.profileName, projectID: projectID, videoID: $0.id)
            }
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
        nanoApply(recipe, keepsLength: true)
    }

    /// The open video's transcript, questions, moments and saved reel.
    func nanoLoadContent() async {
        // Until the project's sources are read, `nano.video` is the last project's.
        guard let database, let projectID = activeProjectID, nano.sourcesProjectID == projectID,
              let video = nano.video else { return }
        let generation = profileGeneration
        // Only the newest load may say anything: an older one read older words.
        nano.contentLoad &+= 1
        let load = nano.contentLoad
        func current() -> Bool {
            !Task.isCancelled && nano.contentLoad == load
                && generation == profileGeneration && activeProjectID == projectID && nano.videoID == video.id
        }
        nano.isLoadingContent = true
        nano.contentError = nil
        defer { if nano.contentLoad == load { nano.isLoadingContent = false } }
        do {
            let key = NanoModel.DraftKey(generation: generation, projectID: projectID, videoID: video.id)
            var seedsWholeClip = false
            if nano.draftKey != key {
                await nano.saveTask?.value
                let clips = try await database.nanoDraft(projectID: projectID, videoID: video.id)
                let skipped = try await database.nanoSkippedLanguages(projectID: projectID, videoID: video.id)
                guard current() else { return }
                let languages = try await database.nanoReelLanguages(projectID: projectID, videoID: video.id)
                let notes = await Task.detached { [file = NanoPassageCheck.file(database: database.path)] in
                    NanoPassageCheck.load(file)
                }.value
                guard current() else { return }
                await DubSharedWords.bringIn(videoIDs: [video.id], database: database)
                guard current() else { return }
                // Read here and now: a change made while waiting must not be undone.
                nano.lineEdits = DubLineEdits.load(DubLineEdits.file(database: database.path))
                nano.skippedLanguages[video.id] = skipped
                nano.addedLanguages[video.id] = languages.added
                nano.lipSyncChoices[video.id] = languages.lipSync
                nano.roomSoundChoices[video.id] = languages.roomSound
                nano.deliveryChoices[video.id] = languages.delivery
                nano.speedChoices[video.id] = languages.speed
                // The title typed for this video; one typed while it was read wins.
                if nano.settings.headline == nil, let headline = languages.headline {
                    nano.settings.headline = headline
                    nanoSettingsChanged()
                }
                // A check that finished while the file was read knows more.
                nano.passageNotes.merge(notes) { current, _ in current }
                nano.draft = NanoDraft(clips: clips ?? [], edits: languages.edits)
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
                let transcript = TranscriptQATrim.Transcript(
                    .init(rows: rows, labels: labels, videoID: video.id,
                          speakerSpans: TranscriptSpeakers.spans(turns: turns, roster: speakers.roster)),
                    lineWords: TranscriptWordLayout.denseLineWords)
                let translated = TranscriptQATrim.availableTranslationLanguages(rows: rows)
                return NanoModel.Content(rows: rows, labels: labels, roster: speakers.roster, transcript: transcript,
                    questions: TranscriptQASections.sections(scenes: scenes, rows: rows, labels: labels),
                    doubts: TranscriptWordRules.doubts(in: rows),
                    speech: DubClipExtension.Speech(rows),
                    translations: Dictionary(uniqueKeysWithValues: translated.map {
                        ($0, TranscriptQATrim.translations(for: transcript.lines, rows: rows, language: $0))
                    }))
            }.value
            // Read last: a search finishing meanwhile saves more. They only
            // save an AI call: without them all still works.
            let picks = (try? await database.nanoPicks(videoID: video.id)) ?? []
            guard current() else { return }
            nano.content = content
            nano.contentVideoID = video.id
            let transcriptID = NanoPickRules.transcriptID(rows)
            if nano.transcriptID != transcriptID { nano.shownPassages = [:] }
            nano.transcriptID = transcriptID
            nano.savedPicks = picks.filter { $0.transcript == transcriptID }
            if seedsWholeClip, nano.draft.clips.isEmpty, nano.draftKey == key, rows.contains(where: { !$0.isTranslation }) {
                let range = TalkingHeadRange.seed(duration: video.duration, rows: rows,
                                                  trimEdges: nano.settings.fields["trimEdges"]?.bool == true)
                nano.draft = NanoDraft(clips: [NanoClip(start: range.lowerBound, end: range.upperBound)])
                nano.draftIsNew = false
                nanoSaveDraft()
            }
            nanoClampStep()
            nanoCloseMissingLanguage(video)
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
        // Words being typed belong to the passages as they are now.
        guard nanoSaveWords() else { return }
        let before = nano.draft.snapshot
        change(&nano.draft)
        guard nano.draft.snapshot != before else { return }
        if !nano.draft.clips.isEmpty { nano.draftIsNew = false }
        // The passages still to play were the old reel's.
        nano.reelPlayTask?.cancel()
        nano.reelPlayTask = nil
        if nano.selectedClipID != nil, nano.selectedClip == nil { nano.clearSelection() }
        nanoSaveDraft()
    }

    /// Nil until the video's reel is begun: languages picked in step 2 must
    /// not make it look like one the user cleared.
    var nanoClipsToSave: [NanoClip]? { nano.draftIsNew && nano.draft.clips.isEmpty ? nil : nano.draft.clips }

    func nanoSaveDraft() {
        guard let database, let key = nano.draftKey, key.generation == profileGeneration else { return }
        let clips = nanoClipsToSave, previous = nano.saveTask
        let languages = NanoReelLanguages(added: nano.addedLanguages[key.videoID] ?? [], edits: nano.draft.edits,
                                          lipSync: nano.lipSyncChoices[key.videoID], roomSound: nano.roomSoundChoices[key.videoID],
                                          delivery: nano.deliveryChoices[key.videoID], speed: nano.speedChoices[key.videoID],
                                          headline: nano.settings.headline)
        nano.saveTask = Task {
            await previous?.value
            do { try await database.saveNanoReel(projectID: key.projectID, videoID: key.videoID, clips: clips, languages: languages) }
            catch { if key.generation == profileGeneration { presentError("Could not save the reel", error) } }
        }
    }

    func nanoAdd(_ range: ClosedRange<Double>, title: String? = nil) {
        // Passages are added to the original; a dub only moves its own ends.
        guard nano.language == nil else { nanoUseWords(range); return }
        let range = TranscriptQATrim.clamped(range, limits: nano.limits)
        let clip = NanoClip(start: range.lowerBound, end: range.upperBound, title: title)
        nano.clearSelection()
        nanoEdit { $0.add(clip) }
        if nano.draft.number(of: clip.id) != nil { nano.selectedClipID = clip.id }
    }

    /// Select a clip and show it in the transcript and on the picture.
    func nanoSelect(_ id: UUID, jumps: Bool = true) {
        guard let clip = nano.shownClips.first(where: { $0.id == id }) else { return }
        nano.wordRange = nil
        nano.trimRange = nil
        nano.selectedClipID = id
        if jumps { nano.jump += 1 }
        nano.watchingID = nil
        nano.playback.pause()
        nano.playback.seek(to: clip.start)
    }

    /// The reel's length if the selected words were added; nil with no words
    /// selected, a single one (a click to listen), or words already in it.
    var nanoLengthWithSelection: Double? {
        guard nano.language == nil, let range = nano.wordRange, NanoWords.count(in: range, words: nano.words) > 1,
              NanoBRollRules.passage(holding: range, in: nano.draft.clips) == nil else { return nil }
        let added = TranscriptQATrim.clamped(range, limits: nano.limits)
        var draft = nano.draft
        draft.add(NanoClip(start: added.lowerBound, end: added.upperBound))
        return draft.duration
    }

    /// The words let go: a drag over several is a clip, one word is only
    /// selected. A drag over words already in the reel stays a selection
    /// (Remove from Reel, Play).
    func nanoCommitWords() {
        if nano.isSpanning {
            nano.isSpanning = false
            guard let range = nano.wordRange else { return }
            nano.selectedBRollID = nil
            if nano.language != nil || NanoBRollRules.passage(holding: range, in: nano.draft.clips) != nil {
                // Words already in the reel: the strip offers Remove from Reel and Play.
                nano.selectedClipID = nil
            } else if NanoWords.count(in: range, words: nano.words) > 1 {
                nanoAdd(range)
            } else {
                nano.selectedClipID = nil
            }
            nano.watchingID = nil
            nano.playback.seek(to: range.lowerBound)
        } else if let range = nano.trimRange {
            nano.trimRange = nil
            if let id = nano.selectedClipID { nanoTrim(id, to: range) }
            nano.playback.seek(to: range.lowerBound)
        }
    }

    /// A sentence, a turn or a Shift-extended range picked with clicks. It
    /// stays a selection until Add Passage or Return; extending the selected
    /// passage changes that passage, as its handles do.
    func nanoSelectWords(_ range: ClosedRange<Double>, extends: Bool = false) {
        let range = TranscriptQATrim.clamped(range, limits: nano.limits)
        nano.isSpanning = false
        nano.trimRange = nil
        nano.selectedBRollID = nil
        nano.watchingID = nil
        if extends, nano.wordRange == nil, let id = nano.selectedClipID {
            nanoTrim(id, to: range)
        } else {
            nano.selectedClipID = nil
            nano.wordRange = range
        }
        nano.playback.seek(to: range.lowerBound)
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
        else if let id = nano.selectedClipID { nanoTrim(id, to: range) }
    }

    // MARK: B-roll

    /// Put `broll` on the reel (new, or in place of the one with its id).
    func nanoSetBRoll(_ broll: NanoReelBRoll) {
        nanoEdit { $0.setBRoll(broll) }
        nano.reelRange = nil
        nano.selectedBRollID = NanoBRollRules.reel(nano.draft.clips).contains { $0.id == broll.id } ? broll.id : nil
    }

    func nanoRemoveBRoll(_ id: UUID) {
        nanoEdit { $0.removeBRoll(id) }
        if nano.selectedBRollID == id { nano.selectedBRollID = nil }
    }

    /// Remove a passage, or move it `.move(step)` places. With B-roll on
    /// it the user is asked first (`nano.passageChange`); `confirmed` skips that.
    /// Clear in "Your reel": takes every passage out at once (Undo brings them back).
    func nanoClearReel() {
        nano.passageChange = nil
        nano.clearSelection()
        nanoEdit { $0.removeAllPassages() }
    }

    func nanoChangePassage(_ clipID: UUID, _ kind: NanoPassageChange.Kind, confirmed: Bool = false) {
        let touching = NanoBRollRules.touching(clipID, in: nano.draft.clips)
        if !confirmed, !touching.isEmpty, let number = nano.draft.number(of: clipID) {
            nano.passageChange = NanoPassageChange(clipID: clipID, kind: kind, number: number, brolls: touching.map(\.number))
            return
        }
        nano.passageChange = nil
        if touching.contains(where: { $0.broll.id == nano.selectedBRollID }) { nano.selectedBRollID = nil }
        switch kind {
        case .remove:
            if nano.selectedClipID == clipID { nano.selectedClipID = nil }
            nanoEdit { $0.removePassage(clipID) }
        case .move(let step):
            nanoEdit { $0.movePassage(clipID, by: step) }
        }
        nano.reelRange = nil
    }

    /// Words let go in the reel's transcript: inside a B-roll's words that
    /// B-roll is selected (Edit, Change Scene, Remove); otherwise the words
    /// stay selected for Add B-roll.
    func nanoCommitReelWords() {
        nano.reelSpanning = false
        guard let range = nano.reelRange else { return }
        let words = NanoReelTranscript.make(nano.draft.clips, source: nano.content.transcript).words
        if let hit = NanoBRollRules.reel(nano.draft.clips).first(where: {
            let covered = NanoBRollRules.coveredRange($0.range, words: words)
            return covered.lowerBound <= range.lowerBound + 0.01 && range.upperBound <= covered.upperBound + 0.01
        }) {
            nano.reelRange = nil
            nano.selectedBRollID = hit.id
        } else {
            nano.selectedBRollID = nil
        }
        nano.wordRange = nil
        nano.selectedClipID = nil
    }

    /// Play reel words with their own voice: each passage part in turn.
    func nanoPlayReel(_ range: ClosedRange<Double>) {
        nanoPlay(NanoReelClock.pieces(range, in: nano.shownClips).map(\.source))
    }

    /// Parts of the video one after another.
    func nanoPlay(_ parts: [ClosedRange<Double>]) {
        nano.reelPlayTask?.cancel()
        nano.reelPlayTask = nil
        guard let first = parts.first else { return }
        nano.watchingID = nil
        nano.playback.play(from: first.lowerBound, until: first.upperBound, alwaysStop: true)
        let rest = Array(parts.dropFirst())
        guard !rest.isEmpty else { return }
        let playback = nano.playback, id = UUID()
        nano.reelPlayID = id
        nano.reelPlayTask = Task {
            defer { if nano.reelPlayID == id { nano.reelPlayTask = nil } }
            for source in rest {
                // Wait for the part before to stop; go on only if it reached
                // its stop on its own. A pause leaves the stop count alone;
                // another play, an edit or the sheet closing cancels this task.
                let stops = playback.stopCount, generation = playback.playGeneration
                do {
                    try await Task.sleep(for: .milliseconds(150))
                    while playback.isPlaying, playback.playGeneration == generation { try await Task.sleep(for: .milliseconds(50)) }
                } catch { return }
                // Any other play or pause since (a word heard in the
                // transcript, Space) ends the sequence.
                guard !Task.isCancelled, playback.playGeneration == generation, playback.stopCount != stops else { return }
                playback.play(from: source.lowerBound, until: source.upperBound, alwaysStop: true)
            }
            // Until the last one is heard to play.
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    /// Stops reel words playing, the passages still to come included.
    func nanoStopReelPlay() {
        nano.reelPlayTask?.cancel()
        nano.reelPlayTask = nil
        nano.playback.pause()
    }

    /// Take the selected words out of the reel (Remove from Reel).
    func nanoRemoveWords(_ range: ClosedRange<Double>) {
        nano.clearSelection()
        nanoEdit { $0.removeWords(range) }
    }

    /// The footage B-roll can come from: this project's active scenes and
    /// its videos. Kept on the model for the reel column and the sheet.
    func nanoLoadBRollLibrary() async {
        guard let database, let projectID = activeProjectID else { return }
        let generation = profileGeneration
        do {
            let videos = try await database.fetchVideos(projectID: projectID).filter(\.isLocal)
            // Only scenes of the project's shown videos with footage here.
            let shown = Set(videos.map(\.id))
            let scenes = try await database.fetchScenes(projectID: projectID, scope: .active, includeExcluded: true)
                .filter { shown.contains($0.videoID) }
            let library = await NanoBRollLibrary.make(scenes: scenes, videos: videos, people: people)
            guard generation == profileGeneration, activeProjectID == projectID else { return }
            nano.brollLibrary = library
            nano.brollLibraryProjectID = projectID
        } catch {
            if generation == profileGeneration { appendLog(\.wizardLog, ["Nano: could not load B-roll footage: \(String(describing: error))"]) }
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

    /// `keepsLength`: the length set for this video stays; otherwise another
    /// recipe's own length takes over, as its name promises.
    /// Use in Nano, from Recipes: Nano opens where it was left, with this recipe.
    func nanoUse(_ recipe: VideoRecipe) {
        if nano.generation != profileGeneration { nano.reset(generation: profileGeneration) }
        if nano.settingsProfile != activeProfile.profileName {
            nano.settings = NanoSettings.remembered(profile: activeProfile)
            nano.settingsProfile = activeProfile.profileName
        }
        nanoApply(recipe)
        wizardMode = .nano
        selectSection(.wizard)
    }

    func nanoApply(_ recipe: VideoRecipe, keepsLength: Bool = false) {
        cancelGenerateCheck(panels: [.nano])
        if !keepsLength, recipe.id != nano.settings.recipeID, nano.customLength != nil { nanoSetLength(nil) }
        // Another recipe: Continue checks its voices before step 3 opens again.
        if recipe.id != nano.settings.recipeID { nano.reached = nano.step }
        nano.settingsBefore = nano.settings
        nano.settings = nano.settings.applying(recipe, profile: activeProfile)
        nanoSettingsChanged()
        if let video = nano.video { nanoCloseMissingLanguage(video) }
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
        if let video = nano.video { nanoCloseMissingLanguage(video) }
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
                guard await fillOverlayWords(key, direction: PostRules.titleLine(activePostRules)) != nil, generation == profileGeneration,
                      nano.videoID == video.id, nanoOverlayKey(videoID: video.id) == key else { return }
                // Now remembered for this video: the step applies them.
                nanoFillOverlayWords()
                nanoTranslateTitle()
            }
        }
    }

    /// The reel's passages, for words written about what it says rather
    /// than the whole video.
    var nanoPassageRanges: [Int64: [ClosedRange<Double>]] {
        guard let id = nano.videoID, !nano.draft.clips.isEmpty else { return [:] }
        return [id: nano.draft.clips.map(\.range)]
    }

    /// The AI button beside a title field: writes slot `slot` of the
    /// recipe's overlay (or the plain headline when the recipe has no
    /// overlay words) from the reel's passages. Only that slot changes;
    /// `slot` nil writes every slot. One short call (30 s), not an AppJob.
    func nanoWriteTitle(slot: Int?, direction: NanoAIDirection? = nil) {
        guard let video = nano.video, let database else { return }
        let mark = slot ?? -1
        guard nano.writingTitle.isEmpty else { return }
        // Already being written for these words (the recipe's own fill): that
        // run's words arrive; no second call, and no false "nothing usable".
        if let key = nanoOverlayKey(videoID: video.id), overlayWords.running.contains(key) {
            return
        }
        if let direction { nano.titleDirection = direction }
        let mood = nano.titleDirection
        let language = runSpokenLanguages(videos: [video]).first.map(DubLanguageChoices.languageName)
        let generation = profileGeneration
        let ranges = nanoPassageRanges
        nano.writingTitle.insert(mark)
        nano.titleProblem = nil
        nanoLog("Title: writing with AI (\(mood.label)\(language.map { ", in \($0)" } ?? ""))…")
        if let key = nanoOverlayKey(videoID: video.id) {
            let asked = [mood.forTitle, language.map { "Write the words in \($0), the language spoken in the video." },
                         PostRules.titleLine(activePostRules)]
                .compactMap { $0 }.joined(separator: "\n")
            Task {
                // Another profile's state is not this call's to clear.
                defer { if generation == profileGeneration { nano.writingTitle.remove(mark) } }
                guard let words = await fillOverlayWords(key, ranges: ranges, direction: asked.isEmpty ? nil : asked) else {
                    if generation == profileGeneration, nano.videoID == video.id {
                        nano.titleProblem = "The AI wrote nothing usable. Try again, or pick another mood."
                        nanoLog("Title: the AI's reply had no usable words (the call failed, or it left every slot empty or as the example)")
                    }
                    return
                }
                guard generation == profileGeneration, nano.videoID == video.id, nanoOverlayKey(videoID: video.id) == key else { return }
                // The words as they are now: slots typed while the AI wrote stay.
                var next = nano.settings.overlayWords
                while next.count < key.design.count { next.append(key.design[next.count]) }
                for index in key.design.indices where slot == nil || slot == index {
                    if words.indices.contains(index), !words[index].isEmpty { next[index] = words[index] }
                }
                nanoSet(OverlayTextFill.textsKey, .string(WizardExpressExtras.joinedTexts(next)))
                OverlayWords.remember(next, for: key)
                nanoLog("Title: \(next.filter { !$0.isEmpty }.joined(separator: " / "))")
                nanoTranslateTitle()
            }
            return
        }
        let ai = ai
        Task {
            defer { if generation == profileGeneration { nano.writingTitle.remove(mark) } }
            let result: Result<String, Error>
            do {
                guard let footage = try await OverlayWords.footage(videos: [video], ranges: ranges, database: database) else {
                    throw AIError.notConfigured("the passages have no transcript")
                }
                let prompt = NanoTitleWriting.prompt(footage: footage, language: language, direction: mood.forTitle, rules: activePostRules)
                let reply = try await ai.call(prompt: prompt, task: .overlayText, timeout: 45, maximumAttempts: 2,
                                           log: { line in Task { @MainActor in self.nanoLog("Title AI: \(line)") } })
                switch NanoTitleWriting.parse(reply.text) {
                case .success(let title): result = .success(title)
                case .failure(let problem):
                    throw AIError.unusableResponse("\(problem.message): \(String(reply.text.prefix(160)))")
                }
            } catch {
                result = .failure(error)
            }
            guard generation == profileGeneration, nano.videoID == video.id else { return }
            switch result {
            case .success(let title):
                nano.settings.setHeadline(title, overlayDesign: [])
                nanoSettingsChanged()
                nanoSaveDraft()
                nanoLog("Title: \(title)")
                nanoTranslateTitle()
            case .failure(let error):
                nano.titleProblem = "The AI could not write a title: \(String(describing: error))"
                nanoLog("Title: could not write it (\(String(describing: error)))")
            }
        }
    }

    /// Nano's lines in the app log (the Wizard section).
    func nanoLog(_ line: String) {
        appendLog(\.wizardLog, ["Nano: \(line)"])
    }

    // MARK: Title in each dub

    /// The dub languages of the reel as Generate makes it: the video's own
    /// language is never dubbed.
    func nanoDubLanguages(_ options: WizardOptions, video: VideoRecord) -> [String] {
        let spokenCode = runSpokenLanguages(videos: [video]).first
        return options.effectiveDubLanguages.filter { code in
            spokenCode.map { ProjectLanguageResolver.languageCode($0).lowercased()
                != ProjectLanguageResolver.languageCode(code).lowercased() } ?? true
        }
    }

    /// The reel's languages in step 4, and those the user kept on.
    func nanoLanguageTargets(_ options: WizardOptions, video: VideoRecord) -> [LanguageTarget] {
        NanoLanguagePick.all(dubs: nanoDubLanguages(options, video: video))
    }

    func nanoSelectedLanguages(_ options: WizardOptions, video: VideoRecord) -> [LanguageTarget] {
        NanoLanguagePick.selected(nanoLanguageTargets(options, video: video), skipped: nano.skippedLanguages[video.id] ?? [])
    }

    /// Saved with the reel (neo_reels.skipped_languages), after its clips so
    /// a reel saved here for the first time keeps them too.
    func nanoToggleLanguage(_ target: LanguageTarget, video: VideoRecord) {
        let skipped = NanoLanguagePick.toggled(target, in: nano.skippedLanguages[video.id] ?? [])
        nano.skippedLanguages[video.id] = skipped
        guard let database, let key = nano.draftKey, key.videoID == video.id, key.generation == profileGeneration else { return }
        nanoCloseMissingLanguage(video)
        let clips = nanoClipsToSave, previous = nano.saveTask
        nano.saveTask = Task {
            await previous?.value
            do {
                try await database.saveNeoDraft(projectID: key.projectID, videoID: key.videoID, clips: clips)
                try await database.saveNanoSkippedLanguages(projectID: key.projectID, videoID: key.videoID, skipped: skipped)
            } catch {
                if key.generation == profileGeneration { presentError("Could not save the reel's languages", error) }
            }
        }
    }

    /// The title words a dub translates: the plain headline, or each overlay
    /// slot that says something other than the design's example.
    var nanoTitleOriginals: [String] {
        nano.settings.titleOriginals(design: nanoOverlayKey(videoID: nano.videoID)?.design ?? [])
    }

    private var nanoTitleTranslationsFile: URL? {
        database.map { DubOverlayTranslation.file(database: $0.path) }
    }

    func nanoLoadTitleTranslations() {
        guard let file = nanoTitleTranslationsFile else { return }
        var loaded = DubOverlayTranslation.load(file)
        // Words typed and not written yet stay as typed.
        if let pending = nano.pendingTitleTranslations, pending.file == file {
            for entry in pending.entries {
                loaded[DubOverlayTranslation.key(text: entry.original, language: entry.language)] =
                    entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : entry.text
            }
        }
        nano.titleTranslations = loaded
    }

    /// False when the recipe keeps the original words in dubs ("Overlay
    /// words in dubs: Original"): no translations are asked for or shown.
    var nanoTranslatesTitle: Bool {
        var options = WizardOptions()
        options.overlayTextLanguage = nano.settings.fields["overlayTextLanguage"]?.string
        return DubOverlayTranslation.translates(options)
    }

    /// One remembered translation of `original` into `language`, or nil.
    func nanoTitleTranslation(_ original: String, language: String) -> String? {
        nano.titleTranslations[DubOverlayTranslation.key(text: original, language: language)]
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    /// The user's words for `original` in `language`: remembered where the
    /// dub render reads them, so the render uses them as typed.
    /// Emptied, the translation is forgotten (the dub translates again).
    /// Shown at once; written to the file once typing pauses, off the main actor.
    func nanoSetTitleTranslation(_ text: String, original: String, language: String) {
        guard let file = nanoTitleTranslationsFile else { return }
        let key = DubOverlayTranslation.key(text: original, language: language)
        nano.titleTranslations[key] = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        nanoQueueTitleTranslations([DubOverlayTranslation.Entry(original: original, language: language, text: text)],
                                   file: file, after: .milliseconds(400))
    }

    /// Writes pending title translations now. False (with the notice shown)
    /// when they could not be saved: they stay pending.
    func nanoFlushTitleTranslations() -> Bool {
        if let error = nano.flushTitleTranslations() {
            nanoLog("Title translations: could not save (\(String(describing: error)))")
            nano.titleProblem = Self.titleSaveProblem
            return false
        }
        if nano.titleProblem == Self.titleSaveProblem { nano.titleProblem = nil }
        return true
    }

    static let titleSaveProblem = "Could not save the title translations. They are kept and saved again on the next edit or Generate."

    /// Words to write to the title translations file, off the main actor
    /// after `delay`. Pending until written: a reload meanwhile shows them,
    /// and Generate, Translate, a profile switch and quitting write them first.
    private func nanoQueueTitleTranslations(_ new: [DubOverlayTranslation.Entry], file: URL, after delay: Duration) {
        // Another file's words (a profile switched mid-pause) are written first.
        if let pending = nano.pendingTitleTranslations, pending.file != file {
            // Could not be written (logged): never mixed into this file's words.
            if nano.flushTitleTranslations() != nil { nano.pendingTitleTranslations = nil }
        }
        var entries = nano.pendingTitleTranslations?.entries ?? []
        for entry in new {
            nano.titleEdits[DubOverlayTranslation.key(text: entry.original, language: entry.language), default: 0] += 1
            entries.removeAll { $0.original == entry.original && $0.language == entry.language }
            entries.append(entry)
        }
        nano.pendingTitleTranslations = (file, entries)
        nano.titleSaveTask?.cancel()
        let generation = profileGeneration
        nano.titleSaveTask = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, generation == profileGeneration,
                  let pending = nano.pendingTitleTranslations, pending.file == file else { return }
            do {
                try await DubOverlayTranslation.rememberOffMain(pending.entries, file: pending.file)
                // Words queued during the write stay pending for the next one.
                if let now = nano.pendingTitleTranslations, now.file == pending.file, now.entries == pending.entries {
                    nano.pendingTitleTranslations = nil
                }
                if nano.pendingTitleTranslations == nil, nano.titleProblem == Self.titleSaveProblem { nano.titleProblem = nil }
            } catch {
                // Still pending: the next edit, Generate or quitting tries
                // again. A newer save (this one cancelled) reports for itself.
                nanoLog("Title translations: could not save (\(String(describing: error)))")
                if !Task.isCancelled, generation == profileGeneration, nano.pendingTitleTranslations?.file == pending.file {
                    nano.titleProblem = Self.titleSaveProblem
                }
            }
        }
    }

    /// Translates the title into each dub language that has none for these
    /// words yet (`languages` nil: every dub of the reel). Only the texts
    /// without one are asked for, so corrected words stay; `force` asks for
    /// all again. Short calls, one per language; not an AppJob.
    func nanoTranslateTitle(languages: [String]? = nil, force: Bool = false) {
        guard let video = nano.video, let file = nanoTitleTranslationsFile, nanoTranslatesTitle else { return }
        guard nanoFlushTitleTranslations() else { return }
        let originals = nanoTitleOriginals
        guard !DubOverlayTranslation.shownSlots(originals: originals).isEmpty else { return }
        nanoLoadTitleTranslations()
        let wanted = languages ?? nanoDubLanguages(nanoOptions(nano.settings, video: video), video: video)
        let generation = profileGeneration
        let ai = ai
        for language in wanted {
            let slots = force ? DubOverlayTranslation.shownSlots(originals: originals)
                : DubOverlayTranslation.missingSlots(texts: originals, language: language, in: nano.titleTranslations)
            guard !slots.isEmpty else { continue }
            // Still translating the words before these: these follow.
            guard !nano.translatingTitle.contains(language) else {
                nano.retranslateTitle.insert(language)
                continue
            }
            let shown = slots.map { originals[$0] }
            let name = DubLanguageChoices.languageName(language)
            nano.translatingTitle.insert(language)
            nanoLog("Title: translating into \(name)…")
            Task {
                defer {
                    if generation == profileGeneration {
                        nano.translatingTitle.remove(language)
                        if nano.retranslateTitle.remove(language) != nil { nanoTranslateTitle() }
                    }
                }
                do {
                    let reply = try await ai.call(prompt: DubOverlayTranslation.prompt(texts: shown, language: language, whole: originals),
                                                  task: .translate, timeout: 60, maximumAttempts: 2,
                                                  log: { line in Task { @MainActor in self.nanoLog("Translate AI: \(line)") } })
                    guard let translated = DubOverlayTranslation.parse(reply.text, count: shown.count) else {
                        let why = DubOverlayTranslation.problem(reply.text, count: shown.count) ?? "unusable reply"
                        throw AIError.unusableResponse("\(why): \(String(reply.text.prefix(160)))")
                    }
                    guard generation == profileGeneration else { return }
                    // The same words back (a name, a word both languages share) are an answer too.
                    // Saved like typed words (pending until written, flushed
                    // by Generate and quitting); dated now, so a later edit wins.
                    nanoQueueTitleTranslations(
                        DubOverlayTranslation.entries(originals: shown, translations: translated, language: language),
                        file: file, after: .zero)
                    nanoLog("Title in \(name): \(translated.joined(separator: " / "))")
                    if nano.titleProblem?.contains(name) == true { nano.titleProblem = nil }
                } catch is CancellationError {
                    return
                } catch {
                    guard generation == profileGeneration else { return }
                    nano.titleProblem = "Could not translate the title into \(name): \(String(describing: error))"
                    nanoLog("Title: could not translate into \(name) (\(String(describing: error)))")
                }
                nanoLoadTitleTranslations()
            }
        }
    }

    func nanoUndoRecipe() {
        guard let before = nano.settingsBefore else { return }
        nano.settings = before
        nano.settingsBefore = nil
        nanoSettingsChanged()
        if let video = nano.video { nanoCloseMissingLanguage(video) }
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
    /// `added` and `lipSync`: the dub languages added and the lip sync
    /// switches set for the reel; nil reads the open one's. `roomSound`: its
    /// room sound switch, `.some(nil)` for the recipe's; `delivery` and `speed` the same.
    func nanoOptions(_ settings: NanoSettings, video: VideoRecord, languages: ProjectLanguages? = nil,
                     added: [String]? = nil, lipSync: [String: Bool]? = nil, roomSound: Bool?? = nil,
                     delivery: DubDeliveryChoice?? = nil, speed: Double?? = nil) -> WizardOptions {
        var options = Self.nanoReelOptions(settings, video: video, profile: activeProfile,
                                           conversational: nanoConversational(video), bumpers: bumpers,
                                           languages: languages ?? projectLanguages,
                                           transcriptLanguage: transcriptFacts[video.id]?.language,
                                           added: added ?? nano.addedLanguages[video.id] ?? [],
                                           lipSync: lipSync ?? nano.lipSyncChoices[video.id] ?? [:])
        if let choice = roomSound ?? nano.roomSoundChoices[video.id] { options.dubRoomSound = choice }
        if options.effectiveDubLanguages.isEmpty || options.dubRoomSound == false { options.dubRoomSound = nil }
        let said = delivery ?? nano.deliveryChoices[video.id], dubs = !options.effectiveDubLanguages.isEmpty
        options.dubContext = dubs && said?.context ?? options.dubContext == true ? true : nil
        options.dubExpressive = dubs && said?.expressive ?? options.dubExpressive == true ? true : nil
        if let choice = speed ?? nano.speedChoices[video.id] { options.reelSpeed = choice }
        options.reelSpeed = ReelSpeed.valid(options.reelSpeed)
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
                                            languages: ProjectLanguages, transcriptLanguage: String?,
                                            added: [String] = [], lipSync choices: [String: Bool] = [:]) -> WizardOptions {
        var options = settings.options(profile: profile, conversational: conversational, bumpers: bumpers)
        let transcripts = transcriptLanguage.map { [video.id: $0] } ?? [:]
        let spoken = LanguageTarget.runSpokenLanguages(videos: [video], project: languages, transcriptLanguages: transcripts)
        let lipSync = options.lipSync
        options = LanguageTarget.resolvingProjectDubs(options, project: languages, spoken: spoken)
        options = NanoLanguagePick.adding(added, to: options, spoken: spoken)
        // Off only because the recipe's own dubs fell away; an added one is synced as they would be.
        if !options.effectiveDubLanguages.isEmpty { options.lipSync = lipSync }
        options = NanoLanguagePick.syncing(choices, options)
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
    /// What a rough cut of the reel now would be made from.
    var nanoRoughCutKey: NanoRoughCut.Key? {
        guard let projectID = activeProjectID, let video = nano.video, !nano.shownClips.isEmpty else { return nil }
        // Of the language open in step 4: its cut, heard in the original voice.
        return NanoRoughCut.Key(projectID: projectID, videoID: video.id, clips: nano.shownClips,
                                settings: nano.settings.withoutTitle)
    }

    /// The rough cut's job, while it is the reel's current one.
    var nanoRoughCutJob: AppJob? {
        guard let cut = nano.roughCut, cut.key == nanoRoughCutKey else { return nil }
        return jobs.items.first { $0.id == cut.jobID }
    }

    /// The rendered rough cut of the reel as it is now, if there is one.
    var nanoRoughCutURL: URL? {
        guard let job = nanoRoughCutJob, job.status == .done, case .roughCut(let review)? = job.result else { return nil }
        return review.cuts.first?.url
    }

    /// Step 4's Play: show the rough cut, rendering it first when the reel
    /// changed since the last one (a job with Stop; no sheet opens).
    /// The rough-cut request a finished job's review came from, if any.
    static func roughCutRequestID(_ job: AppJob?) -> UUID? {
        if case .roughCut(let review)? = job?.result { return review.requestID }
        return nil
    }

    /// True when a rough cut is ready or on its way (Play then waits for it).
    @discardableResult func nanoPlayRoughCut() -> Bool {
        guard let key = nanoRoughCutKey, let projectID = activeProjectID else { return false }
        if let job = nanoRoughCutJob, job.status == .running || job.status == .done && nanoRoughCutURL != nil {
            nano.roughCutShown = true
            return true
        }
        let superseded = nano.roughCut?.jobID
        let before = Set(jobs.items.map(\.id))
        nanoMake(.inlineRoughCut)
        guard let job = jobs.items.last(where: { $0.kind == .roughCut && $0.projectID == projectID && !before.contains($0.id) })
        else { return false }
        // The rough cut of an older reel is never shown again: once its
        // replacement is under way, its job, request and folder go.
        if let superseded {
            if let request = Self.roughCutRequestID(jobs.items.first { $0.id == superseded }) { roughCutRequests[request] = nil }
            jobs.dismiss(superseded)
        }
        nano.roughCut = NanoRoughCut(key: key, jobID: job.id)
        nano.roughCutShown = true
        return true
    }

    func nanoMake(_ mode: WizardBatchMode, languages: [LanguageTarget]? = nil, projectLanguages: ProjectLanguages? = nil) {
        guard let projectID = activeProjectID, let video = nano.video, !nano.draft.clips.isEmpty, nanoSaveWords() else { return }
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        // A render with translated titles reads them from their file: never
        // made from words that could not be saved there. Other runs go on.
        // Which words a render translates is the engine's to work out
        // (headline, overlay slots, inferred words): any unsaved one stops it,
        // with the reason, rather than a render with older words.
        if !nanoFlushTitleTranslations(), mode == .render, nanoTranslatesTitle {
            presentError(Self.titleSaveProblem)
            return
        }
        nano.reelPlayTask?.cancel()
        nano.reelPlayTask = nil
        nano.playback.pause()
        let headline = nanoHeadline
        nano.brollSheet = nil
        // A dub's passages are worked out from the transcript's words: until
        // they are read, what the user checked is not known.
        guard nanoContentIsRead(video, title: "Nano") else { return }
        let added = nano.addedLanguages[video.id] ?? []
        let dubs = nanoDubLanguages(nanoOptions(nano.settings, video: video, languages: projectLanguages), video: video)
        let passages = Dictionary(dubs.map { (NanoModel.languageKey($0), nano.reading($0).clips) }, uniquingKeysWith: { first, _ in first })
        // The Builder takes one version: the one open in step 4.
        var languages = languages
        if mode == .openInEditor, languages == nil {
            let picked = nanoSelectedLanguages(nanoOptions(nano.settings, video: video), video: video)
            languages = (picked.first { $0.dubLanguage == nano.language } ?? picked.first).map { [$0] }
        }
        if mode == .render || mode == .openInEditor, let empty = (languages ?? dubs.map { .dub($0) }).first(where: { passages[NanoLanguagePick.key($0)]?.isEmpty == true }) {
            presentNotice(mode == .render ? "Generate" : "Open In", Self.noPassagesLeft(empty))
            return
        }
        let request = NanoReelRequest(projectID: projectID, video: video,
            clips: mode == .inlineRoughCut ? nano.shownClips : nano.draft.clips, settings: nano.settings,
            title: NanoPlan.title(clips: nano.draft.clips, words: nano.words, headline: headline), headline: headline,
            targets: languages, projectLanguages: projectLanguages ?? self.projectLanguages,
            addedLanguages: added, lipSync: nano.lipSyncChoices[video.id] ?? [:], roomSound: nano.roomSoundChoices[video.id],
            delivery: nano.deliveryChoices[video.id], speed: nano.speedChoices[video.id],
            // A rough cut is of the passages shown, whatever their language.
            passages: mode == .inlineRoughCut ? nil : passages)
        // Ticked once more for this one only.
        if mode == .render { nano.makeAgain = [] }
        if mode == .render, isWizardRunning || nano.running != nil || nanoQueueIsWaiting {
            nanoEnqueue(request)
        } else {
            nanoStart(request, mode: mode)
        }
    }

    /// Roughly what a render and its intermediate files need.
    nonisolated static let nanoMinimumFreeBytes: Int64 = 2_000_000_000

    private func nanoStart(_ request: NanoReelRequest, mode: WizardBatchMode) {
        guard request.projectID == activeProjectID else { return }
        // A reel from the queue starts by itself, maybe in the middle of a word.
        if mode == .render, !nanoFlushTitleTranslations(),
           DubOverlayTranslation.translates(nanoOptions(request.settings, video: request.video, languages: request.projectLanguages,
                                                        added: request.addedLanguages, lipSync: request.lipSync)) {
            presentError(Self.titleSaveProblem)
            return
        }
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: SettingsStore.dataDirectory.path)[.systemFreeSize]) as? Int64
        if let free, free < Self.nanoMinimumFreeBytes {
            presentError("Not enough room to make the reel: \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) is free. Free up at least 2 GB and try again.")
            return
        }
        var options = nanoOptions(request.settings, video: request.video, languages: request.projectLanguages,
                                  added: request.addedLanguages, lipSync: request.lipSync, roomSound: .some(request.roomSound),
                                  delivery: .some(request.delivery), speed: .some(request.speed))
        options.projectID = request.projectID
        if mode == .openInEditor, let target = request.targets?.first { options = NanoLanguagePick.only(target, options) }
        if mode == .render { options.voiceOverBedLevel = nil }
        // B-roll the user placed always renders; no planner adds any.
        if request.clips.contains(where: { !($0.brollCuts ?? []).isEmpty }) { options.placedBRoll = true }
        let step1 = options.step1
        let generation = profileGeneration
        let made = mode == .render ? nanoMadeSnapshot(request, options: options) : nil
        let name = (request.headline ?? request.settings.headline)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        PaidLedger.$label.withValue(name.isEmpty ? (request.video.filename as NSString).deletingPathExtension : name) {
        generateWizardBatch(projectID: request.projectID, options: options, oneReel: true,
                            cameraFocus: options.formatPreset == "podcast", formatName: options.formatPreset,
                            stopMessage: "Nano: stopped.", failureTitle: "Could not make the reel",
                            gatherTakes: { [try await $0.nanoTake(request, options: step1)] },
                            combine: { _, takes in takes[0] },
                            mode: mode,
                            nano: NanoBatch { [weak self] reels in
                                self?.nanoShow(reels, of: request, generation: generation)
                                if let made { Task { await self?.nanoRememberMade(reels, made) } }
                            },
                            languages: request.targets)
        }
        guard mode == .render, isWizardRunning else { return }
        nano.running = request
        nano.madeReel = false
        let task = wizardTask
        Task {
            await task?.value
            guard generation == profileGeneration else { return }
            // Words translated and voices made on the way, also before a Stop.
            nanoReadDubsAgain(videoID: request.video.id)
            // After a failure or Stop the project's rest waits for the user,
            // even when a language or the reel itself was already written.
            if !nano.madeReel || task?.isCancelled == true { nano.queue = NanoReelQueue.holding(nano.queue, projectID: request.projectID, true) }
            nano.running = nil
        }
    }

    private func nanoShow(_ reels: [GeneratedVideoRecord], of request: NanoReelRequest, generation: Int) {
        guard generation == profileGeneration else { return }
        nano.madeReel = true
        for reel in reels {
            nano.finishedVideoIDs[reel.id] = request.video.id
            nano.finishedRequests[reel.id] = request
        }
        let ids = Set(reels.map(\.id))
        let isNew = !nano.finished.contains { ids.contains($0.id) }
        nano.finished = reels + nano.finished.filter { !ids.contains($0.id) }
        guard isNew, let reel = reels.first else { return }
        // Made again from the reel being watched: it takes that one's place.
        if let retried = request.retryOf, let watched = nanoWatchingReel,
           watched.id == retried || watched.languageGroupID != nil
            && watched.languageGroupID == nano.finished.first(where: { $0.id == retried })?.languageGroupID {
            nanoWatch(reel.id)
            return
        }
        // Show it only when that takes nothing away from the user.
        let idle = activeProjectID == request.projectID && nano.videoID == request.video.id
            && nano.draft.clips == request.clips
            && (request.passages ?? [:]).allSatisfy { key, clips in
                (request.targets ?? []).first { NanoLanguagePick.key($0) == key }.map { nano.reading($0.dubLanguage).clips == clips } ?? true
            }
            && nano.settings == request.settings
            && nano.wordRange == nil && nano.trimRange == nil && !nano.playback.isPlaying && nano.watchingID == nil
            && nano.step == .preview && !holdsGenerate(.nano)
        if idle { nanoWatch(reel.id); nano.readyID = nil } else { nano.readyID = reel.id }
    }

    /// Whether Try Again can make this reel once more: it was made here, since the app opened.
    func nanoCanRetryLipSync(_ reel: GeneratedVideoRecord) -> Bool {
        nano.finishedRequests[reel.id]?.projectID == activeProjectID && reel.language != nil
    }

    /// The same for a reel that came out without its music, captions…, the original included.
    func nanoCanMakeAgain(_ reel: GeneratedVideoRecord) -> Bool {
        nano.finishedRequests[reel.id]?.projectID == activeProjectID
    }

    /// Whether that is under way or waiting its turn. One left waiting after
    /// a Stop or a failure is not: nothing starts it but Try Again.
    func nanoIsRetryingLipSync(_ reel: GeneratedVideoRecord) -> Bool {
        NanoReelQueue.isRetrying(reel.id, running: nano.running, queue: nano.queue)
    }

    /// A rough cut or another job holds the project: a reel cannot start and does not queue behind it.
    var nanoRetryIsBlocked: Bool {
        !isWizardRunning && nano.running == nil && !nanoQueueIsWaiting
            && (isTalkingHeadRunning || isWizardBatchJobRunning(projectID: activeProjectID))
    }

    /// Makes one language of a finished reel again, as a new reel, from what
    /// it was made from. Clips that were lip-synced are on disk and are
    /// reused; only the ones that failed go to Sync Labs.
    func nanoRetryLipSync(_ reel: GeneratedVideoRecord) {
        guard nanoCanRetryLipSync(reel), let language = reel.language else { return }
        nanoMakeAgain(reel, as: .dub(language))
    }

    /// Makes one version of a finished reel again, as a new reel.
    func nanoMakeAgain(_ reel: GeneratedVideoRecord, as target: LanguageTarget? = nil) {
        guard nanoCanMakeAgain(reel), !nanoIsRetryingLipSync(reel), !nanoRetryIsBlocked,
              var request = nano.finishedRequests[reel.id] else { return }
        // The original of several languages names its language too: the timeline says which is a dub.
        let isDub = AISettingsJSON.decode(TimelineDocument.self, reel.timelineJSON)?.dub?.enabled == true
        let target = target ?? (isDub ? reel.language.map { .dub($0) } : nil) ?? .native
        guard request.video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        // As in `nanoMake`: never made from title words that are not saved.
        if !nanoFlushTitleTranslations() {
            presentError(Self.titleSaveProblem)
            return
        }
        nano.queue.removeAll { $0.retryOf == reel.id }
        request.id = UUID()
        request.targets = [target]
        request.retryOf = reel.id
        if isWizardRunning || nano.running != nil || nanoQueueIsWaiting {
            nanoEnqueue(request)
        } else {
            nanoStart(request, mode: .render)
        }
    }

    /// Show a finished reel in step 4, in place of the preview.
    func nanoWatch(_ id: Int64) {
        guard nanoSaveWords() else { return }
        cancelGenerateCheck(panels: [.nano])
        nanoStopReelPlay()
        nano.step = .preview
        nano.watchingID = id
        let group = nano.finished.first { $0.id == id }?.languageGroupID
        if nano.readyID == id || group != nil && nano.finished.first(where: { $0.id == nano.readyID })?.languageGroupID == group {
            nano.readyID = nil
        }
    }

    /// Starts the waiting reels that are not held, each once nothing else is
    /// rendering and its project is open. A rough cut or another job of the
    /// project counts: a reel started during one would be dropped.
    private func nanoRunQueue() {
        guard nano.queueTask == nil else { return }
        let generation = profileGeneration
        nano.queueTask = Task {
            // A switch of profile empties the queue, cancels this and may have a new one.
            while generation == profileGeneration, !Task.isCancelled {
                guard nano.queue.contains(where: { !$0.held }) else {
                    nano.queueTask = nil
                    return
                }
                if nano.running == nil, !isWizardRunning, !isTalkingHeadRunning,
                   !isWizardBatchJobRunning(projectID: activeProjectID),
                   let index = NanoReelQueue.next(nano.queue, projectID: activeProjectID) {
                    let request = nano.queue.remove(at: index)
                    nanoStart(request, mode: .render)
                    if nano.running?.id != request.id {
                        // Refused, and the user was told why: the project's reels stay, for them to start.
                        nano.queue.insert(request, at: min(index, nano.queue.count))
                        nano.queue = NanoReelQueue.holding(nano.queue, projectID: request.projectID, true)
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Lines a reel up behind the work under way.
    func nanoEnqueue(_ request: NanoReelRequest) {
        nano.queue.append(request)
        nanoRunQueue()
    }

    /// "Make the Waiting Reels": lets go of the project's held ones.
    func nanoResumeQueue() {
        nano.queue = NanoReelQueue.holding(nano.queue, projectID: activeProjectID, false)
        nanoRunQueue()
    }

    /// The project's waiting reels start by themselves once other work ends.
    var nanoQueueIsWaiting: Bool { NanoReelQueue.isWaiting(nano.queue, projectID: activeProjectID) }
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
        // The words being typed go out of sight: saved, or told why not.
        if nano.step == .transcript, !nanoSaveWords() { nano.wordsDraft = nil }
        nano.step = clamped
        if clamped != .preview { nano.watchingID = nil }
    }

    /// The recipe in use dubs into the project's languages.
    var nanoDubsFollowProject: Bool {
        let fields = nano.settings.fields
        return RecipeDiff.dubOn(fields) && LanguageTarget.followsProject(fields[WizardPresetBridge.dubLanguagesFromKey]?.string)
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
            // Languages and their voices are step 3's; Generate checks the voices.
            nanoGo(.transcript)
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

    /// False when it could not leave.
    @discardableResult
    func nanoGo(_ step: NanoStep) -> Bool {
        // Words still being typed count, as in any field left. The step stays
        // open when they cannot be saved.
        guard nanoSaveWords() else { return false }
        // A voice or review check for the step left behind ends with it.
        cancelGenerateCheck(panels: [.nano])
        nanoStopReelPlay()
        // Going on to step 4 shows this reel's preview, not a reel watched before.
        if step != .preview || nano.step != .preview { nano.watchingID = nil }
        nano.step = step
        if let video = nano.video { nanoCloseMissingLanguage(video) }
        if step == .transcript { nanoSuggestIfNew() }
        return true
    }

    /// Another from This Video: the recipe stays, the reel starts again from
    /// the AI's passages, avoiding the ones just used.
    func nanoAnotherFromThisVideo() {
        guard nanoAnotherTargetsWatched, nanoSaveWords() else { return }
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
        guard nanoSaveWords() else { return }
        cancelGenerateCheck(panels: [.nano])
        nano.watchingID = nil
        nanoGo(.video)
    }

    // MARK: Passages

    /// The reel is the whole clip (Talking Head): no AI pick.
    var nanoUsesWholeClip: Bool {
        NanoRecipeFilter.usesWholeClip(type: nano.video?.type, recipe: nanoRecipe)
    }

    private func nanoSuggestJobID(_ videoID: Int64) -> String { "nano-\(videoID)" }

    /// The AI is choosing passages for the open video.
    var nanoIsSuggesting: Bool {
        guard let id = nano.videoID else { return false }
        return jobs.latest(.soundbites, subjectID: nanoSuggestJobID(id))?.status == .running
    }

    /// Step 3 on a reel never saved: a Talking Head video starts on the
    /// whole clip (no AI). Other videos start empty: the user drags
    /// passages or presses Suggest Passages (user rule 2026-12-16).
    func nanoSuggestIfNew() {
        guard nanoUsesWholeClip, nano.sourcesProjectID == activeProjectID, nano.draftIsNew, nano.draft.clips.isEmpty,
              nano.contentVideoID == nano.videoID,
              !nano.content.rows.isEmpty, !nanoIsSuggesting else { return }
        nano.draftIsNew = false
        nanoSuggestPassages()
    }

    /// The length the open video's reel aims for, in place of the recipe's
    /// (nil: the recipe's again). The recipe is not changed, and no AI runs:
    /// Suggest Passages uses it at its next press.
    func nanoSetLength(_ seconds: Double?) {
        guard let projectID = activeProjectID, nano.sourcesProjectID == projectID, let videoID = nano.videoID else { return }
        nano.customLength = seconds.map { min(NanoPassagePick.lengthLimits.upperBound, max(NanoPassagePick.lengthLimits.lowerBound, $0.rounded())) }
        NanoSettings.rememberLength(nano.customLength, profileName: activeProfile.profileName,
                                    projectID: projectID, videoID: videoID)
    }

    /// The whole clip for Talking Head, else passages of the chosen mood
    /// fitted to the video's or recipe's length, as one Undo step. Passages
    /// the AI found before are used at once; the AI is asked, as a background
    /// job, for a mood or length it has not looked for, for a typed prompt, or
    /// with `askAI` (Find More), which adds to what is found and leaves a reel
    /// that has passages alone. Suggest Again goes round what is found.
    func nanoSuggestPassages(avoiding: [ClosedRange<Double>] = [], direction: NanoAIDirection? = nil, askAI: Bool = false) {
        let before = nano.passageDirection
        if let direction { nano.passageDirection = direction }
        let chosen = nano.passageDirection, asked = chosen.forPassages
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
        let target = nano.targetSeconds, length = NanoPickRules.target(target)
        let inReel = nano.draft.clips.map(\.range)
        // The same mood pressed again asks for something other than what the
        // reel holds; another mood starts with its own best.
        let again = !avoiding.isEmpty || askAI || (!inReel.isEmpty && chosen == before)
        let another = !avoiding.isEmpty, onlyFinds = askAI && !inReel.isEmpty
        var avoiding = !again ? [] : avoiding.isEmpty ? inReel : avoiding
        let mood = chosen.savedMood
        if let mood {
            let shown = nano.shownPassages[mood] ?? []
            if let saved = nanoSavedPicks(mood), !saved.passages.isEmpty {
                if !askAI {
                    if !again, let ranges = NanoPickRules.best(saved, target: length) {
                        nanoShowPassages(ranges, mood: mood, shown: ranges)
                        return
                    }
                    if again, let next = NanoPickRules.again(saved, target: length, inReel: avoiding, shown: shown) {
                        nanoShowPassages(next.ranges, mood: mood, shown: next.shown)
                        return
                    }
                    // Every passage found is in the reel: the list under it
                    // says so, beside Find More.
                    if again, !another { return }
                }
                avoiding += saved.ranges
            }
            if again { avoiding += shown }
        }
        jobs.start(.soundbites, title: "Pick passages — \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: nanoSuggestJobID(video.id)) { [weak self] log in
            guard let self else { return nil }
            do {
                if let target { log("Aiming for \(Int(target.rounded())) s") }
                if asked != nil { log("Looking for: \(chosen.label)") }
                let database = self.database
                let transcript = await self.nanoTranscriptID(video.id, in: database)
                let outcome = try await self.findSoundbites(in: video, provider: nil, model: nil, direction: asked,
                                                                  target: target, avoiding: avoiding, log: log)
                var added: Int?
                if let mood {
                    added = await self.nanoSavePicks([mood: outcome.value], video: video, target: length, transcript: transcript,
                                                     in: database, generation: generation)
                }
                guard generation == self.profileGeneration, self.nano.draftKey == key else { return nil }
                if onlyFinds, let mood {
                    if added == nil { self.nano.suggestError = "What the AI found could not be kept." }
                    else if added == 0 { self.nano.suggestError = "The AI found no others for \(mood.label)." }
                    log("Found \(added ?? 0) more")
                    return nil
                }
                let ranges = NanoPassagePick.fit(outcome.value.map { $0.start...$0.end }, target: target, avoiding: avoiding)
                let shown = again ? mood.flatMap { self.nano.shownPassages[$0] } ?? [] : []
                self.nanoShowPassages(ranges, mood: mood, shown: shown + ranges)
                log("Picked \(ranges.count) passage\(ranges.count == 1 ? "" : "s")")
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

    /// `shown`: what counts as shown for the mood from now on.
    private func nanoShowPassages(_ ranges: [ClosedRange<Double>], mood: NanoMood?, shown: [ClosedRange<Double>]) {
        let clips = ranges.map { range in
            let clamped = TranscriptQATrim.clamped(range, limits: nano.limits)
            return NanoClip(start: clamped.lowerBound, end: clamped.upperBound)
        }
        nano.clearSelection()
        nanoEdit { $0.replace(with: clips) }
        if let mood { nano.shownPassages[mood] = shown }
    }

    // MARK: Saved passages (docs/Nano-Saved-Moods-Plan.md)

    /// What is saved for the mood at about the open reel's length.
    func nanoSavedPicks(_ mood: NanoMood) -> NanoSavedPicks? {
        guard let transcript = nano.transcriptID else { return nil }
        return NanoPickRules.saved(nano.savedPicks, mood: mood, transcript: transcript, target: NanoPickRules.target(nano.targetSeconds))
    }

    /// The chosen mood's passages found and not in the reel, for the list
    /// under it; nil with nothing found, a typed prompt or a whole-clip reel.
    var nanoFoundPassages: (mood: NanoMood, total: Int, others: [ClosedRange<Double>])? {
        guard !nanoUsesWholeClip, let mood = nano.passageDirection.savedMood,
              let saved = nanoSavedPicks(mood), !saved.passages.isEmpty else { return nil }
        return (mood, saved.passages.count, NanoPickRules.others(saved, inReel: nano.draft.clips.map(\.range)))
    }

    /// Passages ready per mood, for the menu; a mood never looked for is missing.
    var nanoPickCounts: [NanoMood: Int] {
        NanoMood.allCases.reduce(into: [:]) { $0[$1] = nanoSavedPicks($1)?.passages.count }
    }

    private func nanoAllMoodsJobID(_ videoID: Int64) -> String { "nano-all-\(videoID)" }

    /// Find All Moods is running for the open video.
    var nanoIsFindingAllMoods: Bool {
        guard let id = nano.videoID else { return false }
        return jobs.latest(.soundbites, subjectID: nanoAllMoodsJobID(id))?.status == .running
    }

    /// Finds passages for every mood in one AI call and saves them. The reel
    /// stays as it is: picking a mood then takes its passages at once.
    func nanoFindAllMoods() {
        guard let video = nano.video, nano.draftKey != nil, !nanoUsesWholeClip else { return }
        let generation = profileGeneration, target = nano.targetSeconds
        jobs.start(.soundbites, title: "Find all moods — \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: nanoAllMoodsJobID(video.id)) { [weak self] log in
            guard let self, let database = self.database else { return nil }
            let transcript = await self.nanoTranscriptID(video.id, in: database)
            let rows = try await database.fetchTranscripts(videoID: video.id).filter { !$0.isTranslation }
            guard !rows.isEmpty else {
                throw AIError.notConfigured("\(video.filename) has no transcript yet — run Transcribe on it first.")
            }
            if let target { log("Aiming for \(Int(target.rounded())) s") }
            let (prompt, sampled) = await SoundbiteFinder.allMoodsPrompt(video: video, transcript: rows, target: target, rules: self.activePostRules)
            if sampled { log("Long transcript: reading \(SoundbiteFinder.sampleWindows) stretches spread across the whole video") }
            let response = try await self.ai.call(prompt: prompt, task: .moodPassages, timeout: 400, log: log)
            let found = SoundbiteFinder.parseMoods(response.text, duration: video.duration)
            guard found.values.contains(where: { !$0.isEmpty }) else {
                throw AIError.unusableResponse("The model found no usable passages in the transcript.")
            }
            let saved = await self.nanoSavePicks(found, video: video, target: NanoPickRules.target(target), transcript: transcript,
                                                 in: database, generation: generation)
            log(saved != nil ? NanoMood.allCases.compactMap { mood in found[mood].map { "\(mood.label): \($0.count)" } }.joined(separator: ", ")
                : "The passages could not be kept: the transcript changed meanwhile.")
            return nil
        }
    }

    private func nanoTranscriptID(_ videoID: Int64, in database: Database?) async -> String? {
        NanoPickRules.transcriptID((try? await database?.fetchTranscripts(videoID: videoID)) ?? [])
    }

    /// Keeps what the AI found, unless the video was transcribed again while
    /// it looked (`transcript` is the one it started from).
    /// How many were new; nil when they were not kept.
    @discardableResult
    private func nanoSavePicks(_ found: [NanoMood: [SoundbiteFinder.Soundbite]], video: VideoRecord, target: Double, transcript: String?,
                               in database: Database?, generation: Int) async -> Int? {
        guard let database, let transcript, await nanoTranscriptID(video.id, in: database) == transcript else { return nil }
        let picks = found.map { mood, items in
            NanoSavedPicks(mood: mood, target: target, transcript: transcript, passages: items.map { .init(start: $0.start, end: $0.end) })
        }
        do {
            let (all, added) = try await database.addNanoPicks(videoID: video.id, transcript: transcript, picks)
            if generation == profileGeneration, nano.videoID == video.id, nano.transcriptID == transcript { nano.savedPicks = all }
            return added
        } catch {
            ErrorLog.record("Nano: could not save the passages found", error.localizedDescription)
            return nil
        }
    }

    // MARK: Generate

    /// Whether the open video's transcript is there to make a reel from;
    /// says so when it is not. One that could not be read is read again:
    /// step 4 has no other way to ask for it.
    func nanoContentIsRead(_ video: VideoRecord, title: String) -> Bool {
        if nano.contentVideoID == video.id { return true }
        if let error = nano.contentError, !nano.isLoadingContent {
            presentNotice(title, "The transcript could not be read: \(error) It is being read again. Try again in a moment.")
            nano.readContentAgain()
        } else {
            presentNotice(title, "The transcript is still being read. Try again in a moment.")
        }
        return false
    }

    private static func noPassagesLeft(_ target: LanguageTarget) -> String {
        "\(target.label) has no passages left. Put one back in step 3, or leave the language out of this reel."
    }

    /// Step 4's Generate (⌘↩): checks voices and reviews first (the dubbing
    /// alert may skip a language); `languages` is the split button's choice.
    func nanoGenerate(languages: [LanguageTarget]? = nil) {
        // A line's words still open in step 4 are part of the reel.
        guard let video = nano.video, !nano.draft.clips.isEmpty, nanoSaveWords() else { return }
        // Read once: a project's languages changed while a prompt holds the
        // run do not reach it; it makes what was checked.
        let checkedLanguages = projectLanguages
        let options = nanoOptions(nano.settings, video: video, languages: checkedLanguages)
        let all = options.effectiveDubLanguages
        // Nil: every version ticked in step 4.
        let picked = nanoSelectedLanguages(options, video: video)
        let madeKey = nanoMadeKey(video, picked: picked)
        let requested = languages ?? NanoLanguagePick.toMake(picked, made: Set(nanoMadeReels(madeKey).keys), again: nano.makeAgain)
        guard !requested.isEmpty else { return }
        // Said before any prompt, not after voices were chosen for it.
        guard nanoContentIsRead(video, title: "Generate") else { return }
        if let empty = requested.first(where: { $0.isDub && nano.reading($0.dubLanguage).clips.isEmpty }) {
            presentNotice("Generate", Self.noPassagesLeft(empty))
            return
        }
        let dubs = requested.compactMap(\.dubLanguage)
        let settings = nano.settings
        // Clips already lip-synced need no key.
        let synced = requested.filter { options.lipSyncs($0.dubLanguage) }
        let owed = nanoLipSyncOwed(madeKey, languages: synced)
        // Only while step 4's preview is still open: Generate left for another
        // step or a finished reel neither prompts nor renders.
        let onPreview: @MainActor () -> Bool = { [weak self] in self?.nano.step == .preview && self?.nano.watchingID == nil }
        generateCheckingTranscripts(panel: .nano, videos: [video], captions: options.addCaptions, dubLanguages: dubs,
                                    lipSync: !synced.isEmpty && (owed ?? 1) >= 0.05, recipeName: nanoRecipe?.name,
                                    // Who is heard only in the original needs no dub voice.
                                    passages: nanoPassages(requested.filter(\.isDub)),
                                    stillWanted: onPreview) { [weak self] skipped in
            // Answered prompts make the reel even when an earlier one finished
            // meanwhile and is being watched.
            guard let self, self.nano.step == .preview else { return }
            // Held by a prompt meanwhile: what was checked is what is made.
            // (The title may be edited; it is not part of the checks.)
            guard self.nano.videoID == video.id, self.nano.settings.recipeID == settings.recipeID,
                  self.nano.settings.recipeVersion == settings.recipeVersion else {
                self.presentNotice("Generate", "The video or its recipe changed since Generate was pressed. Press Generate again.")
                return
            }
            self.nanoMake(.render, languages: UnreviewedTranscriptNotice.targets(requested: requested, allDubs: all,
                                                                                  skipping: skipped),
                          projectLanguages: checkedLanguages)
        }
    }

    func nanoOpenExpress() { wizardMode = .express }
    /// From an idea or several videos: Full.
    func nanoOpenFull() { wizardMode = .full }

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
