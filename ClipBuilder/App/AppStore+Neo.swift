import Foundation

/// The Neo tab's actions. See docs/Neo-Wizard-Plan.md.
extension AppStore {
    // MARK: Opening

    func neoLoadSources() async {
        if neo.generation != profileGeneration { neo.reset(generation: profileGeneration) }
        if neo.settingsProfile != activeProfile.profileName {
            neo.settings = NeoSettings.remembered(profile: activeProfile)
            neo.settingsProfile = activeProfile.profileName
        }
        guard let database, let projectID = activeProjectID else {
            neo.videos = []
            neo.videoID = nil
            return
        }
        let generation = profileGeneration
        neo.isLoadingSources = true
        defer { neo.isLoadingSources = false }
        do {
            let all = try await database.fetchVideos(projectID: projectID)
            let scenes = Set(try await database.fetchScenes(projectID: projectID, scope: .active).map(\.videoID))
            let transcribed = try await database.videoIDsWithOriginalTranscripts()
            guard !Task.isCancelled, generation == profileGeneration, activeProjectID == projectID else { return }
            neo.videos = all.filter {
                MiniWizardMemory.eligibleSource($0, hasScenes: scenes.contains($0.id), hasTranscript: transcribed.contains($0.id))
            }
            neo.sourcesError = nil
            if neo.sourcesProjectID != projectID {
                neo.sourcesProjectID = projectID
                let key = NeoSettings.videoKey(profileName: activeProfile.profileName, projectID: projectID)
                let path = UserDefaults.standard.string(forKey: key)
                neoOpen(neo.videos.first { $0.path == path && path != nil })
            } else if neo.videoID != nil, neo.video == nil {
                neoOpen(nil)
            }
        } catch {
            guard !Task.isCancelled, generation == profileGeneration else { return }
            neo.sourcesError = "Could not load this project's videos: \(error.logged())"
        }
    }

    func neoOpen(_ video: VideoRecord?) {
        guard neo.videoID != video?.id else { return }
        neo.playback.tearDown()
        neo.loadedVideoPath = nil
        neo.playingClip = nil
        neo.videoID = video?.id
        neo.content = .init()
        neo.contentVideoID = nil
        neo.contentError = nil
        neo.draft = NeoDraft()
        neo.draftKey = nil
        neo.clearSelection()
        neo.anchor = 0
        neo.watchingID = nil
        // The headline is this reel's, not the next video's.
        if neo.settings.headline != nil {
            neo.settings.headline = nil
            neoSettingsChanged()
        }
        if let projectID = activeProjectID {
            let key = NeoSettings.videoKey(profileName: activeProfile.profileName, projectID: projectID)
            UserDefaults.standard.setIfChanged(video?.path, forKey: key)
        }
    }

    /// The open video's transcript, questions, moments and saved reel.
    func neoLoadContent() async {
        guard let database, let projectID = activeProjectID, let video = neo.video else { return }
        let generation = profileGeneration
        func current() -> Bool {
            !Task.isCancelled && generation == profileGeneration && activeProjectID == projectID && neo.videoID == video.id
        }
        neo.isLoadingContent = true
        neo.contentError = nil
        defer { if neo.videoID == video.id { neo.isLoadingContent = false } }
        do {
            let key = NeoModel.DraftKey(generation: generation, projectID: projectID, videoID: video.id)
            if neo.draftKey != key {
                await neo.saveTask?.value
                let clips = try await database.neoDraft(projectID: projectID, videoID: video.id)
                guard current() else { return }
                neo.draft = NeoDraft(clips: clips)
                neo.draftKey = key
            }
            let rows = try await database.fetchTranscripts(videoID: video.id)
            let scenes = try await database.fetchScenes(projectID: projectID, scope: .active, includeExcluded: true)
                .filter { $0.videoID == video.id }
            let moments = try await database.fetchFightMoments(videoID: video.id)
            let speakers = await speakerTurns(videoID: video.id)
            guard current() else { return }
            let people = people
            let content = await Task.detached(priority: .userInitiated) {
                let turns = TranscriptSpeakers.named(speakers.turns, roster: speakers.roster)
                let labels = rows.reduce(into: [Int64: String]()) { labels, row in
                    labels[row.id] = TranscriptSpeakers.label(for: row, turns: turns, roster: speakers.roster, people: people)
                }
                return NeoModel.Content(rows: rows, labels: labels, roster: speakers.roster,
                    transcript: .init(.init(rows: rows, labels: labels, videoID: video.id,
                                            speakerSpans: TranscriptSpeakers.spans(turns: turns, roster: speakers.roster))),
                    questions: TranscriptQASections.sections(scenes: scenes, rows: rows, labels: labels),
                    moments: moments.sorted { $0.rank < $1.rank },
                    doubts: TranscriptWordRules.doubts(in: rows))
            }.value
            guard current() else { return }
            neo.content = content
            neo.contentVideoID = video.id
            neoLoadPicture()
        } catch {
            guard current() else { return }
            let reason = error.logged()
            // With the transcript already on screen, an error must not replace it.
            if neo.contentVideoID == video.id { presentError("Could not read \(video.filename) again", error) }
            else { neo.contentError = reason }
        }
    }

    /// Open the recording in the player, unless it already is.
    func neoLoadPicture() {
        guard let video = neo.video, let path = video.path, neo.loadedVideoPath != path, video.isPresent else { return }
        neo.loadedVideoPath = path
        neo.playback.load(url: video.url, range: 0...max(0.1, video.duration), autoplay: false)
    }

    // MARK: The reel

    /// Change the reel and save it.
    func neoEdit(_ change: (inout NeoDraft) -> Void) {
        guard neo.draftKey != nil else { return }
        let before = neo.draft.clips
        change(&neo.draft)
        guard neo.draft.clips != before else { return }
        neo.playingClip = nil
        if let id = neo.selectedClipID, neo.draft.number(of: id) == nil { neo.clearSelection() }
        neoSaveDraft()
    }

    private func neoSaveDraft() {
        guard let database, let key = neo.draftKey, key.generation == profileGeneration else { return }
        let clips = neo.draft.clips, previous = neo.saveTask
        neo.saveTask = Task {
            await previous?.value
            do { try await database.saveNeoDraft(projectID: key.projectID, videoID: key.videoID, clips: clips) }
            catch { if key.generation == profileGeneration { presentError("Could not save the reel", error) } }
        }
    }

    func neoAdd(_ range: ClosedRange<Double>, title: String? = nil) {
        let range = TranscriptQATrim.clamped(range, limits: neo.limits)
        let clip = NeoClip(start: range.lowerBound, end: range.upperBound, title: title)
        neo.clearSelection()
        neoEdit { $0.add(clip) }
        if neo.draft.number(of: clip.id) != nil { neo.selectedClipID = clip.id }
    }

    /// Select a clip and show it in the transcript and on the picture.
    func neoSelect(_ id: UUID, jumps: Bool = true) {
        guard let clip = neo.draft.clips.first(where: { $0.id == id }) else { return }
        neo.wordRange = nil
        neo.trimRange = nil
        neo.selectedClipID = id
        if jumps { neo.jump += 1 }
        neo.watchingID = nil
        neo.playback.pause()
        neo.playback.seek(to: clip.start)
    }

    /// The words let go: a drag over several is a clip, one word is only selected.
    func neoCommitWords() {
        if neo.isSpanning {
            neo.isSpanning = false
            guard let range = neo.wordRange else { return }
            if NeoWords.count(in: range, words: neo.words) > 1 {
                neoAdd(range)
            } else {
                neo.selectedClipID = nil
            }
            neo.watchingID = nil
            neo.playback.seek(to: range.lowerBound)
        } else if let range = neo.trimRange {
            neo.trimRange = nil
            if let id = neo.selectedClipID { neoEdit { $0.trim(id, to: range) } }
            neo.playback.seek(to: range.lowerBound)
        }
    }

    func neoMoveEdge(_ edge: TranscriptQATrim.Edge, to word: TranscriptQATrim.Word) {
        let range = TranscriptQATrim.range(neo.markedRange, moving: edge, to: word, words: neo.words, limits: neo.limits)
        if neo.wordRange != nil { neo.wordRange = range }
        else if neo.selectedClipID != nil { neo.trimRange = range }
    }

    /// One word more or less at an end of the selection or the selected clip.
    func neoStep(_ step: TranscriptQATrim.Step) {
        guard neo.wordRange != nil || neo.selectedClipID != nil,
              let range = TranscriptQATrim.stepped(neo.markedRange, by: step, words: neo.words, limits: neo.limits) else { return }
        if neo.wordRange != nil { neo.wordRange = range }
        else if let id = neo.selectedClipID { neoEdit { $0.trim(id, to: range) } }
    }

    // MARK: Fixing words and speakers

    /// Replace a word with what was said; nil keeps it as heard.
    func neoFixWord(_ id: TranscriptWordRules.WordID, to text: String?) {
        guard let database, let video = neo.video, let row = neo.content.rows.first(where: { $0.id == id.rowID }) else { return }
        let tokens = TranscriptWordRules.tokens(row.text)
        guard tokens.indices.contains(id.index) else { return }
        let token = tokens[id.index]
        neo.wordRange = nil
        Task {
            do {
                if let text {
                    let fixes = [id.index: TranscriptWordRules.replacement(for: token, with: text)]
                    try await database.updateTranscriptTexts([(row.id, TranscriptWordRules.replacing(text: row.text, fixes: fixes))],
                                                             fixes: [row.id: fixes])
                    await transcriptTextsChanged(videoID: video.id, transcriptionKey: row.transcriptionKey, rowIDs: [row.id])
                } else {
                    try await database.updateTranscriptTexts([], confirming: [row.id: [id.index: token]])
                    transcriptEdited(videoID: video.id)
                }
            } catch {
                presentError("Could not fix the word", error)
            }
            neo.contentRevision += 1
        }
    }

    /// The rows said without a break by whoever says this one.
    func neoTurn(around row: TranscriptRow) -> [TranscriptRow] {
        let rows = neo.content.rows.filter { !$0.isTranslation }
        guard let index = rows.firstIndex(where: { $0.id == row.id }) else { return [row] }
        let label = neo.content.labels[row.id]
        var first = index, last = index
        while first > 0, neo.content.labels[rows[first - 1].id] == label { first -= 1 }
        while last + 1 < rows.count, neo.content.labels[rows[last + 1].id] == label { last += 1 }
        return Array(rows[first...last])
    }

    func neoSetSpeaker(_ speaker: TranscriptRow.SpeakerAttribution, rows: [TranscriptRow]) {
        guard let video = neo.video, !rows.isEmpty else { return }
        Task {
            await setTranscriptSpeaker(rowIDs: rows.map(\.id), videoID: video.id, speaker: speaker)
            neo.contentRevision += 1
        }
    }

    // MARK: The look

    func neoSettingsChanged() {
        guard neo.settingsProfile == activeProfile.profileName else { return }
        neo.settings.remember(profileName: activeProfile.profileName)
    }

    func neoSet(_ key: String, _ value: JSONSetting) {
        neo.settings.set(key, value)
        neoSettingsChanged()
    }

    var neoRecipe: VideoRecipe? { videoRecipe(id: neo.settings.recipeID) }

    func neoApply(_ recipe: VideoRecipe) {
        neo.settingsBefore = neo.settings
        neo.settings = neo.settings.applying(recipe, profile: activeProfile)
        neoSettingsChanged()
    }

    func neoUndoRecipe() {
        guard let before = neo.settingsBefore else { return }
        neo.settings = before
        neo.settingsBefore = nil
        neoSettingsChanged()
    }

    /// The recipe's fields take the look on screen, as its next version.
    func neoUpdateRecipe() {
        guard let current = neoRecipe else { return }
        let recipe = RecipeDiff.updating(current, rows: neo.settings.changes(from: current), current: neo.settings.fields)
        guard saveVideoRecipe(recipe) else { return }
        neo.settings.recipeVersion = recipe.version
        neoSettingsChanged()
    }

    func neoOptions(_ settings: NeoSettings, video: VideoRecord) -> WizardOptions {
        let conversational = video.type == .podcast || video.type == .interview || !neo.content.questions.isEmpty
        var options = settings.options(profile: activeProfile, conversational: conversational, bumpers: bumpers)
        options.sourceVideoPaths = [video.path ?? ""]
        options.sourcesRestricted = true
        options.accountBenchmarks = igBenchmarks
        options.localHashtags = OnDevicePolicy.isEnabled(item: "hashtags", config: self.settings.ai)
        return options
    }

    // MARK: Making the reel

    /// Generate, Rough Cut or Builder on the reel as it is now. While a
    /// reel renders, Generate lines this one up behind it.
    func neoMake(_ mode: WizardBatchMode) {
        guard let projectID = activeProjectID, let video = neo.video, !neo.draft.clips.isEmpty else { return }
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        neo.playback.pause()
        let request = NeoReelRequest(projectID: projectID, video: video, clips: neo.draft.clips, settings: neo.settings,
            title: NeoPlan.title(clips: neo.draft.clips, words: neo.words, headline: neo.settings.headline))
        if mode == .render, isWizardRunning || neo.running != nil {
            neo.queue.append(request)
            if neo.running == nil { neoStartQueueWhenFree() }
        } else {
            neoStart(request, mode: mode)
        }
    }

    /// Roughly what a render and its intermediate files need.
    nonisolated static let neoMinimumFreeBytes: Int64 = 2_000_000_000

    private func neoStart(_ request: NeoReelRequest, mode: WizardBatchMode) {
        guard request.projectID == activeProjectID else { return }
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: SettingsStore.dataDirectory.path)[.systemFreeSize]) as? Int64
        if let free, free < Self.neoMinimumFreeBytes {
            presentError("Not enough room to make the reel: \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) is free. Free up at least 2 GB and try again.")
            return
        }
        var options = neoOptions(request.settings, video: request.video)
        options.projectID = request.projectID
        if mode == .render { options.voiceOverBedLevel = nil }
        let step1 = options.step1
        let generation = profileGeneration
        generateWizardBatch(projectID: request.projectID, options: options, oneReel: true,
                            cameraFocus: options.formatPreset == "podcast", formatName: options.formatPreset,
                            stopMessage: "Neo: stopped.", failureTitle: "Could not make the reel",
                            gatherTakes: { [try await $0.neoTake(request, options: step1)] },
                            combine: { _, takes in takes[0] },
                            mode: mode,
                            neo: NeoBatch { [weak self] reels in self?.neoShow(reels, of: request, generation: generation) })
        guard mode == .render, isWizardRunning else { return }
        neo.running = request
        neo.madeReel = false
        let task = wizardTask
        Task {
            await task?.value
            guard generation == profileGeneration else { return }
            neo.running = nil
            // After a failure or Stop the rest waits for the user.
            if neo.madeReel { neoStartQueueWhenFree() }
        }
    }

    private func neoShow(_ reels: [GeneratedVideoRecord], of request: NeoReelRequest, generation: Int) {
        guard generation == profileGeneration else { return }
        neo.madeReel = true
        let ids = Set(reels.map(\.id))
        let isNew = !neo.finished.contains { ids.contains($0.id) }
        neo.finished = reels + neo.finished.filter { !ids.contains($0.id) }
        guard isNew, let reel = reels.first else { return }
        // Show it only when that takes nothing away from the user.
        let idle = activeProjectID == request.projectID && neo.videoID == request.video.id
            && neo.draft.clips == request.clips && neo.settings == request.settings
            && neo.wordRange == nil && neo.trimRange == nil && !neo.playback.isPlaying && neo.watchingID == nil
        if idle { neoWatch(reel.id); neo.readyID = nil } else { neo.readyID = reel.id }
    }

    /// Play a finished reel in place of the recording.
    func neoWatch(_ id: Int64) {
        neo.playingClip = nil
        neo.playback.pause()
        neo.watchingID = id
        if neo.readyID == id { neo.readyID = nil }
    }

    /// The next reel starts once nothing else is rendering.
    func neoStartQueueWhenFree() {
        let generation = profileGeneration
        Task {
            while isWizardRunning, generation == profileGeneration { try? await Task.sleep(for: .seconds(1)) }
            guard generation == profileGeneration, neo.running == nil, !isWizardRunning,
                  let index = neo.queue.firstIndex(where: { $0.projectID == activeProjectID }) else { return }
            neoStart(neo.queue.remove(at: index), mode: .render)
        }
    }
}
