import AppKit
import Foundation
import UniformTypeIdentifiers

extension AppStore {
    /// Sources' "Analyze N steps" footer and Ask AI's missing-step actions
    /// stay off while any step a batch would run is already running here:
    /// the batch's own call for that step would return at once and the
    /// step would be left undone.
    var isMissingStepsBatchBusy: Bool {
        AnalysisSteps.batchBusy(batchRunning: analysisStepBatch != nil, analyzing: isAnalyzing,
                                detectingPeople: isDetectingPeople, transcribing: !transcribingVideoIDs.isEmpty,
                                fightScoring: !fightScoringInFlight.isEmpty, mappingSpeakers: !speakerMappingVideoIDs.isEmpty)
    }

    // MARK: - Analysis

    /// Batch name stamped at analysis time: "<video name without extension>
    /// MM/dd/yy", with a " v<n>" counter from the second batch of the same
    /// video on (the first stays unsuffixed).
    private static func analysisRunName(for video: VideoRecord, at date: Date = .now,
                                        existingBatchCount: Int) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd/yy"
        let base = (video.filename as NSString).deletingPathExtension
        var name = "\(base) \(formatter.string(from: date))"
        if existingBatchCount >= 1 { name += " v\(existingBatchCount + 1)" }
        return name
    }

    /// Every run is a full pass that lands in a new analyze batch alongside
    /// any earlier ones — delete unwanted batches from the Scenes screen.
    func analyze(videos targets: [VideoRecord], provider: String? = nil, model: String? = nil,
                 includeFightScoring: Bool = true, originatingProjectName: String? = nil,
                 capturedRequests: [Int64: AnalysisRequest]? = nil, duplicatePolicy: AnalysisDuplicatePolicy = .ask,
                 languages: ProjectLanguages? = nil) {
        // Transcript-only types (Talking Head) take the same in-place
        // transcription as Sources' missing-step Analyze: no checkpoint,
        // scenes, people pass or fight scoring, and the transcript is made
        // whatever the transcript toggle says.
        let transcriptOnly = targets.filter { $0.type?.transcriptOnly == true }
        if !transcriptOnly.isEmpty {
            dropRestoredAnalysisRequests(for: transcriptOnly.map(\.id))
            // The batch's captured languages, not whichever project is open
            // when the transcription starts.
            let snapshot = languages ?? projectLanguages
            for video in transcriptOnly { transcribe(video: video, languages: snapshot) }
            // An interrupted run from before the file became transcript-only
            // can never resume as one: drop it, or Sources keeps offering
            // Unfinished for a run Analyze will not make.
            let stale = transcriptOnly.map(\.id).filter { analysisCheckpoints[$0] != nil }
            if !stale.isEmpty {
                let generation = profileGeneration
                Task {
                    guard generation == profileGeneration else { return }
                    await discardAnalysisCheckpoints(videoIDs: stale)
                }
            }
            let rest = targets.filter { $0.type?.transcriptOnly != true }
            guard !rest.isEmpty else { return }
            analyze(videos: rest, provider: provider, model: model, includeFightScoring: includeFightScoring,
                    originatingProjectName: originatingProjectName,
                    capturedRequests: capturedRequests?.filter { id, _ in rest.contains { $0.id == id } },
                    duplicatePolicy: duplicatePolicy, languages: languages)
            return
        }
        // A restored plan that never starts is dropped here, with its one-shot values.
        guard let database, !isAnalyzing else { dropRestoredAnalysisRequests(for: targets.map(\.id)); return }
        guard targets.allSatisfy(\.isPresent) else {
            dropRestoredAnalysisRequests(for: targets.map(\.id))
            presentError(VideoRecord.notPresentReason)
            return
        }
        isAnalyzing = true
        analysisCompletion = nil
        // The last run's final word ("stopped") must not label this one.
        analysisStage = "starting"
        analysisRetry = { [weak self] in
            self?.analyze(videos: targets, provider: provider, model: model,
                          includeFightScoring: includeFightScoring, originatingProjectName: originatingProjectName,
                          capturedRequests: capturedRequests, duplicatePolicy: duplicatePolicy, languages: languages)
        }
        analyzingVideoIDs = Set(targets.map(\.id))
        analysisProjectName = originatingProjectName ?? activeProject?.name
        analysisLog = []
        analysisProgress = 0
        let profile = activeProfile
        let analyzer = analyzer
        let capturedPlan = AnalysisRequest.capturePlan(defaults: .standard, singleVideo: targets.count == 1,
            provider: provider, model: model, includeFightScoring: includeFightScoring)
        let capturedConfig = AIRoutingResolver.effectiveConfig(local: settings.ai, team: profile.aiRouting)
        // One engine for the whole batch: the recognizer check and the service agree.
        let engine = defaultTranscriptionEngine
        let languages = languages ?? projectLanguages
        let transcription = transcription(engine: engine, spokenLocales: languages.spoken)
        let localPodcast = OnDevicePolicy.isEnabled(item: "podcast-exchanges", config: settings.ai)
        let podcastAnalysis = podcastAnalysis
        let editingDefaults = editingDefaults
        let podcastEditingSettings = podcastEditingSettings
        let generation = profileGeneration
        analysisTask = Task {
            await AIRunCapture.context.withValue(AIRunCapture()) {
            defer {
                // After a profile switch these flags belong to the new profile.
                if generation == profileGeneration {
                    isAnalyzing = false
                    refreshAll()
                    continueAnalysisStepBatch()
                }
            }
            // Why the last video failed, for the notice that outlives the run.
            var failureReason: String?
            // Steps a finished video went without: also worth saying.
            var gaps: [String] = []
            var signInProvider: String?
            var requests = capturedRequests ?? [:]
            // A restored plan is consumed by this run's capture, however the
            // run ends; only the duplicate prompt's Edit Plan… puts it back.
            let restoredAtStart = restoredAnalysisRequests.filter { id, _ in targets.contains { $0.id == id } }
            @MainActor func clearRestored() { dropRestoredAnalysisRequests(for: targets.map(\.id)) }
            do {
                for video in targets where requests[video.id] != nil {
                    let actual = try await Task.detached(priority: .utility) {
                        try SourceIdentityCache.shared.fingerprint(of: video.url, force: true)
                    }.value
                    if duplicatePolicy == .missingOnly, requests[video.id]?.sourceIdentity != actual {
                        throw ScriptError.invalid("The source file changed. Start Analyze again to capture its new inputs.")
                    }
                    requests[video.id]?.sourceIdentity = actual
                }
                for video in targets where requests[video.id] == nil {
                    // Each capture reads self.database and may write the video's type.
                    guard generation == profileGeneration else { throw CancellationError() }
                    requests[video.id] = try await captureAnalysisRequest(video: video, plan: restoredAnalysisRequests[video.id].map { saved in
                            var plan = capturedPlan
                            plan.includeFightScoring = saved.plan.includeFightScoring
                            return plan
                        } ?? capturedPlan,
                        profile: profile, config: capturedConfig, podcast: podcastEditingSettings,
                        language: ProjectLanguageResolver.transcriptionLanguage(for: video, languages: languages),
                        spokenLocales: languages.spoken, resolveType: true)
                }
            } catch {
                guard generation == profileGeneration else { return }
                analyzingVideoIDs = []
                clearRestored()
                presentError("Could not capture analysis settings", error)
                return
            }
            guard generation == profileGeneration else { return }
            clearRestored()
            guard !Task.isCancelled else { analyzingVideoIDs = []; return }
            guard await publishAnalysisPreviews(requests, generation: generation) else { return }
            var readinessReported = false
            // Every request is now immutable, including the one-shot values.
            // This precedes even reading an interrupted checkpoint below.
            AnalysisRequest.consumeOneShotDefaults(.standard)
            // People first seen anywhere in this batch are reviewed once at
            // the end; each video's input identities remain its captured set.
            var newPeople: [DetectedNewPerson] = []
            var renameSuggestions: [RenameSuggestion] = []
            let runStarted = ContinuousClock.now
            var analyzed = 0, failed = 0, skipped = 0
            for (index, video) in targets.enumerated() {
                if Task.isCancelled || generation != profileGeneration { break }
                analyzingVideoIDs = Set(targets[index...].map(\.id))
                AIRunCapture.current?.reset()
                var video = video
                let base = Double(index) / Double(targets.count)
                let span = 1.0 / Double(targets.count)
                // An interrupted run of this video carries on from its
                // checkpoint, under the settings it started with; anything
                // else starts a checkpoint of its own.
                guard var request = requests[video.id] else { continue }
                var checkpoint: AnalysisCheckpoint
                var stopped = analysisCheckpoints[video.id]
                if stopped == nil { stopped = (try? await database.fetchAnalysisCheckpoint(videoID: video.id)) ?? nil }
                if Task.isCancelled || generation != profileGeneration { break }
                if let stopped {
                    checkpoint = stopped
                    if let saved = stopped.request, saved.sourceIdentity != request.sourceIdentity {
                        appendLog(\.analysisLog, ["\(video.filename): source file changed; choose Start Over instead of resuming."])
                        failed += 1
                        continue
                    }
                    request = stopped.request ?? request
                    if stopped.request == nil {
                        request.plan = stopped.plan
                        // Old checkpoints predate full requests. Preserve their
                        // explicit provider/model overrides as the old runner did.
                        let routing = AIService(config: capturedConfig)
                        for task in Array(request.routing.keys) {
                            let primary = await routing.resolveProviderModel(task: task,
                                provider: stopped.plan.provider, model: stopped.plan.model)
                            request.routing[task] = [.init(provider: primary.provider, model: primary.model)]
                                + (request.routing[task] ?? []).filter { $0.provider != primary.provider }
                        }
                    }
                    checkpoint.request = request
                    checkpoint.lastError = nil
                    appendLog(\.analysisLog, ["\(video.filename): resuming the analysis stopped at \(stopped.percent)%"
                        + (stopped.stage.isEmpty ? "" : " (\(stopped.stage))") + " — keeping the settings of that run"])
                } else {
                    checkpoint = AnalysisCheckpoint(videoID: video.id, startedAt: .now, updatedAt: .now,
                                                    runName: "", plan: request.plan, request: request)
                }
                // The recognizer check uses the request that will run (a
                // resumed checkpoint keeps its own languages) and is skipped
                // when a pinned or existing transcript is reused.
                if !engine.isCloud, request.requestedPasses.contains("transcript"), request.transcriptKey == nil,
                   !TranscriptionLanguageRules.transcriptUsable(rows: (try? await database.fetchTranscripts(videoID: video.id)) ?? [], video: video) {
                    do {
                        // A language the user chose for the file is the only recognizer it uses.
                        let chosen = video.languageSource == VideoLanguage.Source.user.rawValue && !request.language.isEmpty
                        try await requireProjectRecognizers(languages: ProjectLanguages(
                            spoken: ProjectLanguageResolver.unique((chosen ? [] : request.spokenLocales ?? []) + [request.language])))
                    } catch is CancellationError {
                        break
                    } catch {
                        guard generation == profileGeneration else { break }
                        failed += 1
                        appendLog(\.analysisLog, ["\(video.filename): \(error.userMessage)"])
                        if !readinessReported {
                            readinessReported = true
                            presentError("Languages are not ready", error)
                        }
                        continue
                    }
                }
                if stopped == nil {
                    let runs = (try? await database.fetchAnalysisRuns()) ?? analysisRuns
                    let passes = (try? await database.fetchAnalysisPasses()) ?? analysisPasses
                    if Task.isCancelled || generation != profileGeneration { break }
                    if let duplicate = AnalysisDuplicates.duplicate(videoID: video.id, request: request, runs: runs, passes: passes) {
                        if targets.count > 1 && duplicatePolicy == .ask {
                            skipped += 1
                            analysisProgress = base + span
                            analysisStage = "\(analyzed) analyzed, \(skipped) skipped as up to date"
                            appendLog(\.analysisLog, ["\(video.filename): skipped as up to date"])
                            continue
                        }
                        let coverageScenes = (try? await database.fetchScenes(videoID: video.id, scope: .history)) ?? []
                        let coveragePeople = (try? await database.fetchVideoPeople(videoID: video.id)) ?? []
                        let coverageTranscript = (try? await database.fetchTranscripts(videoID: video.id, transcriptionKey: request.transcriptKey)) ?? []
                        let qaCount = coverageScenes.count { $0.runID == duplicate.id && $0.tags.contains("q&a") }
                        let missing = AnalysisDuplicates.missingPasses(request: request, run: duplicate, passes: passes,
                            qaCount: qaCount,
                            peopleCount: coveragePeople.count,
                            hasTranscript: TranscriptionLanguageRules.transcriptUsable(rows: coverageTranscript, video: video))
                        guard generation == profileGeneration else { return }
                        if duplicatePolicy == .ask {
                            restoredAnalysisRequests[video.id] = restoredAtStart[video.id]
                            pendingAnalysisDuplicate = AnalysisDuplicatePrompt(video: video, request: request, run: duplicate, missingPasses: missing,
                                noExchangesFound: request.requestedPasses.contains("exchanges") && !missing.contains("exchanges") && qaCount == 0)
                            analyzingVideoIDs = []
                            return
                        }
                        // Missing-steps runs fill a matching batch's missing
                        // passes; with none missing the batch is run again.
                        if duplicatePolicy == .missingOnly || (duplicatePolicy == .missingElseRun && !missing.isEmpty) {
                            do {
                                try await runMissingAnalysisPasses(video: video, request: request, run: duplicate, missing: missing,
                                                                   transcription: transcription)
                                analyzed += 1
                            } catch is CancellationError {
                                break
                            } catch {
                                guard generation == profileGeneration else { break }
                                failed += 1
                                appendLog(\.analysisLog, ["\(video.filename): \(error.userMessage)"])
                            }
                            continue
                        }
                    }
                }
                if Task.isCancelled || generation != profileGeneration { break }
                let plan = checkpoint.plan
                var instructions = plan.instructions
                if !plan.requiredPeopleKeys.isEmpty {
                    instructions = "HARD FILTER: Only include time ranges where ALL of these people are on screen together with more than half of their body visible: "
                        + plan.requiredPeopleKeys.joined(separator: ", ") + ".\n" + instructions
                }
                let sampleInterval = plan.sampleInterval
                let detectPeople = plan.detectPeople
                let autoZoomUnframed = plan.autoZoomUnframed
                let breakdownTags = plan.breakdownTags
                let smartSampling = plan.smartSampling
                let includeTranscript = plan.includeTranscript
                let includeFightScoring = plan.includeFightScoring
                let requiredPeopleKeys = plan.requiredPeopleKeys
                let provider = plan.provider
                let model = plan.model
                let trimRange: (start: Double, end: Double)? = plan.trimRange.flatMap {
                    $0.count == 2 && $0[1] > $0[0] ? (start: $0[0], end: $0[1]) : nil
                }
                do {
                    let profile = try await analysisProfile(for: request, current: profile)
                    let localPodcast = request.onDevice["podcast-exchanges"] ?? localPodcast
                    let podcastEditingSettings = AISettingsJSON.decode(PodcastSettings.self, request.podcastJSON) ?? podcastEditingSettings
                    let language = request.language
                    video.videoType = request.videoType
                    try await AnalysisRequestContext.$current.withValue(request) {
                    // A resume, a podcast and a talking head never read the cuts.
                    let wantsCuts = checkpoint.runID == nil && video.type?.usesPodcastPass != true
                        && !SmartSampling.skipsDensePass(video.type) && smartSampling && SmartSampling.appliesTo(duration: video.duration, customInterval: sampleInterval,
                                                                              trimmed: trimRange != nil, nativeVideo: false)
                    let cuts = wantsCuts ? await cachedDetectors(for: video)?.cuts : nil
                    let notes = request.notes.enumerated().map {
                        VideoNote(id: Int64($0.offset), videoID: video.id, atTime: $0.element.at, note: $0.element.note)
                    }
                    if !notes.isEmpty {
                        appendLog(\.analysisLog, ["\(video.filename): applying \(notes.count) timestamped note(s)"])
                    }
                    // Resolve portable captured identities to local IDs.
                    let currentPeople = (try? await database.fetchPeople()) ?? []
                    let knownPeople = request.resolvedPeople(current: currentPeople)
                    let markers = request.resolvedMarkers(videoID: video.id, people: knownPeople)
                    // Counted from the DB right before the run, so mid-batch
                    // additions are seen and the v-counter never repeats.
                    let existingBatches = ((try? await database.fetchAnalysisRuns()) ?? [])
                        .count { $0.videoID == video.id }
                    let runName = checkpoint.runName.isEmpty
                        ? Self.analysisRunName(for: video, existingBatchCount: existingBatches)
                            + (trimRange.map { " (\($0.start.timecode)–\($0.end.timecode))" } ?? "")
                        : checkpoint.runName
                    checkpoint.runName = runName
                    guard generation == profileGeneration, !Task.isCancelled else { throw CancellationError() }
                    await startAnalysisCheckpoint(checkpoint)
                    let videoID = video.id
                    let progress: @Sendable (Double, String) -> Void = { fraction, stage in
                        Task { @MainActor in
                            // A tick queued before the run finished or stopped
                            // must not put its stage back over "done"/"stopped".
                            guard generation == self.profileGeneration, self.isAnalyzing,
                                  self.analyzingVideoIDs.contains(videoID) else { return }
                            self.analysisProgress = base + span * fraction
                            self.analysisStage = stage
                            // Where the run is, for the resume prompt —
                            // written when the stage changes, not per tick.
                            if AnalysisCheckpoint.isNewStage(stage, after: self.analysisCheckpoints[videoID]?.stage) {
                                await self.updateAnalysisCheckpoint(videoID: videoID) {
                                    $0.stage = stage
                                    $0.fraction = fraction
                                }
                            }
                        }
                    }
                    let runID: Int64?
                    let videoNewPeople: [DetectedNewPerson]
                    let suggestedFilename: String?
                    if let savedRunID = checkpoint.runID {
                        appendLog(\.analysisLog, ["\(video.filename): the analyze batch was saved before the stop — finishing the remaining steps"])
                        runID = savedRunID
                        videoNewPeople = checkpoint.newPeople
                        suggestedFilename = checkpoint.suggestedFilename
                    } else if video.type?.usesPodcastPass == true {
                        let result = try await podcastAnalysis.analyze(
                            video: video, profile: profile, database: database,
                            runName: runName, provider: provider, model: model,
                            // The captured project language also applies to podcasts.
                            languageCode: language, analyzer: analyzer,
                            transcription: transcription,
                            highlightThreshold: podcastEditingSettings.highlightThreshold,
                            holdSeconds: podcastEditingSettings.speakerHoldSeconds,
                            log: logSink(\.analysisLog), progress: progress, useLocal: localPodcast,
                            capturedSettings: podcastEditingSettings,
                            checkpointing: PodcastCheckpointing(resume: checkpoint.podcast) { state in
                                guard await generation == self.profileGeneration else { return }
                                await self.updateAnalysisCheckpoint(videoID: videoID) { $0.podcast = state }
                            })
                        runID = result.runID
                        videoNewPeople = result.newPeople
                        suggestedFilename = result.suggestedFilename
                        guard generation == profileGeneration else { throw CancellationError() }
                        enqueueAutoTranslation(videoID: video.id)
                    } else {
                        // The people pass runs first, as it does for podcasts:
                        // the roster lands on the video with portraits and VIP
                        // flags, and the tagging prompt then sees everyone in
                        // the footage as a known person.
                        var scenePeople = knownPeople
                        var peoplePassNew: [DetectedNewPerson] = []
                        var peoplePassFilename: String?
                        if detectPeople {
                            if checkpoint.peoplePassDone == true {
                                appendLog(\.analysisLog, ["\(video.filename): the people pass is already done — reusing its roster"])
                                peoplePassNew = checkpoint.newPeople
                                peoplePassFilename = checkpoint.suggestedFilename
                            } else {
                                progress(0.03, "detecting people")
                                let peopleBefore = Set(currentPeople.map(\.key))
                                let people = try await analyzer.detectPeopleOnly(
                                    video: video, profile: profile, database: database,
                                    provider: provider, model: model,
                                    speakerHoldSeconds: editingDefaults.podcast.speakerHoldSeconds,
                                    remapSpeakers: { [self] in
                                        guard generation == profileGeneration, self.database === database else { throw CancellationError() }
                                        _ = try await mapSpeakersAgain(video: video)
                                    }, log: logSink(\.analysisLog))
                                let found = people.roster.filter { !peopleBefore.contains($0.key) }.map {
                                    DetectedNewPerson(key: $0.key, descriptor: $0.descriptor,
                                                      suggestedName: $0.name.isEmpty ? people.suggestedNames[$0.key] : $0.name,
                                                      videoURL: video.url, videoFilename: video.filename,
                                                      sampleTime: $0.portraitAt)
                                }
                                let filename = people.suggestedFilename
                                peoplePassNew = found
                                peoplePassFilename = filename
                                guard generation == profileGeneration, !Task.isCancelled else { throw CancellationError() }
                                checkpoint = await updateAnalysisCheckpoint(videoID: videoID) {
                                    $0.peoplePassDone = true
                                    $0.newPeople = found
                                    $0.suggestedFilename = filename
                                } ?? checkpoint
                            }
                            guard generation == profileGeneration, !Task.isCancelled else { throw CancellationError() }
                            // Everyone the pass found, captured identities included.
                            let registry = (try? await database.fetchPeople()) ?? []
                            let rosterKeys = Set(((try? await database.fetchVideoPeople(videoID: video.id)) ?? []).map(\.key))
                            let captured = Set(scenePeople.map(\.key))
                            scenePeople += registry.filter { rosterKeys.contains($0.key) && !captured.contains($0.key) }
                        }
                        let result = try await analyzer.analyzeVisual(
                            video: video, profile: profile, database: database,
                            runName: runName, provider: provider, model: model,
                            instructions: instructions, notes: notes,
                            knownPeople: scenePeople,
                            personMarkers: markers,
                            detectPeople: detectPeople,
                            autoZoomUnframed: autoZoomUnframed,
                            breakdownTags: breakdownTags,
                            trimRange: trimRange,
                            sampleInterval: sampleInterval,
                            smartSampling: smartSampling,
                            cuts: cuts,
                            force: true,
                            checkpointing: AnalysisCheckpointing(resume: checkpoint.visual, save: { state in
                                guard await generation == self.profileGeneration else { return }
                                await self.updateAnalysisCheckpoint(videoID: videoID) { $0.visual = state }
                            }, saved: { [peoplePassNew, peoplePassFilename] savedRunID, visualNew, visualFilename in
                                // A stop in the post-passes resumes from the saved batch.
                                guard await generation == self.profileGeneration else { return }
                                let merged = DetectedPeopleMerge.merged(pass: peoplePassNew, visual: visualNew)
                                await self.updateAnalysisCheckpoint(videoID: videoID) {
                                    $0.runID = savedRunID
                                    $0.newPeople = merged
                                    $0.suggestedFilename = peoplePassFilename ?? visualFilename
                                    $0.dropPhaseResults()
                                }
                            }),
                            log: logSink(\.analysisLog), progress: progress)
                        runID = result.runID
                        videoNewPeople = DetectedPeopleMerge.merged(pass: peoplePassNew, visual: result.newPeople)
                        suggestedFilename = peoplePassFilename ?? result.suggestedFilename
                    }
                    // Checkpoints and stages below write through the current profile.
                    guard generation == profileGeneration else { throw CancellationError() }
                    if checkpoint.runID == nil {
                        // The batch is on disk: from here only the later
                        // stages remain, so the phase results can go.
                        checkpoint = await updateAnalysisCheckpoint(videoID: videoID) {
                            $0.runID = runID
                            $0.newPeople = videoNewPeople
                            $0.suggestedFilename = suggestedFilename
                            $0.dropPhaseResults()
                            $0.podcast = nil
                        } ?? checkpoint
                    }
                    if let runID, checkpoint.runID == runID, !checkpoint.transcriptDone, !checkpoint.fightScoringDone {
                        let savedRun = try await database.fetchAnalysisRuns().first { $0.id == runID }
                        let savedSettings = AISettingsJSON.decode(AnalysisRunSettings.self, savedRun?.settingsJSON)
                        let pipeline = savedSettings?.pipeline
                        try await database.saveAnalysisSettings(id: runID, settings: AnalysisRunSettings(
                            instructions: instructions, sampleInterval: sampleInterval ?? 0,
                            includeTranscript: includeTranscript || video.type?.usesPodcastPass == true,
                            language: video.type?.usesPodcastPass == true && video.languageSource != VideoLanguage.Source.user.rawValue ? "" : language,
                            detectPeople: detectPeople, autoZoomUnframed: autoZoomUnframed, breakdownTags: breakdownTags,
                            smartSampling: smartSampling,
                            trimRange: trimRange.map { [$0.start, $0.end] }, notes: notes.map { AnalysisRunNote(at: $0.atTime, note: $0.note) },
                            provider: provider, model: model, videoPath: video.path, sourcePeople: requiredPeopleKeys, sourceProfile: profile.profileName, pipeline: pipeline,
                            transcriptionKey: savedSettings?.transcriptionKey))
                    }
                    let pendingKeys = Set(newPeople.map(\.key))
                    newPeople.append(contentsOf: videoNewPeople.filter { !pendingKeys.contains($0.key) })
                    if detectPeople || video.type?.usesPodcastPass == true,
                       let roster = try? await database.fetchVideoPeople(videoID: video.id) {
                        guard generation == profileGeneration else { throw CancellationError() }
                        await refreshPersonRecords(roster: roster, existingPeople: knownPeople)
                        guard generation == profileGeneration else { throw CancellationError() }
                    }
                    if let suggestedFilename {
                        renameSuggestions.append(RenameSuggestion(videoID: video.id,
                                                                  currentFilename: video.filename,
                                                                  suggestedName: suggestedFilename))
                    }
                    if includeTranscript && video.type?.usesPodcastPass != true && !checkpoint.transcriptDone {
                        // A transcript failure shouldn't undo a good analysis
                        // — log it and keep going.
                        do {
                            let existing = (try? await database.fetchTranscripts(videoID: video.id)) ?? []
                            guard generation == profileGeneration else { throw CancellationError() }
                            if !TranscriptionLanguageRules.transcriptUsable(rows: existing, video: video) {
                                analysisStage = "transcribing"
                                let made = try await transcription.transcribe(
                                    video: video, database: database,
                                    languageCode: language,
                                    log: logSink(\.analysisLog))
                                guard generation == profileGeneration else { throw CancellationError() }
                                // A pin on an older set would keep showing it and feed the speaker map.
                                try? await database.activateUsedTranscription(videoID: video.id, key: made.transcriptionKey)
                                guard generation == profileGeneration else { throw CancellationError() }
                                appendLog(\.analysisLog, ["\(video.filename): transcript saved"])
                                enqueueAutoTranslation(videoID: video.id)
                            } else {
                                appendLog(\.analysisLog, ["\(video.filename): already has a transcript — keeping it"])
                            }
                            if let runID {
                                try? await database.markAnalysisRunTranscribed(id: runID)
                            }
                            guard generation == profileGeneration else { throw CancellationError() }
                            // Any footage with people and speech gets the podcast
                            // pass's speaker map too: who speaks when, where they
                            // sit, so the Wizard can frame one person at a time.
                            try await mapTranscriptSpeakers(video: video, database: database,
                                                            holdSeconds: podcastEditingSettings.speakerHoldSeconds,
                                                            log: logSink(\.analysisLog)) { analysisStage = "mapping speakers" }
                            guard generation == profileGeneration else { throw CancellationError() }
                            await updateAnalysisCheckpoint(videoID: videoID) { $0.transcriptDone = true }
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            guard generation == profileGeneration else { throw CancellationError() }
                            appendLog(\.analysisLog, ["\(video.filename): transcription failed — \(error.userMessage)"])
                            gaps.append("\(video.filename): no transcript. \(error.userMessage)")
                        }
                    }
                    // Fight scoring: dense pass over the fight scenes so the
                    // pace/winning graphs light up right after analysis.
                    if includeFightScoring && !checkpoint.fightScoringDone {
                        do {
                            guard generation == profileGeneration else { throw CancellationError() }
                            analysisStage = "scoring fight action"
                            let scoreRunKey = try await database.fetchAnalysisRuns().first { $0.id == runID }?.runKey
                            _ = try await analyzer.scoreFightAction(
                                video: video, profile: profile, database: database,
                                provider: provider, model: model, runKey: scoreRunKey,
                                log: logSink(\.analysisLog))
                            guard generation == profileGeneration else { throw CancellationError() }
                            await updateAnalysisCheckpoint(videoID: videoID) { $0.fightScoringDone = true }
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            guard generation == profileGeneration else { throw CancellationError() }
                            appendLog(\.analysisLog, ["\(video.filename): fight scoring failed — \(error.userMessage)"])
                            gaps.append("\(video.filename): no fight scores. \(error.userMessage)")
                        }
                    }
                    if let runID { try await database.updateAnalysisModels(id: runID) }
                    guard generation == profileGeneration else { throw CancellationError() }
                    // Faces for text to keep clear of, so renders need not look
                    // for them (docs/Text-Avoidance-Plan.md). Never fails the run.
                    analysisStage = "finding faces"
                    _ = await SourceFaces.track(videoID: video.id, url: video.url, database: database,
                                                log: logSink(\.analysisLog))
                    try Task.checkCancellation()
                    if let note = AnalysisCheckpoint.leftOutNote(analysisCheckpoints[videoID]?.leftOut) {
                        gaps.append("\(video.filename): \(note)")
                    }
                    await clearAnalysisCheckpoint(videoID: videoID)
                    analyzed += 1
                    appendLog(\.analysisLog, ["\(video.filename): done"])
                    }
                } catch is CancellationError {
                    break
                } catch let error as AIError {
                    guard generation == profileGeneration else { break }
                    failed += 1
                    appendLog(\.analysisLog, ["\(video.filename): \(error)"])
                    let message = "\(error)"
                    logEvent("error", "Analysis of \(video.filename) failed: \(message)")
                    await updateAnalysisCheckpoint(videoID: video.id) { $0.lastError = message }
                    failureReason = message
                    if case .quotaExhausted = error {
                        appendLog(\.analysisLog, ["Quota exhausted — stopping the run."])
                        break
                    }
                    // The next video would meet the same refusal.
                    if case .notAuthenticated(let provider, _) = error {
                        signInProvider = provider
                        appendLog(\.analysisLog, ["\(AICatalog.provider(provider)?.label ?? provider) needs a new sign-in — stopping the run."])
                        break
                    }
                } catch {
                    guard generation == profileGeneration else { break }
                    failed += 1
                    appendLog(\.analysisLog, ["\(video.filename): \(error.userMessage)"])
                    let message = error.userMessage
                    failureReason = message
                    await updateAnalysisCheckpoint(videoID: video.id) { $0.lastError = message }
                }
            }
            // The run's video ids, stage and notice belong to the profile it started in.
            guard generation == profileGeneration else { return }
            analyzingVideoIDs = []
            let elapsed = runStarted.duration(to: .now).seconds
            let clock = String(format: "%d:%02d", Int(elapsed) / 60, Int(elapsed) % 60)
            if Task.isCancelled {
                let unfinished = targets.filter { analysisCheckpoints[$0.id] != nil }
                if !unfinished.isEmpty {
                    appendLog(\.analysisLog, ["Analysis stopped — \(unfinished.map(\.filename).joined(separator: ", ")) can resume from here: select and Analyze again."])
                }
                appendLog(\.analysisLog, ["Analysis stopped."])
                analysisStage = "stopped"
                analysisCompletion = AnalysisCompletion(summary: "Analysis stopped after \(clock) — \(analyzed) of \(targets.count) video\(targets.count == 1 ? "" : "s") finished.", failed: failed, stopped: true)
            } else {
                analysisProgress = 1
                analysisStage = "done"
                let names = targets.count == 1 ? targets[0].filename : "\(analyzed) of \(targets.count) videos"
                analysisCompletion = AnalysisCompletion(
                    summary: targets.count > 1 ? "\(analyzed) analyzed, \(skipped) skipped as up to date" + (failed > 0 ? ", \(failed) failed" : "") : failed == 0 ? "Analyzed \(names) in \(clock). Scenes and people are ready on the Scenes screen."
                        : "Analyzed \(names) in \(clock); \(failed) did not finish. Analyze again to carry on where it stopped.",
                    failed: failed, stopped: false,
                    reason: failed > 0 ? failureReason : gaps.isEmpty ? nil : gaps.joined(separator: " · "), signInProvider: signInProvider)
            }
            if !newPeople.isEmpty {
                pendingPeopleReview = PeopleReviewRequest(people: newPeople)
            }
            // Presented via its own sheet — it waits behind the people
            // review when both exist.
            if !renameSuggestions.isEmpty {
                pendingRenameReview = RenameReviewRequest(suggestions: renameSuggestions)
            }
        }
        }
    }

    func cancelAnalysis() {
        analysisTask?.cancel()
    }

    /// The duplicate prompt's `onDismiss`: AppKit can drop a sheet presented
    /// while another is still detaching, so Edit Plan… hands off from here.
    func analysisDuplicateDidDismiss() {
        guard let video = analysisDuplicateOpensPlan else { return }
        analysisDuplicateOpensPlan = nil
        requestedSection = .analyze
        pendingAnalyzeSetup = video
    }

    // MARK: - Automatic caption translation


    func enqueueAutoTranslation(videoID: Int64) {
        guard !editingDefaults.podcast.autoTranslateLanguage.isEmpty, !autoTranslateQueue.contains(videoID) else { return }
        autoTranslateQueue.append(videoID)
    }

    /// The transcript editor's Add Translation: the whole set into each
    /// language. Lines corrected by hand are kept.
    func addTranscriptTranslations(videoID: Int64, transcriptionKey: String, languages: [String]) {
        guard !languages.isEmpty, !transcriptionKey.isEmpty else { return }
        let subject = "\(videoID):\(transcriptionKey)"
        transcriptTranslationAdds[subject] = ProjectLanguageResolver.unique((transcriptTranslationAdds[subject] ?? []) + languages)
        startTranscriptTranslation(videoID: videoID, transcriptionKey: transcriptionKey, title: "Translate Transcript")
    }

    /// Edits refresh every existing language, even when automatic translation is off.
    func enqueueAutoTranslation(videoID: Int64, transcriptionKey: String, rowIDs: [Int64]) {
        guard !rowIDs.isEmpty else { return }
        transcriptTranslationEdits["\(videoID):\(transcriptionKey)", default: []].formUnion(rowIDs)
        startTranscriptTranslation(videoID: videoID, transcriptionKey: transcriptionKey, title: "Refresh Transcript Translations")
    }

    /// One worker per transcript set does both: new languages first, then
    /// the lines edited since. Requests made while it runs join it (the
    /// job list keeps one job per set), so none is lost.
    private func startTranscriptTranslation(videoID: Int64, transcriptionKey: String, title: String) {
        guard let database else { return }
        let subject = "\(videoID):\(transcriptionKey)"
        let generation = profileGeneration
        let ai = ai
        jobs.start(.transcriptTranslation, title: title, project: activeProject,
                   profileGeneration: generation, subjectID: subject) { [self] log in
            defer {
                if generation == profileGeneration {
                    transcriptTranslationEdits[subject] = nil
                    transcriptTranslationAdds[subject] = nil
                }
            }
            while true {
                try Task.checkCancellation()
                guard generation == profileGeneration else { throw CancellationError() }
                let added = transcriptTranslationAdds.removeValue(forKey: subject) ?? []
                let ids = added.isEmpty ? transcriptTranslationEdits.removeValue(forKey: subject) ?? [] : []
                guard !added.isEmpty || !ids.isEmpty else { break }
                let rows = try await database.fetchTranscripts(videoID: videoID, transcriptionKey: transcriptionKey)
                if !added.isEmpty {
                    // The whole set as it reads now, so the pass includes edits applied so far.
                    let originals = rows.filter { !$0.isTranslation }
                    // Never into the set's own spoken language (SameLanguageTranslations).
                    for language in SameLanguageTranslations.translationLanguages(added, spoken: originals.first?.language) {
                        try Task.checkCancellation()
                        log("Translating \(originals.count) lines into \(DubLanguageChoices.name(language))…")
                        _ = try await TranscriptTranslator.translateBatched(videoID: videoID, originals: originals,
                            target: language, ai: ai, database: database, log: { log($0) })
                    }
                } else {
                    let originals = rows.filter { !$0.isTranslation && ids.contains($0.id) }
                    let languages = Set(rows.filter(\.isTranslation).map(\.language)).sorted()
                    for language in languages {
                        log("Refreshing edited lines in \(language)…")
                        _ = try await TranscriptTranslator.translateBatched(videoID: videoID, originals: originals,
                            target: language, ai: ai, database: database, log: { log($0) })
                    }
                }
                guard generation == profileGeneration else { throw CancellationError() }
                transcriptEdited(videoID: videoID)
            }
            log("Transcript translations up to date.")
            return nil
        }
    }

    /// The head of the queue, claimed for one runner; nil while another
    /// claim stands or the queue is empty. Synchronous on the main actor,
    /// so overlapping runners cannot both take it.
    func claimAutoTranslation() -> Int64? {
        guard autoTranslateInFlight == nil, let videoID = autoTranslateQueue.first else { return nil }
        autoTranslateInFlight = videoID
        return videoID
    }

    /// A claimed video is done (translated, skipped or failed): drop it.
    /// A stale claim — the profile changed underneath — is ignored.
    func finishAutoTranslation(videoID: Int64) {
        guard autoTranslateInFlight == videoID else { return }
        autoTranslateInFlight = nil
        autoTranslateQueue.removeAll { $0 == videoID }
    }

    /// Give a claim back without dropping the video (the runner went away).
    func releaseAutoTranslation(videoID: Int64) {
        if autoTranslateInFlight == videoID { autoTranslateInFlight = nil }
    }

    // MARK: - Analysis checkpoints

    /// Record the start of a video's run; every later change goes through
    /// `updateAnalysisCheckpoint`.
    private func startAnalysisCheckpoint(_ checkpoint: AnalysisCheckpoint) async {
        analysisCheckpoints[checkpoint.videoID] = checkpoint
        try? await database?.saveAnalysisCheckpoint(checkpoint)
    }

    /// Apply a change to a video's checkpoint and write it through. The
    /// in-memory copy is updated before the write, so callers on the main
    /// actor never see a stale row between two updates.
    @discardableResult
    func updateAnalysisCheckpoint(videoID: Int64,
                                  _ mutate: @Sendable (inout AnalysisCheckpoint) -> Void) async -> AnalysisCheckpoint? {
        guard var checkpoint = analysisCheckpoints[videoID] else { return nil }
        mutate(&checkpoint)
        checkpoint.updatedAt = .now
        analysisCheckpoints[videoID] = checkpoint
        try? await database?.saveAnalysisCheckpoint(checkpoint)
        return checkpoint
    }

    private func clearAnalysisCheckpoint(videoID: Int64) async {
        analysisCheckpoints[videoID] = nil
        try? await database?.deleteAnalysisCheckpoint(videoID: videoID)
    }

    /// The user chose to start these videos over: forget where their
    /// interrupted runs got to.
    func discardAnalysisCheckpoints(videoIDs: [Int64]) async {
        for videoID in videoIDs { await clearAnalysisCheckpoint(videoID: videoID) }
    }

    /// A transcript-only file (Talking Head) never resumes an interrupted
    /// analysis, so its checkpoint goes when it is re-typed or transcribed;
    /// left, Sources calls it Unfinished and Analyze offers to resume it.
    /// The live record's type decides, else the one given.
    func dropTranscriptOnlyCheckpoints(_ given: [VideoRecord]) {
        let stale = given.map { video in videos.first { $0.id == video.id } ?? video }
            .filter { $0.type?.transcriptOnly == true && analysisCheckpoints[$0.id] != nil
                && !(isAnalyzing && analyzingVideoIDs.contains($0.id)) }
            .map(\.id)
        guard !stale.isEmpty else { return }
        // Gone at once, so a caller reading the checkpoints next sees it; the row follows.
        for id in stale { analysisCheckpoints[id] = nil }
        let generation = profileGeneration
        let database = database
        Task {
            guard generation == profileGeneration, self.database === database else { return }
            for id in stale { try? await database?.deleteAnalysisCheckpoint(videoID: id) }
        }
    }

    // MARK: - Analyze batches

    /// Forget restored plans (Edit & Re-run) for these videos. Restoring one
    /// wrote the one-shot defaults (trim, required people, notes); they go
    /// with it, or the next analysis would inherit them.
    func dropRestoredAnalysisRequests(for videoIDs: [Int64]) {
        let restored = videoIDs.filter { restoredAnalysisRequests[$0] != nil }
        guard !restored.isEmpty else { return }
        for id in restored { restoredAnalysisRequests[id] = nil }
        AnalysisRequest.consumeOneShotDefaults(.standard)
    }

    /// Load a past batch's options back into the analysis settings and route
    /// to the Analyze tab with the plan sheet open — edit, then re-run.
    func reanalyzeBatch(_ run: AnalysisRun) {
        guard let video = videos.first(where: { $0.id == run.videoID }) else {
            presentError("The source video for this analyze batch is no longer in the library.")
            return
        }
        // The plan's Start could not run: nothing is restored for it.
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        guard !isAnalyzing else { presentError("An analysis is already running. Edit & Re-run once it finishes."); return }
        if let request = AISettingsJSON.decode(AnalysisRequest.self, run.requestJSON) {
            restoredAnalysisRequests[video.id] = request
            request.restorePlan(to: .standard)
            pendingAnalyzeSetup = video
            requestedSection = .analyze
            return
        }
        let defaults = UserDefaults.standard
        defaults.set(run.instructions, forKey: "analysis.instructions")
        defaults.set(run.sampleInterval, forKey: "analysis.sampleInterval")
        defaults.set(run.hasTranscript, forKey: "analysis.includeTranscript")
        if let provider = run.provider {
            settings.ai.tasks["analysis"] = provider
            if let model = run.model { settings.ai.taskModels["analysis"] = model }
            saveSettings()
        }
        pendingAnalyzeSetup = video
        requestedSection = .analyze
    }

    func renameAnalysisRun(_ run: AnalysisRun, to rawName: String) {
        guard let database else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != run.name else { return }
        Task {
            do {
                try await database.renameAnalysisRun(id: run.id, name: name)
                await refreshAllNow()
            } catch {
                presentError("Could not rename the analyze batch", error)
            }
        }
    }

    /// Delete every analyze batch of the given videos, with their scenes,
    /// tags and grades; one refresh afterwards.
    func deleteAnalysisRuns(forVideos videoIDs: Set<Int64>) {
        guard let database else { return }
        let runs = analysisRuns.filter { videoIDs.contains($0.videoID) }
        guard !runs.isEmpty else { return }
        Task {
            do {
                for run in runs { try await database.deleteAnalysisRun(id: run.id) }
                appendLog(\.analysisLog, ["Removed \(runs.count) analyze batch(es) from \(videoIDs.count) video(s)"])
                await refreshAllNow()
            } catch {
                presentError("Could not remove the analyze batches", error)
            }
        }
    }

    /// Delete a batch with its scenes, tags, and grades.
    func deleteAnalysisRun(_ run: AnalysisRun) {
        guard let database else { return }
        Task {
            do {
                try await database.deleteAnalysisRun(id: run.id)
                await refreshAllNow()
            } catch {
                presentError("Could not delete the analyze batch", error)
            }
        }
    }

    // MARK: - People-only pass


    func videoPeople(for videoID: Int64) async -> [VideoPersonRecord] {
        guard let database else { return [] }
        let generation = profileGeneration
        let roster = (try? await database.fetchVideoPeople(videoID: videoID)) ?? []
        guard generation == profileGeneration, self.database === database else { return [] }
        for row in roster { personResearchVideoIDs[row.personID, default: []].insert(videoID) }
        return roster
    }

    /// Every video in the library this person is known from: the people
    /// pass's roster plus any scene tagged with them, in library order.
    func personVideos(_ person: PersonRecord) async -> [VideoRecord] {
        let generation = profileGeneration
        var ids = Set(scenes.filter { !$0.ignored && $0.tags.contains(person.tag) }.map(\.videoID))
        if let database, let roster = try? await database.fetchVideoIDs(personID: person.id) {
            ids.formUnion(roster)
        }
        guard generation == profileGeneration else { return [] }
        personResearchVideoIDs[person.id] = ids
        return videos.filter { ids.contains($0.id) }
    }

    /// The on-screen ranges the people pass recorded for this person in a
    /// video (empty when the pass only noted presence, or never ran).
    func personRanges(videoID: Int64, key: String) async -> [ScriptTimeRange] {
        guard let database,
              let ranges = try? await database.fetchVideoPeopleRanges(videoID: videoID)
        else { return [] }
        return ranges.first { $0.key == key }?.ranges ?? []
    }

    /// Seconds this person is on record as speaking in a video, from the
    /// podcast pass's speaker turns.
    func personSpeakingSeconds(videoID: Int64, key: String) async -> Double {
        guard let database, let turns = try? await database.fetchSpeakerTurns(videoID: videoID)
        else { return 0 }
        return turns.filter { $0.personKey == key }.reduce(0) { $0 + max(0, $1.end - $1.start) }
    }


    /// Detect people in several videos one after another, in the background:
    /// the caller (the analysis sheet) closes and the user keeps working while
    /// the status bar and the analysis log follow the run.
    /// Lay a whole file out in the Builder by a crop recipe at the playhead,
    /// from the file's speaker turns, tiles and roster.
    func composeVideo(_ video: VideoRecord, recipe kind: CropRecipe.Kind, highlightTalker: Bool) {
        compose(.video(video), video: video, recipe: kind, highlightTalker: highlightTalker)
    }

    /// Lay one scene out by a crop recipe: the same, over the scene's range.
    func composeScene(_ scene: SceneRecord, recipe kind: CropRecipe.Kind, highlightTalker: Bool) {
        guard let video = videos.first(where: { $0.id == scene.videoID }) else {
            presentError("The scene's file is not in this project.")
            return
        }
        compose(.scene(scene), video: video, recipe: kind, highlightTalker: highlightTalker)
    }

    private func compose(_ source: BuilderTimelineModel.ComposeSource, video: VideoRecord,
                         recipe kind: CropRecipe.Kind, highlightTalker: Bool) {
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        guard let database else { return }
        let name: String
        var range: ClosedRange<Double>?
        switch source {
        case .video: name = video.filename
        case .scene(let scene): name = "\(video.filename) \(scene.startTime.timecode)–\(scene.endTime.timecode)"; range = scene.startTime...scene.endTime
        }
        // Face sampling can take a while; the clips go only into the timeline
        // that was open when Compose was chosen.
        let generation = profileGeneration
        let timelineID = openTimelineID
        Task {
            do {
                let turns = try await database.fetchSpeakerTurns(videoID: video.id)
                var roster = try await database.fetchVideoPeople(videoID: video.id)
                var recipe = CropRecipe(kind: kind, highlightTalker: highlightTalker)
                // VIP focus follows the wizard's Pull back and Moves choices,
                // so a Builder compose frames like the wizard would.
                let defaults = UserDefaults.standard
                if defaults.object(forKey: "wizard.interviewZoom") != nil {
                    recipe.interviewZoom = min(1, max(0, defaults.double(forKey: "wizard.interviewZoom")))
                }
                recipe.interviewZoomMoves = defaults.bool(forKey: "wizard.interviewZoomMoves")
                recipe.interviewCuts = defaults.bool(forKey: "wizard.interviewCuts")
                recipe.interviewPunchIn = InterviewPunchIn(rawValue: defaults.string(forKey: "wizard.interviewPunchIn") ?? "") ?? .vip
                if kind == .interview {
                    // Faces at the shot starts, so the shots centre on where
                    // the people sit in this clip rather than at the portrait.
                    roster = await InterviewFaceSampling.refinedRoster(video: video, roster: roster,
                        range: range ?? 0...video.duration, turns: turns,
                        punchIn: recipe.interviewPunchIn, cuts: recipe.interviewCuts, log: logSink(\.analysisLog))
                }
                guard generation == profileGeneration, openTimelineID == timelineID else {
                    appendLog(\.analysisLog, ["Compose \(name) skipped: another timeline was opened meanwhile."])
                    return
                }
                let plan = try CropRecipePlanner.plan(recipe, video: video, range: range, turns: turns, roster: roster,
                                                      layouts: ScreenCropStore.all(),
                                                      canvasAspect: builder.document.renderSettings.aspectRatio)
                let result = builder.compose(plan, source: source, at: builder.playhead, highlightTalker: highlightTalker)
                appendLog(\.analysisLog, ["Composed \(name) as \(kind.name): \(result.clips.count) clip(s)"]
                    + plan.notes.map { "  " + $0 })
                if result.clips.isEmpty { presentError("The recipe placed nothing; the timeline has no room at the playhead.") }
            } catch {
                presentError("Compose \(name) as \(kind.name)", error)
            }
        }
    }

    /// One part of a video's analysis that can run again on its own, for
    /// instance with another model, without redoing the rest.
    enum AnalysisStage: String, CaseIterable, Sendable {
        /// Tagging for footage; the transcript-first pass for podcasts.
        case analysis
        /// The podcast pass: exchanges from a podcast or interview transcript.
        case exchanges
        case people
        /// The transcript itself (on-device; no model to pick).
        case transcript

        var title: String {
            switch self {
            case .analysis: "Video analysis"
            case .exchanges: "Podcast exchanges"
            case .people: "People detection"
            case .transcript: "Transcript"
            }
        }

        /// The routing task whose model the stage uses; nil when nothing is picked.
        var task: String? {
            switch self {
            case .analysis: "analysis"
            case .exchanges: "exchanges"
            case .people: "people"
            case .transcript: nil
            }
        }

        /// The stage behind a role name in the AI details sheet.
        static func forRole(_ role: String, podcast: Bool) -> AnalysisStage? {
            switch role {
            case "Tagging", "Video analysis": podcast ? .exchanges : .analysis
            case "Transcript", "Transcription": podcast ? .exchanges : .transcript
            case "Podcast exchanges": .exchanges
            case "People", "People detection": .people
            default: nil
            }
        }
    }

    /// The Sources pane's "Analyze (N steps)" footer: run only the steps a
    /// recording is missing. Scenes or exchanges need a new analyze batch,
    /// whose plan carries the other missing steps along (people, transcript,
    /// fight scoring); without a batch step, each step runs in place.
    func runMissingAnalysisSteps(_ steps: [AnalysisSteps.Step], video: VideoRecord) {
        guard !steps.isEmpty else { return }
        // Transcribing a Talking Head says who speaks; naming voices after
        // it would write over that.
        let steps = video.type?.transcriptOnly == true && steps.contains(.transcript) ? steps.filter { $0 != .speakerNames } : steps
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        if steps.contains(.speakerNames), steps.contains(where: \.needsBatch) {
            runMissingAnalysisSteps([video.id: steps], videos: [video], syncWhenDone: false)
            return
        }
        if steps.contains(where: \.needsBatch) {
            guard !isAnalyzing else { return }
            var plan = AnalysisRequest.capturePlan(defaults: .standard, singleVideo: true, provider: nil, model: nil,
                                                   includeFightScoring: steps.contains(.fightScore))
            plan.detectPeople = steps.contains(.people)
            plan.includeTranscript = steps.contains(.transcript)
            let generation = profileGeneration
            Task {
                do {
                    let request = try await captureAnalysisRequest(
                        video: video, plan: plan, profile: activeProfile, config: effectiveAIConfig,
                        podcast: podcastEditingSettings, language: transcriptionLanguage(for: video), resolveType: true)
                    guard await publishAnalysisPreviews([video.id: request], generation: generation) else { return }
                    analyze(videos: [video], includeFightScoring: steps.contains(.fightScore),
                            capturedRequests: [video.id: request], duplicatePolicy: .missingElseRun)
                } catch {
                    guard generation == profileGeneration else { return }
                    presentError("Could not capture analysis settings", error)
                }
            }
            return
        }
        if steps.contains(.people) { detectPeople(in: [video]) }
        // When the transcript step stops to ask which model, speaker names
        // wait for the answer: they belong to the transcript it makes.
        let namesSpeakers = steps.contains(.speakerNames)
        let asked = steps.contains(.transcript)
            && !requestTranscription(videos: [video], thenNameSpeakers: namesSpeakers)
        if steps.contains(.fightScore) { scoreFightAction(video: video) }
        if namesSpeakers, !asked { nameSpeakers(video: video) }
    }

    /// An in-place analysis step with the same visible Stop row as a manual map.
    /// `findingPeople` runs the People pass first when the video has never had
    /// one (a new transcript): without people there is nobody to name.
    func nameSpeakers(video: VideoRecord, findingPeople: Bool = false) {
        guard video.isPresent, !speakerMappingVideoIDs.contains(video.id) else { return }
        speakerMappingVideoIDs.insert(video.id)
        let generation = profileGeneration
        jobs.start(.mapSpeakers, title: "Name speakers — \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: String(video.id), cleanup: { [weak self] in
            guard let self, generation == self.profileGeneration else { return }
            self.speakerMappingVideoIDs.remove(video.id)
            self.continueAnalysisStepBatch()
        }) { [self] log in
            // A requested People/transcript step must save its inputs first.
            while isDetectingPeople || transcribingVideoIDs.contains(video.id) {
                try await Task.sleep(for: .milliseconds(100))
                guard generation == profileGeneration else { throw CancellationError() }
            }
            try Task.checkCancellation()
            if findingPeople, let database {
                // Another transcript's job may start a pass meanwhile (also
                // while this one reads): wait for it, then decide on what it
                // saved, with no wait between the last check and the start.
                var current: VideoRecord?
                while true {
                    while isDetectingPeople {
                        try await Task.sleep(for: .milliseconds(100))
                        guard generation == profileGeneration else { throw CancellationError() }
                    }
                    current = try await database.video(id: video.id)
                    if let found = current,
                       !SpeakerClusterNaming.needsPeople(rosterCount: try await database.fetchVideoPeople(videoID: video.id).count,
                                                         peopleDetectedAt: found.peopleDetectedAt) {
                        current = nil
                    }
                    guard generation == profileGeneration else { throw CancellationError() }
                    if !isDetectingPeople { break }
                }
                if let current {
                    log("Looking for the people in this video first…")
                    // The speakers are mapped right below, once.
                    _ = await detectPeopleInVideo(current, reportsFailure: false, remapsSpeakers: false)
                    try Task.checkCancellation()
                    guard generation == profileGeneration else { throw CancellationError() }
                }
            }
            if let verdict = speakerNamingSummaries[video.id]?.verdict, verdict.isSuspicious {
                log(verdict.reason)
            }
            _ = try await mapSpeakersAgain(video: video, status: log)
            _ = await transcriptRows(videoID: video.id)
            guard generation == profileGeneration else { throw CancellationError() }
            log("Speakers mapped again. The transcript is ready.")
            return nil
        }
    }

    /// The speaker map of a transcript a batch just made or kept, on-device,
    /// when the video has people and its voices have no names yet. The batch
    /// decides about the People pass itself, so none is started here. Only
    /// Stop throws: a failed map does not undo the transcript.
    func mapTranscriptSpeakers(video: VideoRecord, database: Database, holdSeconds: Double,
                               log: @escaping @Sendable (String) -> Void, onStart: () -> Void = {}) async throws {
        let generation = profileGeneration
        do {
            // An interview is always mapped (its layout and turns too), as
            // before; other footage when it has people whose voices lack names.
            if video.type != .interview {
                guard try await video.type?.voicesAreCommentary == true || !database.fetchVideoPeople(videoID: video.id).isEmpty,
                      SpeakerClusterNaming.transcriptNeedsMap(
                        remade: false, summary: try await database.speakerNamingSummaries()[video.id]) else { return }
            }
            guard generation == profileGeneration, self.database === database else { throw CancellationError() }
            onStart()
            try await PodcastAnalysisService.mapSpeakers(video: video, database: database, holdSeconds: holdSeconds, log: log)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log("\(video.filename): speaker map failed — \(error.userMessage)")
        }
    }

    /// Run every missing step of several files: in-place steps first, then one
    /// analyze batch for the files that need scenes or exchanges, then a team
    /// sync. Progress continues from `continueAnalysisStepBatch`, called when
    /// each kind of work finishes.
    func runMissingAnalysisSteps(_ missing: [Int64: [AnalysisSteps.Step]], videos: [VideoRecord], syncWhenDone: Bool, readinessChecked: Bool = false) {
        if !readinessChecked, !defaultTranscriptionEngine.isCloud, missing.values.contains(where: { $0.contains(.transcript) }) {
            let generation = profileGeneration
            let projectID = activeProjectID
            Task {
                do {
                    for video in videos where missing[video.id]?.contains(.transcript) == true {
                        try await requireRecognizers(for: video)
                    }
                    guard generation == profileGeneration, activeProjectID == projectID else { return }
                    runMissingAnalysisSteps(missing, videos: videos, syncWhenDone: syncWhenDone, readinessChecked: true)
                } catch is CancellationError {
                    return
                } catch { presentError("Languages are not ready", error) }
            }
            return
        }
        guard analysisStepBatch == nil, !isAnalyzing else { return }
        let present = videos.filter(\.isPresent)
        let byID = Dictionary(uniqueKeysWithValues: present.map { ($0.id, $0) })
        let (inPlace, batch) = AnalysisStepBatch.partition(missing.filter { byID[$0.key] != nil })
        guard !inPlace.isEmpty || !batch.isEmpty else { return }
        let summary = AnalysisSteps.summary(missing)
        appendLog(\.analysisLog, ["Analyze \(summary.steps) missing step(s) in \(summary.files) file(s)"
            + (syncWhenDone && teamSync.attached ? "; syncing with the team when done" : "")])
        let languages = projectLanguages
        analysisStepBatch = AnalysisStepBatch(batch: batch, syncWhenDone: syncWhenDone, generation: profileGeneration,
                                              videos: byID.filter { batch[$0.key] != nil }, languages: languages,
                                              projectName: activeProject?.name)
        let peopleVideos = inPlace.filter { $0.value.contains(.people) }.keys.compactMap { byID[$0] }
        if !peopleVideos.isEmpty { detectPeople(in: peopleVideos) }
        for (id, steps) in inPlace {
            guard let video = byID[id] else { continue }
            // The batch's languages, like its second phase: a project
            // switch meanwhile neither cancels it nor changes its locales.
            if steps.contains(.transcript) { transcribe(video: video, languages: languages) }
            if steps.contains(.fightScore) { scoreFightAction(video: video) }
            if steps.contains(.speakerNames) { nameSpeakers(video: video) }
        }
        continueAnalysisStepBatch()
    }

    /// Called whenever people detection, a transcription, fight scoring or an
    /// analyze batch finishes. Starts the batch phase once in-place work is idle
    /// and syncs with the team once everything is.
    func continueAnalysisStepBatch() {
        guard let step = analysisStepBatch else { return }
        guard step.generation == profileGeneration else { analysisStepBatch = nil; return }
        let inPlaceBusy = isDetectingPeople || !transcribingVideoIDs.isEmpty || !fightScoringInFlight.isEmpty
            || !speakerMappingVideoIDs.isEmpty
        switch step.next(inPlaceBusy: inPlaceBusy, analyzing: isAnalyzing) {
        case .wait:
            return
        case .startBatch(let batch):
            // The live record when this project still lists the file (the
            // in-place phase may have updated it), else the start snapshot.
            let targets = batch.keys.sorted().compactMap { id in videos.first { $0.id == id } ?? step.videos[id] }
                .filter(\.isPresent)
            let languages = step.languages ?? projectLanguages
            // A file re-typed to a transcript-only type (Talking Head) while
            // the first phase ran only needs its transcript: start it here and
            // drop it from the batch. Left in, `analyze` would transcribe it
            // without starting a run, and the batch would come back forever.
            let transcriptOnly = targets.filter { $0.type?.transcriptOnly == true }
            if !transcriptOnly.isEmpty {
                for video in transcriptOnly {
                    analysisStepBatch?.batch[video.id] = nil
                    transcribe(video: video, languages: languages)
                }
                continueAnalysisStepBatch()
                return
            }
            guard !targets.isEmpty else { analysisStepBatch?.batch = [:]; continueAnalysisStepBatch(); return }
            analysisStepBatch?.starting = true
            let generation = profileGeneration
            Task {
                defer { if generation == profileGeneration { analysisStepBatch?.starting = false } }
                do {
                    var requests: [Int64: AnalysisRequest] = [:]
                    for video in targets {
                        // Each capture reads self.database and may write the video's type.
                        guard generation == profileGeneration else { throw CancellationError() }
                        let steps = batch[video.id] ?? []
                        var plan = AnalysisRequest.capturePlan(defaults: .standard, singleVideo: false, provider: nil, model: nil,
                                                               includeFightScoring: steps.contains(.fightScore))
                        plan.detectPeople = steps.contains(.people)
                        plan.includeTranscript = steps.contains(.transcript)
                        requests[video.id] = try await captureAnalysisRequest(
                            video: video, plan: plan, profile: activeProfile, config: effectiveAIConfig,
                            podcast: podcastEditingSettings,
                            language: ProjectLanguageResolver.transcriptionLanguage(for: video, languages: languages),
                            spokenLocales: languages.spoken, resolveType: true)
                    }
                    // switchProfile already dropped this batch; the slot may hold the new profile's.
                    guard await publishAnalysisPreviews(requests, generation: generation) else { return }
                    // A matching earlier batch gets only its missing passes
                    // (not a skip or a prompt the batch cannot wait for).
                    let slotTaken = isAnalyzing
                    analyze(videos: targets, includeFightScoring: targets.contains { batch[$0.id]?.contains(.fightScore) == true },
                            originatingProjectName: step.projectName, capturedRequests: requests,
                            duplicatePolicy: .missingElseRun, languages: languages)
                    // Another analysis may have taken the slot while the
                    // requests were captured: the batch stays queued and the
                    // completion hook of that run retries it. Otherwise the
                    // batch was handed over (or refused for good) and is done.
                    if !slotTaken {
                        analysisStepBatch?.batch = [:]
                        // Refused (a file went offline) or answered in place:
                        // no run's completion will move the batch on, so it
                        // finishes here (or waits for the in-place work).
                        if !isAnalyzing {
                            analysisStepBatch?.starting = false
                            continueAnalysisStepBatch()
                        }
                    }
                } catch {
                    guard generation == profileGeneration else { return }
                    analysisStepBatch = nil
                    presentError("Could not capture analysis settings", error)
                }
            }
        case .finish(let sync):
            analysisStepBatch = nil
            appendLog(\.analysisLog, ["Missing analysis steps finished"])
            if sync, teamSync.attached, !teamSync.paused {
                appendLog(\.analysisLog, ["Team: syncing analysis results"])
                teamSync.requestSync()
            }
        }
    }

    /// Run one stage of a video's analysis again with the given model. The
    /// tagging and podcast stages land in a new analyze batch like a full
    /// run; people detection and transcription update the video in place.
    /// `reusePeople`: an exchanges rerun keeps the people already found
    /// instead of detecting them again (the checklist's People row redoes those).
    func rerun(_ stage: AnalysisStage, video: VideoRecord, provider: String? = nil, model: String? = nil,
               engine: TranscriptionEngine? = nil, reusePeople: Bool = false) {
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        switch stage {
        case .people:
            detectPeople(in: [video], provider: provider, model: model)
        case .transcript:
            transcribe(video: video, force: true, engine: engine)
        case .analysis, .exchanges:
            guard let database, !isAnalyzing else { return }
            let podcast = video.type?.usesPodcastPass == true || stage == .exchanges
            isAnalyzing = true
            analysisCompletion = nil
            analyzingVideoIDs = [video.id]
            analysisProjectName = activeProject?.name
            analysisLog = []
            analysisProgress = 0
            analysisStage = podcast ? "grouping exchanges" : "tagging"
            let profile = activeProfile
            let analyzer = analyzer
            let engine = defaultTranscriptionEngine
            let transcription = transcription(engine: engine)
            let usesRecognizer = !engine.isCloud
            let podcastAnalysis = podcastAnalysis
            let settings = settings
            let editingDefaults = editingDefaults
            let podcastEditingSettings = podcastEditingSettings
            let localPodcast = OnDevicePolicy.isEnabled(item: "podcast-exchanges", config: settings.ai)
            let generation = profileGeneration
            let language = transcriptionLanguage(for: video)
            let languages = projectLanguages
            appendLog(\.analysisLog, ["\(video.filename): running \(stage.title) again"
                + (model.map { " with \($0)" } ?? "")])
            analysisTask = Task {
                await AIRunCapture.context.withValue(AIRunCapture()) {
                    defer {
                        if generation == profileGeneration {
                            isAnalyzing = false
                            analyzingVideoIDs = []
                            refreshAll()
                            continueAnalysisStepBatch()
                        }
                    }
                    do {
                        // A recognizer is needed only if the pass will transcribe.
                        // With a transcript it reuses, a missing recognizer for
                        // another project language is no reason to refuse.
                        if podcast, usesRecognizer,
                           !TranscriptionLanguageRules.storedTranscriptStands(
                               rows: (try? await database.fetchTranscripts(videoID: video.id)) ?? [], video: video,
                               requiredLanguage: TranscriptionService.requiredLanguage(language, video: video)) {
                            try await requireRecognizers(for: video)
                        }
                        // The batch records what it ran from, like a full run:
                        // request hash, pass receipts, the transcript set it used.
                        let plan = AnalysisCheckpoint.Plan(detectPeople: false, smartSampling: true,
                                                           includeTranscript: podcast, includeFightScoring: false,
                                                           provider: provider, model: model)
                        // The capture reads self.database: not across a profile switch.
                        guard generation == profileGeneration else { return }
                        let request = try await captureAnalysisRequest(video: video, plan: plan, profile: profile,
                            config: AIRoutingResolver.effectiveConfig(local: settings.ai, team: profile.aiRouting),
                            podcast: podcastEditingSettings, language: language, spokenLocales: languages.spoken)
                        guard generation == profileGeneration else { return }
                        try await AnalysisRequestContext.$current.withValue(request) {
                            let existingBatches = ((try? await database.fetchAnalysisRuns()) ?? []).count { $0.videoID == video.id }
                            let runName = Self.analysisRunName(for: video, existingBatchCount: existingBatches)
                            let progress: @Sendable (Double, String) -> Void = { fraction, stage in
                                Task { @MainActor in
                                    guard generation == self.profileGeneration, self.isAnalyzing,
                                          self.analyzingVideoIDs.contains(video.id) else { return }
                                    self.analysisProgress = fraction
                                    self.analysisStage = stage
                                }
                            }
                            let runID: Int64?
                            if podcast {
                                let result = try await podcastAnalysis.analyze(
                                    video: video, profile: profile, database: database,
                                    runName: runName, provider: provider, model: model,
                                    languageCode: language, analyzer: analyzer, transcription: transcription,
                                    highlightThreshold: editingDefaults.podcast.highlightThreshold,
                                    holdSeconds: editingDefaults.podcast.speakerHoldSeconds,
                                    log: logSink(\.analysisLog), progress: progress, useLocal: localPodcast,
                                    capturedSettings: podcastEditingSettings,
                                    reusePeople: reusePeople)
                                runID = result.runID
                            } else {
                                let knownPeople = (try? await database.fetchPeople()) ?? []
                                let markers = (try? await database.personMarkers(videoID: video.id)) ?? []
                                let notes = (try? await database.videoNotes(videoID: video.id)) ?? []
                                let result = try await analyzer.analyzeVisual(
                                    video: video, profile: profile, database: database,
                                    runName: runName, provider: provider, model: model,
                                    notes: notes, knownPeople: knownPeople, personMarkers: markers,
                                    // People have their own stage; this one only tags.
                                    detectPeople: false, smartSampling: true, force: true,
                                    log: logSink(\.analysisLog), progress: progress)
                                runID = result.runID
                            }
                            if let runID {
                                let savedRun = try await database.fetchAnalysisRuns().first { $0.id == runID }
                                let savedSettings = AISettingsJSON.decode(AnalysisRunSettings.self, savedRun?.settingsJSON)
                                let pipeline = savedSettings?.pipeline
                                try await database.saveAnalysisSettings(id: runID, settings: AnalysisRunSettings(
                                    includeTranscript: podcast, detectPeople: false, smartSampling: true,
                                    provider: provider, model: model, videoPath: video.path, sourceProfile: profile.profileName, pipeline: pipeline,
                                    // The podcast pass saved the transcript set it grouped.
                                    transcriptionKey: savedSettings?.transcriptionKey))
                                try await database.updateAnalysisModels(id: runID)
                            }
                        }
                        guard generation == profileGeneration else { return }
                        // The new batch supersedes an interrupted run of this
                        // video; its checkpoint would keep the row "Unfinished".
                        await clearAnalysisCheckpoint(videoID: video.id)
                        appendLog(\.analysisLog, ["\(video.filename): \(stage.title) done"])
                    } catch is CancellationError {
                        guard generation == profileGeneration else { return }
                        appendLog(\.analysisLog, ["\(video.filename): \(stage.title) cancelled"])
                    } catch {
                        guard generation == profileGeneration else { return }
                        appendLog(\.analysisLog, ["\(video.filename): \(stage.title) failed — \(error.userMessage)"])
                        presentError("\(stage.title) for \(video.filename)", error)
                    }
                }
            }
        }
    }

    func detectPeople(in videos: [VideoRecord], provider: String? = nil, model: String? = nil) {
        guard !videos.isEmpty, !isDetectingPeople else { return }
        isDetectingPeople = true
        let generation = profileGeneration
        peopleDetectionTask = Task {
            defer {
                if generation == profileGeneration {
                    isDetectingPeople = false
                    peopleDetectionStage = nil
                    peopleDetectionTask = nil
                    continueAnalysisStepBatch()
                }
            }
            for (index, video) in videos.enumerated() {
                // The videos belong to the profile that started the batch.
                guard generation == profileGeneration, !Task.isCancelled else { return }
                peopleDetectionStage = videos.count > 1 ? "Detecting people \(index + 1) of \(videos.count)" : nil
                _ = await runPeopleDetection(video, provider: provider, model: model, refreshLibrary: true)
            }
            guard generation == profileGeneration, !Task.isCancelled else { return }
            appendLog(\.analysisLog, ["People detection finished for \(videos.count) video(s)"])
        }
    }

    func detectPeopleInVideo(_ video: VideoRecord,
                             provider: String? = nil,
                             model: String? = nil,
                             refreshLibrary: Bool = true,
                             reportsFailure: Bool = true,
                             remapsSpeakers: Bool = true) async -> [VideoPersonRecord] {
        guard !isDetectingPeople else { return [] }
        isDetectingPeople = true
        let generation = profileGeneration
        defer {
            if generation == profileGeneration {
                isDetectingPeople = false
                continueAnalysisStepBatch()
            }
        }
        return await runPeopleDetection(video, provider: provider, model: model, refreshLibrary: refreshLibrary,
                                        reportsFailure: reportsFailure, remapsSpeakers: remapsSpeakers)
    }

    /// `reportsFailure` false: a pass nobody asked for by name only logs.
    private func runPeopleDetection(_ video: VideoRecord, provider: String?, model: String?,
                                    refreshLibrary: Bool, reportsFailure: Bool = true,
                                    remapsSpeakers: Bool = true) async -> [VideoPersonRecord] {
        guard let database else { return [] }
        detectingPeopleVideoID = video.id
        let generation = profileGeneration
        defer { if generation == profileGeneration { detectingPeopleVideoID = nil } }
        do {
            let existingPeople = try await database.fetchPeople()
            guard generation == profileGeneration, self.database === database else { return [] }
            let (roster, suggestedFilename, _) = try await analyzer.detectPeopleOnly(
                video: video, profile: activeProfile, database: database,
                provider: provider, model: model,
                speakerHoldSeconds: editingDefaults.podcast.speakerHoldSeconds,
                remapSpeakers: { [self] in
                    guard generation == profileGeneration, self.database === database else { throw CancellationError() }
                    _ = try await mapSpeakersAgain(video: video)
                }, remapIfNeeded: remapsSpeakers, log: logSink(\.analysisLog))
            guard generation == profileGeneration, self.database === database else { return [] }
            await refreshPersonRecords(roster: roster, existingPeople: existingPeople)
            guard generation == profileGeneration else { return [] }
            // A filename fix the pass noticed (auto-generated or misspelled
            // name) goes through the same review sheet as end-of-analysis
            // proposals — it presents once no other sheet is in the way.
            if let suggestedFilename {
                pendingRenameReview = RenameReviewRequest(suggestions: [
                    RenameSuggestion(videoID: video.id,
                                     currentFilename: video.filename,
                                     suggestedName: suggestedFilename),
                ])
            }
            videoPeopleCounts[video.id] = Set(roster.map(\.key)).count
            if refreshLibrary { refreshAll() }
            return roster
        } catch is CancellationError {
            return []
        } catch {
            guard generation == profileGeneration, self.database === database else { return [] }
            if reportsFailure {
                presentError("People detection failed", error)
            } else {
                appendLog(\.analysisLog, ["\(video.filename): people detection failed — \(error.userMessage)"])
            }
            return (try? await database.fetchVideoPeople(videoID: video.id)) ?? []
        }
    }

    // MARK: - Framing pass


    /// Run (or re-run) the local framing pass for one video: a 9:16 rect
    /// (static) or camera path per scene, plus optional framed: people tags.
    func detectFraming(video: VideoRecord, camera: String, tagFramedPeople: Bool,
                       refreshLibrary: Bool = true) async {
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        guard let database, !isDetectingFraming else { return }
        isDetectingFraming = true
        framingProgress = 0
        defer { isDetectingFraming = false }
        do {
            _ = try await FramingService.detectFraming(
                video: video, database: database, camera: camera,
                tagFramedPeople: tagFramedPeople,
                log: logSink(\.analysisLog),
                progress: { fraction in
                    Task { @MainActor in self.framingProgress = fraction }
                })
            if refreshLibrary { refreshAll() }
        } catch {
            presentError("Framing detection failed", error)
        }
    }

    // MARK: - Center Stage hints

    func centerStageHints(for videoID: Int64) async -> [CameraHint] {
        guard let database else { return [] }
        return (try? await database.centerStageHints(videoID: videoID)) ?? []
    }

    /// Save a user-framed camera hint and immediately recompute the stored
    /// paths of the scenes covering its moment. Returns the fresh hint list.
    func addCameraHint(videoID: Int64, at time: Double, rect: CGRect) async -> [CameraHint] {
        guard let database else { return [] }
        try? await database.addCenterStageHint(videoID: videoID, at: time,
                                               x: rect.minX, y: rect.minY,
                                               width: rect.width, height: rect.height)
        recomputeCenterStagePaths(videoID: videoID, around: time)
        return (try? await database.centerStageHints(videoID: videoID)) ?? []
    }

    func updateCameraHint(_ hint: CameraHint) async -> [CameraHint] {
        guard let database else { return [] }
        try? await database.updateCenterStageHint(hint)
        recomputeCenterStagePaths(videoID: hint.videoID, around: hint.atTime)
        return (try? await database.centerStageHints(videoID: hint.videoID)) ?? []
    }

    func deleteCameraHint(_ hint: CameraHint) async -> [CameraHint] {
        guard let database else { return [] }
        try? await database.deleteCenterStageHint(id: hint.id)
        recomputeCenterStagePaths(videoID: hint.videoID, around: hint.atTime)
        return (try? await database.centerStageHints(videoID: hint.videoID)) ?? []
    }

    /// Re-run the tracking pass for the stored camera paths of scenes
    /// covering `time` (nil = every scene of the video), so previews reflect
    /// an edited hint or ignore marker without a full re-analysis. Local
    /// only; runs in the background.
    private func recomputeCenterStagePaths(videoID: Int64, around time: Double?) {
        guard let database else { return }
        let pending = centerStageRetracks[videoID]
        let affected = scenes.filter { scene in
            guard scene.videoID == videoID, scene.centerStagePathJSON != nil else { return false }
            if pending?.sceneIDs.contains(scene.id) == true { return true }
            guard let time else { return true }
            return scene.startTime - 0.25 <= time && time <= scene.endTime + 0.25
        }
        guard !affected.isEmpty,
              let video = videos.first(where: { $0.id == videoID }) else { return }
        pending?.task.cancel()
        let canvasAspect = activeProfile.defaultRenderSettings.aspectRatio
        let generation = profileGeneration
        let task = Task {
            defer {
                if generation == profileGeneration, centerStageRetracks[videoID]?.sceneIDs == Set(affected.map(\.id)),
                   !Task.isCancelled {
                    centerStageRetracks[videoID] = nil
                }
            }
            let centerStage = CenterStageService()
            let markers = (try? await database.personMarkers(videoID: videoID)) ?? []
            let named = markers.filter { $0.personID != nil && !$0.ignored }
            let ignored = markers.filter(\.ignored)
            let portraits = named.isEmpty ? []
                : await Analyzer.markerPortraits(url: video.url, markers: named,
                                                 duration: video.duration)
            let avoidPortraits = ignored.isEmpty ? []
                : await Analyzer.markerPortraits(url: video.url, markers: ignored,
                                                 duration: video.duration)
            let hints = (try? await database.centerStageHints(videoID: videoID)) ?? []
            // The framing moved, so who's inside it may have too — refresh
            // the framed: tags along with the paths (when the option is on).
            let tagFramed = (UserDefaults.standard.object(forKey: "analysis.framingTagPeople") as? Bool) ?? true
            let peopleReferences = tagFramed
                ? await FramingService.personSignatures(video: video, database: database) : []
            for scene in affected {
                guard let stored = scene.centerStagePath else { continue }
                // Static framings re-derive their rect (the edited hint wins
                // verbatim) — the tracker would turn them into moving paths.
                let path: SceneCameraPath?
                let framingStarted = ContinuousClock.now
                if stored.camera == FramingService.staticCamera {
                    path = await FramingService.staticScenePath(video: video, scene: scene,
                                                                hints: hints)
                } else {
                    let sceneHints = hints
                        .filter { $0.atTime >= scene.startTime - 0.25 && $0.atTime <= scene.endTime + 0.25 }
                        .map { hint in
                            (time: min(max(0, hint.atTime - scene.startTime), scene.duration),
                             crop: CGRect(x: hint.x, y: hint.y, width: hint.width, height: hint.height))
                        }
                    if let result = try? await centerStage.cameraPath(
                            source: video.url, start: scene.startTime, duration: scene.duration,
                            focusPortraits: portraits, avoidPortraits: avoidPortraits,
                            hints: sceneHints,
                            tuning: .named(stored.camera),
                            aspect: canvasAspect),
                       result.keyframes.count >= 2 {
                        path = SceneCameraPath(camera: stored.camera, keyframes: result.keyframes)
                    } else {
                        path = nil
                    }
                }
                guard !Task.isCancelled, generation == profileGeneration else { return }
                // Trimmed meanwhile: the trim tracks its own path, and this
                // one is for the old range. Read from the database, since
                // `scenes` may hold another project's by now.
                guard let saved = (try? await database.fetchScenes(ids: [scene.id]))?.first,
                      saved.startTime == scene.startTime, saved.endTime == scene.endTime else { continue }
                guard !Task.isCancelled, generation == profileGeneration else { return }
                guard let path,
                      let data = try? JSONEncoder().encode(path),
                      let json = String(data: data, encoding: .utf8) else { continue }
                try? await database.setSceneCenterStagePath(
                    scene.id, json: json, seconds: (ContinuousClock.now - framingStarted).seconds)
                if tagFramed {
                    await FramingService.retagFramedPeople(video: video, scene: scene,
                                                           path: path, database: database,
                                                           people: peopleReferences)
                }
            }
            guard !Task.isCancelled, generation == profileGeneration else { return }
            refreshAll()
        }
        centerStageRetracks[videoID] = (task, Set(affected.map(\.id)))
    }

    /// A marker's ignore flag changed — its effect spans the whole video,
    /// so every stored path of that video gets refreshed in the background.
    func markerIgnoreChanged(videoID: Int64) {
        recomputeCenterStagePaths(videoID: videoID, around: nil)
    }
}
