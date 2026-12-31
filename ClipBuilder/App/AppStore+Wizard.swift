import AppKit
import Foundation
import UniformTypeIdentifiers

extension AppStore {
    // MARK: - Generated videos

    func setGeneratedVideoFavorite(_ video: GeneratedVideoRecord, favorite: Bool) {
        guard let database else { return }
        let generation = profileGeneration
        Task {
            do {
                try await database.setGeneratedVideoFavorite(video.id, favorite: favorite)
                guard generation == profileGeneration,
                      let index = generatedVideos.firstIndex(where: { $0.id == video.id }) else { return }
                generatedVideos[index].favorite = favorite
            } catch {
                guard generation == profileGeneration else { return }
                presentError("Could not save the favorite", error)
            }
        }
    }

    func deleteGeneratedVideo(_ video: GeneratedVideoRecord, removeFile: Bool,
                              onDeleted: (@MainActor () -> Void)? = nil) {
        guard let database else { return }
        let generation = profileGeneration
        Task {
            do {
                try await database.deleteGeneratedVideo(id: video.id)
            } catch {
                guard generation == profileGeneration else { return }
                presentError("Could not delete the video", error)
                return
            }
            if removeFile {
                try? FileManager.default.removeItem(at: video.url)
            }
            guard generation == profileGeneration else { return }
            onDeleted?()
            generatedVideos.removeAll { $0.id == video.id }
            feedback.removeAll { $0.generatedVideoID == video.id }
            comparisonQueue = comparisonQueue.compactMap { batch in
                let remaining = batch.videos.filter { $0.id != video.id }
                return remaining.count > 1 ? ComparisonBatch(id: batch.id, videos: remaining) : nil
            }
            if let pendingComparison {
                self.pendingComparison = comparisonQueue.first { $0.id == pendingComparison.id }
                    ?? comparisonQueue.first
            }
        }
    }

    func addFeedback(for video: GeneratedVideoRecord, text: String) {
        guard let database else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            do {
                try await database.addFeedback(generatedVideoID: video.id, text: trimmed)
                feedback = try await database.fetchAllFeedback()
            } catch {
                presentError("Could not save the feedback", error)
            }
        }
    }

    // MARK: - Reviews + lessons

    func loadReview(for video: GeneratedVideoRecord) async -> (review: GenerationReview, clips: [ClipReview])? {
        guard let database else { return nil }
        return try? await database.fetchReview(generatedVideoID: video.id)
    }

    func saveReview(_ review: GenerationReview, clips: [ClipReview]) {
        guard let database else { return }
        Task {
            do {
                try await database.saveReview(review, clips: clips)
            } catch {
                presentError("Could not save the review", error)
            }
        }
    }

    func saveReviewVerdict(_ verdict: Int, for video: GeneratedVideoRecord) {
        guard let database else { return }
        Task {
            do {
                try await database.saveReviewVerdict(generatedVideoID: video.id, verdict: verdict)
            } catch {
                presentError("Could not save the review", error)
            }
        }
    }

    /// Record the A/B pick for the presented batch (winner vs. every other
    /// variation), then surface the next queued batch if any.
    func resolveComparison(_ batch: ComparisonBatch, winner: GeneratedVideoRecord?) {
        if let database, let winner {
            let losers = batch.videos.filter { $0.id != winner.id }
            Task {
                for loser in losers {
                    do {
                        try await database.addPreference(chosenID: winner.id, rejectedID: loser.id,
                                                         chosenRationale: winner.rationale ?? "",
                                                         rejectedRationale: loser.rationale ?? "",
                                                         chosenLabel: winner.hookLabel, rejectedLabel: loser.hookLabel)
                    } catch {
                        presentError("Could not save the preference", error)
                    }
                }
            }
        }
        comparisonQueue.removeAll { $0.id == batch.id }
        pendingComparison = comparisonQueue.first
    }

    func distillLessons() {
        guard let database, !isDistillingLessons else { return }
        isDistillingLessons = true
        let wizard = wizard
        let generation = profileGeneration
        Task {
            do {
                let count = try await wizard.distillLessons(database: database, emit: logSink(\.wizardLog))
                await refreshLessons(from: database, generation: generation)
                // A profile switch already cleared the flag; the new
                // profile may have a distillation of its own running.
                guard generation == profileGeneration else { return }
                appendLog(\.wizardLog, ["Distilled \(count) lesson(s) from your reviews"])
            } catch {
                guard generation == profileGeneration else { return }
                presentError("Lesson distillation failed", error)
            }
            isDistillingLessons = false
        }
    }

    /// Distill the profile's house style from every analyzed Instagram reel
    /// (weighted by performance) and save it — the wizard injects it into
    /// every plan.
    func distillHouseStyle() {
        guard let database, !isDistillingHouseStyle else { return }
        isDistillingHouseStyle = true
        let wizard = wizard
        let existing = activeProfile.houseStyle
        let generation = profileGeneration
        Task {
            do {
                let style = try await wizard.distillHouseStyle(database: database,
                                                               existing: existing, emit: logSink(\.wizardLog))
                // The style belongs to the profile that asked for it.
                guard generation == profileGeneration else { return }
                activeProfile.houseStyle = style.value
                activeProfile.houseStyleProvenance = style.provenance
                saveActiveProfile()
                appendLog(\.wizardLog, ["House style updated from the analyzed reels"])
            } catch {
                guard generation == profileGeneration else { return }
                presentError("House style distillation failed", error)
            }
            isDistillingHouseStyle = false
        }
    }

    // MARK: - Wizard Brain export/import

    /// Write the portable Wizard Brain (lessons + taste + house style, with
    /// exemplar frames inlined) to a JSON file the user can back up in git
    /// or hand to another user.
    func exportWizardBrain(to url: URL) {
        guard let database else { return }
        let profile = activeProfile
        let generation = profileGeneration
        Task {
            do {
                let lessons = try await database.fetchLessons()
                try await AppJobWork.run {
                    let brain = WizardBrain.assemble(profile: profile, lessons: lessons)
                    try brain.write(to: url)
                }
                guard generation == profileGeneration else { return }
                wizardBrainStatus = "Exported \(lessons.count) lesson(s), \(profile.tasteCategories.count) video type(s), taste rubric, and house style to \(url.lastPathComponent)"
            } catch {
                presentError("Wizard Brain export failed", error)
            }
        }
    }

    /// Merge a Wizard Brain file into this profile: new lessons are added
    /// (duplicates by text are skipped, pinned stays pinned), new video-type
    /// categories are added with their exemplar frames restored to disk, and
    /// the taste rubric / house style fill in only when empty locally —
    /// nothing the user already has is overwritten.
    func importWizardBrain(from url: URL) {
        guard let database else { return }
        let generation = profileGeneration
        let profileName = activeProfile.profileName
        Task {
            do {
                let brain = try await AppJobWork.run { try WizardBrain.read(from: url) }
                guard generation == profileGeneration else { return }
                var notes: [String] = []

                let existingTexts = Set((try await database.fetchLessons()).map {
                    $0.text.lowercased()
                })
                var addedLessons = 0
                var skippedLessons = 0
                for lesson in brain.lessons {
                    let text = lesson.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    if existingTexts.contains(text.lowercased()) {
                        skippedLessons += 1
                        continue
                    }
                    _ = try await database.addLesson(
                        text: text, pinned: lesson.pinned,
                        evidence: lesson.evidence.isEmpty ? "imported" : "\(lesson.evidence) · imported")
                    addedLessons += 1
                }
                let refreshedLessons = try await database.fetchLessons()
                guard generation == profileGeneration else { return }
                lessons = refreshedLessons
                notes.append("\(addedLessons) lesson(s) added"
                             + (skippedLessons > 0 ? " (\(skippedLessons) already present)" : ""))

                var addedCategories = 0
                var skippedCategories = 0
                for category in brain.categories {
                    if activeProfile.tasteCategories.contains(where: { $0.key == category.key }) {
                        skippedCategories += 1
                        continue
                    }
                    let frames = try await AppJobWork.run {
                        Self.writeImportedTasteFrames(category.exemplarFramesBase64, key: category.key, profileName: profileName)
                    }
                    guard generation == profileGeneration else { return }
                    activeProfile.tasteCategories.append(
                        TasteCategory(key: category.key, label: category.label,
                                      rubric: category.rubric, exemplarFrames: frames,
                                      studiedCount: category.studiedCount))
                    addedCategories += 1
                }
                notes.append("\(addedCategories) video type(s) added"
                             + (skippedCategories > 0 ? " (\(skippedCategories) kept yours)" : ""))

                let localRubricEmpty = activeProfile.tasteRubric
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if localRubricEmpty, !brain.tasteRubric.isEmpty {
                    activeProfile.tasteRubric = brain.tasteRubric
                    notes.append("taste rubric imported")
                } else if !brain.tasteRubric.isEmpty {
                    notes.append("taste rubric kept yours")
                }
                let localHouseStyleEmpty = activeProfile.houseStyle
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if localHouseStyleEmpty, !brain.houseStyle.isEmpty {
                    activeProfile.houseStyle = brain.houseStyle
                    notes.append("house style imported")
                } else if !brain.houseStyle.isEmpty {
                    notes.append("house style kept yours")
                }
                saveActiveProfile()
                wizardBrainStatus = "Imported \(url.lastPathComponent) (from \"\(brain.profileName)\"): "
                    + notes.joined(separator: ", ")
            } catch {
                presentError("Wizard Brain import failed", error)
            }
        }
    }

    /// Restore inlined exemplar frames to this profile's taste-frames folder.
    nonisolated private static func writeImportedTasteFrames(_ framesBase64: [String], key: String, profileName: String) -> [String] {
        let directory = SettingsStore.tasteFramesDirectory(profileName: profileName)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        var paths: [String] = []
        for (index, base64) in framesBase64.prefix(8).enumerated() {
            guard let data = Data(base64Encoded: base64) else { continue }
            let url = directory.appendingPathComponent("imported-\(key)-\(stamp)-\(index).jpg")
            if (try? data.write(to: url)) != nil { paths.append(url.path) }
        }
        return paths
    }

    /// Re-reads the rulebook; a result from a database the user has since
    /// switched away from is dropped rather than shown under the new profile.
    func refreshLessons(from database: Database? = nil, generation: Int? = nil) async {
        let generation = generation ?? profileGeneration
        guard let database = database ?? self.database else { return }
        guard let rows = try? await database.fetchLessons(), generation == profileGeneration,
              database === self.database else { return }
        lessons = rows
    }
    func addLesson(text: String) {
        guard let database else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let generation = profileGeneration
        Task {
            do {
                try await database.addLesson(text: trimmed, pinned: true, evidence: "added by you")
                await refreshLessons(from: database, generation: generation)
            } catch {
                presentError("Could not save the lesson", error)
            }
        }
    }

    func updateLesson(_ lesson: WizardLesson, text: String? = nil, pinned: Bool? = nil) {
        guard let database else { return }
        let newText = text ?? lesson.text
        let newPinned = pinned ?? lesson.pinned
        let generation = profileGeneration
        Task {
            do {
                try await database.updateLesson(id: lesson.id, text: newText, pinned: newPinned)
                await refreshLessons(from: database, generation: generation)
            } catch {
                presentError("Could not update the lesson", error)
            }
        }
    }

    func deleteLesson(_ lesson: WizardLesson) {
        guard let database else { return }
        let generation = profileGeneration
        Task {
            do {
                try await database.deleteLesson(id: lesson.id)
                guard generation == profileGeneration else { return }
                lessons.removeAll { $0.id == lesson.id }
            } catch {
                presentError("Could not delete the lesson", error)
            }
        }
    }

    // MARK: - Wizard

    /// "Generate with AI Wizard" from Sources. One video opens in Nano. One
    /// of a type Nano does not make (a fight, training) opens in Express with
    /// its Footage card open. Several: the full Wizard opens on their active
    /// batches.
    func openWizard(with videos: [VideoRecord]) {
        guard !videos.isEmpty else { return }
        let mode = WizardMode.opening(videos.map(\.type))
        if mode != .full, let path = videos[0].path {
            if mode == .nano {
                openInNano(videos[0], path: path)
            } else {
                pendingExpressSourcePath = path
                requestedSection = .wizardMini
            }
            return
        }
        wizardMode = .full
        pendingWizardPrompt = WizardPromptHandoff(description: "", videoIDs: Set(videos.map(\.id)))
        requestedSection = .wizard
    }

    /// Nano on its first step with this video picked; where it was left when
    /// it is the open one already.
    private func openInNano(_ video: VideoRecord, path: String) {
        // Nano lists only files on this Mac: it would open with nothing picked.
        guard video.isLocal else {
            presentError(video.isDriveOnly
                ? "\(video.filename) is on Google Drive but not on this Mac. Download it first, then generate."
                : VideoRecord.notPresentReason)
            return
        }
        if nano.generation == profileGeneration, nano.sourcesProjectID == activeProjectID,
           let index = nano.videos.firstIndex(where: { $0.id == video.id }) {
            // Renamed or given a type since Nano last read its list.
            nano.videos[index] = video
            if nano.videoID != video.id, nano.step == .video || nanoGo(.video) { nanoOpen(video) }
        } else if let activeProjectID {
            // Nano opens the remembered video when it next loads this project.
            UserDefaults.standard.set(path, forKey: NanoSettings.videoKey(profileName: activeProfile.profileName, projectID: activeProjectID))
            nano.sourcesProjectID = nil
        }
        wizardMode = .nano
        requestedSection = .wizard
    }

    /// "Generate Video" from the Analyze tab: hand the description to the
    /// Wizard immediately (so the user lands on a live form), then analyze
    /// any un-analyzed selections and AI-parse the description into settings,
    /// updating the handoff in place. A failed parse degrades to passing the
    /// raw description as instructions — this never blocks the wizard.
    func generateSampleVideo(description: String, videos: [VideoRecord]) {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !videos.isEmpty else { return }
        let unanalyzed = videos.filter { $0.visualAnalyzedAt == nil }
        let willAnalyze = !unanalyzed.isEmpty && !isAnalyzing
        let handoff = WizardPromptHandoff(description: trimmed, videoIDs: Set(videos.map(\.id)),
            statusMessage: willAnalyze ? "Analyzing \(unanalyzed.count) video(s), then interpreting your request…" : "Interpreting your request…")
        if willAnalyze { analyze(videos: unanalyzed) }
        startGenerateRequest(handoff, waitForAnalysis: willAnalyze || isAnalyzing)
    }

    /// "Generate Video" from the Scenes/People screens: the currently
    /// displayed scenes are the source, so their analyze batches plus the
    /// active people/tag filters ride into the Wizard alongside the parsed
    /// description. Scenes only exist for analyzed footage, so there is no
    /// analyze-first step here.
    func generateSampleVideo(description: String, scenes: [SceneRecord],
                             personKeys: Set<String>, tags: [String]) {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !scenes.isEmpty else { return }
        let handoff = WizardPromptHandoff(description: trimmed, videoIDs: [],
            runIDs: Set(scenes.compactMap(\.runID)), personKeys: personKeys, tags: tags,
            statusMessage: "Interpreting your request…")
        startGenerateRequest(handoff, waitForAnalysis: false)
    }

    /// Idea entry stops at a footage proposal. The form owns the second,
    /// explicit action that starts planning or finding highlights.
    func proposeFootage(for description: String) {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var handoff = WizardPromptHandoff(description: trimmed, videoIDs: [],
                                         statusMessage: "Interpreting your idea…")
        handoff.proposesFootage = true
        startGenerateRequest(handoff, waitForAnalysis: false)
    }

    /// AI-parse a "Generate Video" description into settings, updating the
    /// pending handoff in place.
    private func startGenerateRequest(_ handoff: WizardPromptHandoff, waitForAnalysis: Bool) {
        let project = activeProject
        let projectKey = activeProjectID ?? 0
        let generation = profileGeneration
        let profile = activeProfile
        let proposalScenes = scenes
        let proposalPeople = people
        let wizard = wizard
        let useLocal = OnDevicePolicy.isEnabled(item: "wizard-request", config: settings.ai)
        let formatPreset = UserDefaults.standard.string(forKey: "wizard.formatPreset") ?? "custom"
        for job in jobs.running where job.kind == .generateRequest && job.projectID == project?.id { jobs.cancel(job.id) }
        wizardPromptRequests[projectKey] = handoff
        requestedSection = .wizard
        jobs.start(.generateRequest, title: "Generate Video Request", project: project,
                   profileGeneration: generation) { [self] log in
            var completed = handoff
            log(handoff.statusMessage ?? "Interpreting your request…")
            // Waiting is cancellable without cancelling the independent analysis task.
            while waitForAnalysis && isAnalyzing { try await Task.sleep(for: .milliseconds(100)) }
            try Task.checkCancellation()
            guard generation == profileGeneration else { throw CancellationError() }
            log("Interpreting your request…")
            do {
                completed.parsed = try await wizard.parseRequest(description: handoff.description, profile: profile,
                    emit: log, useLocal: useLocal, formatPreset: formatPreset)
            } catch {
                try Task.checkCancellation()
                completed.parseFailed = true
                appendLog(\.wizardLog, ["Could not interpret the request with AI — it will be passed to the wizard as-is. (\(error.userMessage))"])
            }
            try Task.checkCancellation()
            guard generation == profileGeneration else { throw CancellationError() }
            if handoff.proposesFootage {
                do {
                    let candidates = formatPreset == ReelRecipe.podcastHighlights.id
                        ? proposalScenes.filter { $0.tags.contains("podcast-exchange") } : proposalScenes
                    let ids = try await wizard.proposeFootage(description: handoff.description,
                        scenes: candidates, people: proposalPeople, emit: log)
                    completed.proposedSceneIDs = Set(ids)
                    // The finder handles one recording; the highest-ranked
                    // matched scene proposes that recording for confirmation.
                    if formatPreset == ReelRecipe.podcastHighlights.id,
                       let first = ids.first, let scene = candidates.first(where: { $0.id == first }) {
                        completed.videoIDs = [scene.videoID]
                    } else {
                        let selectedIDs = Set(ids)
                        completed.videoIDs = Set(candidates.filter { selectedIDs.contains($0.id) }.map(\.videoID))
                    }
                    log(ids.isEmpty ? "No matching footage. Edit Sources to choose footage."
                        : "Footage ready to review in AI Wizard. Confirm before generating.")
                } catch {
                    try Task.checkCancellation()
                    completed.parseFailed = true
                    completed.proposedSceneIDs = []
                    log("Could not propose footage: \(error.userMessage). Choose sources in AI Wizard.")
                }
            }
            try Task.checkCancellation()
            guard generation == profileGeneration else { throw CancellationError() }
            completed.statusMessage = nil
            wizardPromptRequests[projectKey] = completed
            return .generateRequest(completed)
        }
    }

    func cancelGenerateRequest() {
        for job in jobs.running where job.kind == .generateRequest && job.projectID == activeProjectID { jobs.cancel(job.id) }
        pendingWizardPrompt = nil
    }

    /// `languages` picks the language versions the render makes (the split
    /// Generate button's menu); nil makes every language the options ask for.
    func runWizard(options: WizardOptions, languages: [LanguageTarget]? = nil) {
        guard let database else { return }
        if let refusal = wizardGenerateRefusal() { presentNotice("Generate", refusal); return }
        var options = options.neutralized(for: ReelRecipe.recipe(id: options.formatPreset) ?? .custom)
        options.projectID = options.projectID ?? activeProjectID
        guard let projectID = options.projectID else { return }
        options.localHashtags = OnDevicePolicy.isEnabled(item: "hashtags", config: settings.ai)
        options.accountBenchmarks = igBenchmarks
        if options.formatPreset != "podcast_highlights", options.resolvedWorkflow != .automatic {
            findWizardMoments(options: options)
            return
        }
        isWizardRunning = true
        wizardProjectID = projectID
        wizardProjectName = projects.first(where: { $0.id == projectID })?.name ?? activeProject?.name
        wizardLog = []
        lastWizardOptions = options
        wizardFailureMessage = nil
        wizardStatus = WizardRunStatus(stage: "Starting…", fraction: 0)
        let profile = activeProfile
        let wizard = wizard
        // Everything this run produces belongs to the profile (database) it
        // started in; after a profile switch its results must not land here.
        let generation = profileGeneration
        let podcastEditingSettings = podcastEditingSettings
        wizardTask = Task {
            await AIRunCapture.context.withValue(AIRunCapture()) {
            defer {
                // After a profile switch these flags belong to the new
                // profile, which may have started a run of its own.
                if generation == profileGeneration {
                    isWizardRunning = false
                    wizardStatus = nil
                    wizardProjectID = nil
                }
            }
            let previousIDs = Set(((try? await database.fetchGeneratedVideos(projectID: projectID)) ?? []).map(\.id))
            if options.formatPreset == "podcast_highlights" {
                do {
                    var review = try await wizard.findPodcastHighlights(options: options, settings: podcastEditingSettings,
                                                                         database: database, profile: profile, emit: logSink(\.analysisLog),
                                                                         requestText: options.aiInstructions, interpretRequest: false, progress: { status, fraction in
                        await MainActor.run {
                            guard generation == self.profileGeneration, self.isWizardRunning else { return }
                            self.wizardStatus = WizardRunStatus(stage: status, fraction: fraction)
                        }
                    })
                    guard generation == profileGeneration else { return }
                    review.profileGeneration = generation
                    pendingPodcastHighlights = review
                } catch is CancellationError {
                    appendLog(\.wizardLog, ["Finding highlights stopped."])
                } catch { presentError("Could not find podcast highlights", error) }
                return
            }
            await wizard.run(options: options, profile: profile, database: database, languages: languages) { message in
                Task { @MainActor in
                    self.appendLog(\.wizardLog, [message])
                    self.updateWizardStatus(from: message)
                }
            }
            guard generation == profileGeneration else { return }
            await refreshAllNow()
            // Results sheet first (watch/rate/retry); any A/B comparison
            // queued below appears after it is dismissed.
            let fresh = ((try? await database.fetchGeneratedVideos(projectID: projectID)) ?? [])
                .filter { !previousIDs.contains($0.id) }
                .sorted { $0.id < $1.id }
            if !fresh.isEmpty {
                wizardResults = WizardRunResults(videos: fresh)
                await recordWizardTimelines(fresh, projectID: projectID,
                                            formatName: options.formatPreset)
                await recordHighlights(forGenerated: fresh, projectID: projectID,
                    capture: WizardHighlightCapture(flow: .fullAutomatic, settings: highlightSettings(options: options)))
            } else if !Task.isCancelled {
                // Nothing produced and the user didn't stop it — surface the
                // failure where the user is looking instead of leaving only a
                // red line in the log scrollback.
                wizardFailureMessage = Self.failureSummary(from: wizardLog)
            }
            queueComparisons(previousIDs: previousIDs)
        }
        }
    }

    /// Both entry points use the same stored exchanges and sentence-safe finder.
    func createPodcastHighlightTimelines(maxSeconds: Double?, maxCount: Int? = nil, requestText: String = "") async throws -> [String] {
        guard let database, let projectID = activeProjectID else { throw AIError.unusableResponse("Open a project first.") }
        let generation = profileGeneration
        var options = WizardOptions()
        options.projectID = projectID
        options.formatPreset = "podcast_highlights"
        options.highlightMaxSeconds = maxSeconds ?? editingDefaults.podcast.highlightMaxSeconds
        options.highlightMaxCount = maxCount
        let videos = try await database.fetchVideos(projectID: projectID)
        let projectScenes = try await database.fetchScenes(projectID: projectID, scope: .active, includeExcluded: false)
        let sourcePaths = Set(builder.document.videoTrack.filter { !$0.isCutaway }.compactMap { clip in
            clip.videoFile ?? builder.scene(for: clip)?.videoPath
        })
        let podcastIDs = Set(projectScenes.filter { $0.tags.contains("podcast-exchange") }.map(\.videoID))
        let podcastPaths = Set(videos.filter {
            $0.path.map(sourcePaths.contains) == true && ($0.type == .podcast || $0.type == .interview || podcastIDs.contains($0.id))
        }.compactMap(\.path))
        if !podcastPaths.isEmpty { options.sourcesRestricted = true; options.sourceVideoPaths = podcastPaths }
        let profile = activeProfile
        let review = try await wizard.findPodcastHighlights(options: options, settings: podcastEditingSettings,
                                                            database: database, profile: profile, emit: logSink(\.analysisLog), requestText: requestText)
        try Task.checkCancellation()
        guard generation == profileGeneration, activeProjectID == projectID else { throw CancellationError() }
        _ = try await wizard.prepareTagText(request: review, candidates: review.candidates,
            database: database, emit: logSink(\.analysisLog))
        let tagText = try await database.tagText(field: profile.tagStyle(id: review.options.nameTagStyleID).description.field)
        let imageAspects = await TextOverlayRenderer.tagImageAspects(profile.tagStyle(id: review.options.nameTagStyleID))
        var names: [String] = []
        for candidate in review.candidates {
            try Task.checkCancellation()
            guard generation == profileGeneration, activeProjectID == projectID else { throw CancellationError() }
            let cuts = try await PodcastHighlightBRollPlacement.plan(candidate: candidate, video: review.video,
                scenes: review.scenes, turns: review.turns, roster: review.roster, segments: review.segments,
                options: review.options, threshold: review.highlightThreshold, ai: ai, people: review.people, log: logSink(\.analysisLog))
            try Task.checkCancellation()
            guard generation == profileGeneration else { throw CancellationError() }
            var roster = review.roster
            if review.options.requestedFraming.subject == .speakerFocus || (review.options.requestedFraming.subject == .auto && Framing.Subject.legacy(candidate.framing) == .speakerFocus) {
                roster = await InterviewFaceSampling.refinedRoster(video: review.video, roster: roster,
                    range: candidate.sourceStart...candidate.sourceEnd, turns: review.turns,
                    punchIn: .talker,
                    cuts: review.options.requestedFraming.moves == .cuts, log: logSink(\.analysisLog))
            }
            let document = PodcastHighlightTimeline.build(candidate: candidate, video: review.video, scenes: review.scenes,
                turns: review.turns, roster: roster, segments: review.segments, layouts: ScreenCropStore.all(),
                settings: review.options.renderSettings, threshold: review.highlightThreshold, options: review.options, plannedCuts: cuts, people: review.people,
                tagText: tagText, profile: profile, imageAspects: imageAspects, log: logSink(\.analysisLog))
            let name = "\(review.video.filename) — \(candidate.title)"
            var created = false
            guard let task = createTimeline(named: name, document: document, projectID: projectID, open: false,
                                            onCreated: { _ in created = true }) else {
                throw AIError.unusableResponse("Could not create the highlight timeline.")
            }
            await task.value
            guard created else { throw AIError.unusableResponse("Could not save highlight timeline: \(name)") }
            names.append(name)
        }
        return names
    }

    @discardableResult
    func renderPodcastHighlights(_ request: PodcastHighlightReviewRequest, selected: Set<UUID>) -> Bool {
        guard !isWizardRunning else {
            wizardFailureMessage = "Another Builder run is active. Wait for it to finish before rendering these highlights."
            return false
        }
        guard request.profileGeneration == profileGeneration else {
            wizardFailureMessage = "The profile changed. Find highlights again in the current profile."
            return false
        }
        guard let database, let projectID = request.options.projectID else {
            wizardFailureMessage = "Open the project again before rendering highlights."
            return false
        }
        var renderRequest = request
        renderRequest.profile = activeProfile
        let request = renderRequest
        let approved = request.candidates.filter { selected.contains($0.id) }
        guard !approved.isEmpty else {
            wizardFailureMessage = "Select at least one highlight to render."
            return false
        }
        wizardFailureMessage = nil
        awaitingPodcastReviewDismissal = pendingPodcastHighlights != nil
        pendingPodcastHighlights = nil
        isWizardRunning = true
        wizardProjectID = projectID
        wizardProjectName = projects.first { $0.id == projectID }?.name
        let generation = profileGeneration
        let profile = request.profile
        let batchID = UUID().uuidString
        let renderer = multitrackRenderer
        wizardTask = Task {
            defer {
                if generation == profileGeneration { isWizardRunning = false; wizardStatus = nil; wizardProjectID = nil }
            }
            var timelineNames: [String: String] = [:]
            var reused: [GeneratedVideoRecord] = []
            let layouts = ScreenCropStore.all()
            do {
                let tagFields = try await wizard.prepareTagText(request: request, candidates: approved,
                    database: database, emit: logSink(\.wizardLog))
                let tagText = try await database.tagText(field: profile.tagStyle(id: request.options.nameTagStyleID).description.field)
                let imageAspects = await TextOverlayRenderer.tagImageAspects(profile.tagStyle(id: request.options.nameTagStyleID))
                let tagRoles = tagFields.compactMap { field in
                    field.provenance.map { AIRole(role: "Name tag text · \(field.personKey) · \(field.field)", provenance: $0) }
                }
                for (index, candidate) in approved.enumerated() {
                    try Task.checkCancellation()
                    guard generation == profileGeneration else { throw CancellationError() }
                    wizardStatus = WizardRunStatus(stage: "Rendering highlight \(index + 1) of \(approved.count)",
                                                   fraction: Double(index) / Double(approved.count))
                    // Same recording, range, framing, B-roll pool, options, layouts and
                    // brand as an earlier reel that is still on disk: open that one.
                    let fingerprint = try? await PodcastHighlightRenderKey.make(candidate: candidate, request: request, layouts: layouts,
                        profile: profile, tagText: tagText)
                    try Task.checkCancellation()
                    guard generation == profileGeneration else { throw CancellationError() }
                    if let fingerprint,
                       let existing = try await database.generatedVideo(projectID: projectID, renderFingerprint: fingerprint) {
                        appendLog(\.wizardLog, ["Highlight \(index + 1) “\(candidate.title)” was already rendered with these settings: "
                            + "opening \(URL(fileURLWithPath: existing.path).lastPathComponent) instead of rendering again."])
                        reused.append(existing)
                        continue
                    }
                    let result = try await AIRunCapture.context.withValue(AIRunCapture()) {
                        let cuts = try await PodcastHighlightBRollPlacement.plan(candidate: candidate, video: request.video,
                            scenes: request.scenes, turns: request.turns, roster: request.roster, segments: request.segments,
                            options: request.options, threshold: request.highlightThreshold, ai: ai, people: request.people, log: logSink(\.analysisLog))
                        try Task.checkCancellation()
                        guard generation == profileGeneration else { throw CancellationError() }
                        var roster = request.roster
                        if request.options.requestedFraming.subject == .speakerFocus || (request.options.requestedFraming.subject == .auto && Framing.Subject.legacy(candidate.framing) == .speakerFocus) {
                            roster = await InterviewFaceSampling.refinedRoster(video: request.video, roster: roster,
                                range: candidate.sourceStart...candidate.sourceEnd, turns: request.turns,
                                punchIn: .talker,
                                cuts: request.options.requestedFraming.moves == .cuts, log: logSink(\.analysisLog))
                        }
                        let document = PodcastHighlightTimeline.build(candidate: candidate, video: request.video, scenes: request.scenes,
                            turns: request.turns, roster: roster, segments: request.segments, layouts: ScreenCropStore.all(),
                            settings: request.options.renderSettings, threshold: request.highlightThreshold,
                            options: request.options, plannedCuts: cuts, people: request.people,
                            tagText: tagText, profile: profile, imageAspects: imageAspects, log: logSink(\.analysisLog))
                        return try await renderer.render(document: document, scenes: request.scenes, profile: profile,
                            database: database, projectID: projectID,
                            outputName: MultitrackRenderer.outputBaseName(project: request.video.filename, timeline: candidate.title),
                            batchID: batchID, wizardOptions: request.options, roles: request.roles + tagRoles + (AIRunCapture.current?.roles ?? []),
                            renderFingerprint: fingerprint, emit: logSink(\.wizardLog))
                    }
                    timelineNames[result.url.path] = "\(request.video.filename) — \(candidate.title)"
                }
            } catch is CancellationError { appendLog(\.wizardLog, ["Highlight rendering stopped."]) }
            catch { presentError("Could not render podcast highlights", error) }
            guard generation == profileGeneration else { return }
            await refreshAllNow()
            let fresh = ((try? await database.fetchGeneratedVideos(projectID: projectID)) ?? []).filter { $0.batchID == batchID }
            if !fresh.isEmpty {
                await recordWizardTimelines(fresh, projectID: projectID, formatName: "podcast_highlights", timelineNames: timelineNames)
                guard generation == profileGeneration else { return }
            }
            if !fresh.isEmpty || !reused.isEmpty {
                let results = WizardRunResults(videos: fresh + reused)
                if awaitingPodcastReviewDismissal {
                    podcastResultsAfterDismissal = results
                } else {
                    wizardResults = results
                }
            }
        }
        return true
    }

    /// SwiftUI calls this after the review sheet's dismissal animation finishes.
    func podcastHighlightReviewDidDismiss() {
        awaitingPodcastReviewDismissal = false
        if let results = podcastResultsAfterDismissal {
            podcastResultsAfterDismissal = nil
            wizardResults = results
        }
    }

    /// Re-run the wizard with the same options as the last run.
    func retryWizard() {
        guard var options = lastWizardOptions else { return }
        // The saved options carry the project of the failed run; a retry
        // always targets the project on screen.
        options.projectID = activeProjectID
        wizardResults = nil
        runWizard(options: options)
    }

    /// Resolve a generated video's filename (as logged) to its file URL.
    /// Falls back to scanning the profile's dated output folders because the
    /// cached record list only refreshes after the run finishes.
    func generatedVideoURL(named filename: String) -> URL? {
        if let record = generatedVideos.first(where: { $0.filename == filename }) {
            return record.url
        }
        let root = activeProfile.outputFolderURL
        let dated = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for directory in dated.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            let candidate = directory.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// Map engine log lines onto stage + overall progress: planning ~0-0.3,
    /// assembly 0.3-0.9, caption 0.9-1. Unknown lines leave the status
    /// untouched.
    /// "clip 3/12" progress marker in engine log lines, compiled once.
    private static let clipProgressPattern = /clip (\d+)\/(\d+)/
    private static let captionStartPattern = /^Captions: translating (\d+) lines of\b/
    private static let captionProgressPattern = /^Captions: translated (\d+) of (\d+) lines$/

    func updateWizardStatus(from rawMessage: String) {
        // Phase lines arrive with leading newlines for log readability.
        let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        func set(_ stage: String, detail: String = "", fraction: Double) {
            var status = wizardStatus ?? WizardRunStatus(stage: stage, fraction: 0)
            if status.stage != stage {
                status.stage = stage
                status.stageChangedAt = Date()
            }
            status.detail = detail
            status.fraction = min(1, max(status.fraction, fraction))
            wizardStatus = status
        }

        if message.hasPrefix("Phase 1") {
            set("Researching what performs on Reels", fraction: 0)
        } else if message.hasPrefix("Loading scenes") {
            set("Loading your scenes and music", fraction: 0.02)
        } else if message.hasPrefix("Phase 2: Planning the timeline") {
            set("Planning the timeline",
                detail: "The AI is designing the edit — this step can take a few minutes.",
                fraction: 0.05)
        } else if message.hasPrefix("Plan: ") {
            set("Plan ready", fraction: 0.3)
        } else if message.hasPrefix("Content critique: rendering proxy") {
            set("Reviewing the moments", detail: message, fraction: 0.15)
        } else if message.hasPrefix("Phase 4: Presentation critique") {
            set("Reviewing the finished look", fraction: 0.96)
        } else if let match = message.firstMatch(of: Self.captionStartPattern) {
            set("Translating captions 0 of \(match.1)", detail: message, fraction: 0.3)
        } else if let match = message.firstMatch(of: Self.captionProgressPattern) {
            set("Translating captions \(match.1) of \(match.2)", detail: message, fraction: 0.3)
        } else if message.hasPrefix("Phase 3: Assembling") {
            set("Assembling the video",
                detail: "Cutting clips and burning in overlays.",
                fraction: 0.32)
        } else if let match = message.firstMatch(of: Self.clipProgressPattern) {
            if let index = Double(match.1), let total = Double(match.2), total > 0 {
                set("Cutting clip \(Int(index)) of \(Int(total))",
                    detail: "Extracting and styling each planned clip.",
                    fraction: 0.32 + 0.5 * (index / total))
            }
        } else if message.hasPrefix("Assembling ") {
            set("Joining clips with transitions", fraction: 0.85)
        } else if message.hasPrefix("Adding music") {
            set("Adding music", fraction: 0.9)
        } else if message.hasPrefix("Generating Instagram caption") {
            set("Writing the Instagram caption", fraction: 0.93)
        } else if message.contains(" complete! ") {
            set("Finishing up", fraction: 0.97)
        } else if message.hasPrefix("All done!") {
            set("Done", fraction: 1)
        }
    }

    /// New multi-variation batches from the finished run become A/B picks;
    /// each choice is preference data for future generations.
    func queueComparisons(previousIDs: Set<Int64>) {
        // Hook variants group by their comparison id; wizard variations by run.
        // The language versions of one reel are not alternatives: only the
        // first of each language group is compared.
        let fresh = WizardComparisonRules.droppingLanguageSiblings(
            generatedVideos.filter { !previousIDs.contains($0.id) && ($0.variantGroupID ?? $0.batchID) != nil })
        let batches = Dictionary(grouping: fresh) { $0.variantGroupID ?? $0.batchID! }
            .filter { $0.value.count > 1 }
            .map { ComparisonBatch(id: $0.key, videos: $0.value.sorted { $0.id < $1.id }) }
            .sorted { ($0.videos.first?.id ?? 0) < ($1.videos.first?.id ?? 0) }
        guard !batches.isEmpty else { return }
        comparisonQueue = batches
        pendingComparison = batches.first
    }

    func cancelWizard() {
        wizardTask?.cancel()
    }

    /// The most useful line of a failed run's log: the DONE:error payload
    /// when the engine reported one, else the last error-prefixed line.
    private static func failureSummary(from log: [String]) -> String {
        if let done = log.last(where: { $0.hasPrefix("DONE:error") }) {
            let detail = done.dropFirst("DONE:error".count)
                .trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            return detail.isEmpty ? "The generation failed." : detail
        }
        if let error = log.last(where: { $0.hasPrefix("Error") }) {
            return error
        }
        return "The run finished without producing a video — see the log for details."
    }
}
