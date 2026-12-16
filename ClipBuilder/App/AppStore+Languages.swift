import Foundation

extension AppStore {
    func resolvedLanguages(for project: ProjectRecord?) -> ProjectLanguages {
        var profile = activeProfile
        profile.editing = editingDefaults
        return ProjectLanguageResolver.resolve(project: project?.languages, profile: profile)
    }

    var projectLanguages: ProjectLanguages { resolvedLanguages(for: activeProject) }

    /// The language a run on `videos` is spoken in, which its dubs leave
    /// out: known from the user, the transcript, detection or the active
    /// transcript's language (`LanguageTarget.runSpokenLanguages`).
    func runSpokenLanguages(videos: [VideoRecord], languages: ProjectLanguages? = nil) -> [String] {
        LanguageTarget.runSpokenLanguages(videos: videos, project: languages ?? projectLanguages,
                                          transcriptLanguages: transcriptLanguages(videos))
    }

    /// The active transcripts' languages of `videos`, by video id.
    func transcriptLanguages(_ videos: [VideoRecord]) -> [Int64: String] {
        var result: [Int64: String] = [:]
        for video in videos {
            if let language = transcriptFacts[video.id]?.language, !language.isEmpty { result[video.id] = language }
        }
        return result
    }

    /// Express settings as a run on `flow`'s video makes them: a dub that
    /// follows the project reads the project's languages now. Only a mute
    /// the footage shows counts (`MiniWizardSettings.mutesSource(for:)`).
    func resolvingProjectDubs(_ settings: MiniWizardSettings, flow: MiniWizardFlow) -> MiniWizardSettings {
        let languages = projectLanguages
        return settings.resolvingProjectDubs(project: languages,
                                             spoken: runSpokenLanguages(videos: flow.video.map { [$0] } ?? [], languages: languages),
                                             mutesSource: settings.mutesSource(for: flow))
    }

    /// Run options with a dub that follows the project resolved for `videos`.
    func resolvingProjectDubs(_ options: WizardOptions, videos: [VideoRecord], languages: ProjectLanguages? = nil) -> WizardOptions {
        let languages = languages ?? projectLanguages
        return LanguageTarget.resolvingProjectDubs(options, project: languages,
                                                   spoken: runSpokenLanguages(videos: videos, languages: languages))
    }

    /// False when the video's active transcript is in another language than
    /// the one the user chose, or too thin to be its transcript.
    func transcriptUsable(_ video: VideoRecord) -> Bool {
        guard let fact = transcriptFacts[video.id] else { return true }
        return TranscriptionLanguageRules.transcriptUsable(language: fact.language, spokenSeconds: fact.spokenSeconds, video: video)
    }

    func transcriptionLanguage(for video: VideoRecord? = nil) -> String {
        ProjectLanguageResolver.transcriptionLanguage(for: video, languages: projectLanguages)
    }

    func refreshLanguageReadiness() async {
        languageReadinessRevision &+= 1
        let revision = languageReadinessRevision
        let generation = profileGeneration
        let projectID = activeProjectID
        let database = database
        let profile = activeProfile
        let entries = projects.map { ($0.id, resolvedLanguages(for: $0)) }
        let engine = editingDefaults.footage.dubEngine.flatMap(DubVoiceEngine.init(rawValue:))
        var results: [Int64: [LanguageAsset]] = [:]
        var checked: [ProjectLanguages: [LanguageAsset]] = [:]
        for (id, languages) in entries {
            let assets: [LanguageAsset]
            if let cached = checked[languages] { assets = cached }
            else { assets = await LanguageReadiness.assets(for: languages, dubEngine: engine, probe: languageProbe) }
            checked[languages] = assets
            guard !Task.isCancelled, revision == languageReadinessRevision, generation == profileGeneration,
                  self.database === database, activeProjectID == projectID, activeProfile.profileName == profile.profileName,
                  activeProfile.editing == profile.editing, activeProfile.captionLanguages == profile.captionLanguages else { return }
            results[id] = assets
        }
        projectLanguageAssets = results
        languageAssets = projectID.flatMap { results[$0] } ?? []
        autoInstallWordTimingModelIfNeeded()
        await refreshRecognizerStates()
    }

    func saveProjectLanguages(_ languages: ProjectLanguages?, project: ProjectRecord) async throws {
        guard let database, project.profileName == activeProfile.profileName else { throw CancellationError() }
        let generation = profileGeneration
        try await database.setProjectLanguages(id: project.id, languages: languages)
        let updated = try await database.fetchProjects()
        guard generation == profileGeneration, self.database === database else { throw CancellationError() }
        projects = updated
        analysisComparisonKeys = [:]
        projectLanguageAssets[project.id] = nil
        if activeProjectID == project.id { languageAssets = [] }
        Task { await refreshLanguageReadiness() }
    }

    /// The languages a transcription of this video may run in: the
    /// project's spoken languages plus the language chosen for the video,
    /// which the recognizer is forced to.
    /// `languages`: a batch's captured project languages; nil reads the open project's.
    func transcriptionLanguages(for video: VideoRecord?, languages: ProjectLanguages? = nil) -> ProjectLanguages {
        ProjectLanguages(spoken: ProjectLanguageResolver.recognizerLanguages(for: video, languages: languages ?? projectLanguages))
    }

    /// Refuses a transcription of this video whose recognizer is not
    /// installed, the video's own language included: an uninstalled locale
    /// never reaches a background pass, where its download would hang.
    func requireRecognizers(for video: VideoRecord?, languages: ProjectLanguages? = nil) async throws {
        try await requireProjectRecognizers(languages: transcriptionLanguages(for: video, languages: languages))
    }

    /// Recognizer state per offered video language, for the picker.
    func refreshRecognizerStates() async {
        let probe = languageProbe
        let generation = profileGeneration
        let choices = VideoLanguage.choices(project: projectLanguages.spoken)
        var states: [String: LanguageAsset.State] = [:]
        for locale in choices { states[locale] = await probe.recognizer(locale) }
        guard generation == profileGeneration else { return }
        recognizerStates = states
    }

    /// Always probes fresh, including when invoked before the first UI refresh finishes.
    func requireProjectRecognizers(languages: ProjectLanguages? = nil) async throws {
        let generation = profileGeneration
        let database = database
        let required = languages ?? projectLanguages
        let assets = await LanguageReadiness.assets(for: ProjectLanguages(spoken: required.spoken), dubEngine: nil, probe: languageProbe)
        guard !Task.isCancelled, generation == profileGeneration, self.database === database else { throw CancellationError() }
        try LanguageReadiness.requireRecognizers(assets)
    }

    /// The user's choice for a video's language; nil means "none", which
    /// also stops detection from filling it again.
    func setVideoLanguage(_ video: VideoRecord, language: String?) {
        guard let database else { return }
        let generation = profileGeneration
        Task {
            do {
                let stored = try await database.setVideoLanguage(id: video.id, language: language, source: .user)
                guard generation == profileGeneration, self.database === database else { return }
                if let index = videos.firstIndex(where: { $0.id == video.id }) {
                    videos[index].language = stored.language
                    videos[index].languageSource = stored.source
                }
            } catch {
                guard generation == profileGeneration else { return }
                presentError("Could not save the video language", error)
            }
        }
    }

    /// Listens to the first minute of every present video that has no
    /// language yet, one file at a time in a background job. Transcribed
    /// videos already carry theirs; a weak sample stores nothing.
    func detectVideoLanguages() {
        guard let database else { return }
        let pending = videos.filter {
            $0.language == nil && $0.languageSource == nil && $0.isPresent && !languageDetectionTried.contains($0.hash)
        }
        guard !pending.isEmpty else { return }
        // Marked as each sample starts: videos queued while a job runs are
        // dropped by the subject dedupe below and picked up on the next refresh.
        let generation = profileGeneration
        let transcription = transcription
        jobs.start(.detectLanguage, title: "Detect Languages", project: activeProject,
                   profileGeneration: generation, subjectID: "videos", reportsFailure: false,
                   cleanup: { [weak self] in self?.refreshAll() }) { [self] log in
            var found = 0
            for (index, video) in pending.enumerated() {
                try Task.checkCancellation()
                guard generation == profileGeneration, self.database === database else { throw CancellationError() }
                log("PROGRESS:\(Double(index) / Double(pending.count))")
                log("Listening to \(video.filename)…")
                languageDetectionTried.insert(video.hash)
                do {
                    if let candidate = try await transcription.detectLanguage(video: video, installedOnly: true, log: log),
                       candidate.confidence >= VideoLanguage.minimumDetectionConfidence {
                        // Fills a blank only: a transcript saved meanwhile wins.
                        let stored = try await database.setVideoLanguage(id: video.id, language: candidate.identifier, source: .detected)
                        guard generation == profileGeneration, self.database === database else { throw CancellationError() }
                        if let i = videos.firstIndex(where: { $0.id == video.id }) {
                            videos[i].language = stored.language
                            videos[i].languageSource = stored.source
                        }
                        found += 1
                        log("\(video.filename): \(VideoLanguage.name(stored.language ?? candidate.identifier))")
                    } else {
                        // Remembered as "listened, nothing clear": the row
                        // can say so, and the file is not sampled again on
                        // every launch. A transcript or the user still fills it.
                        // The setter keeps a choice made meanwhile; mirror
                        // what it stored, not what was asked.
                        let stored = try await database.setVideoLanguage(id: video.id, language: nil, source: .detected)
                        guard generation == profileGeneration, self.database === database else { throw CancellationError() }
                        if let i = videos.firstIndex(where: { $0.id == video.id }) {
                            videos[i].language = stored.language
                            videos[i].languageSource = stored.source
                        }
                        log("\(video.filename): no clear speech in the first minute")
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    log("\(video.filename): \(error.localizedDescription)")
                }
            }
            log("PROGRESS:1")
            log("Detected the language of \(found) of \(pending.count) video(s).")
            return nil
        }
    }

    /// Installed dub voices for Ask AI's dub language list, loaded once.
    func loadDubVoicesForAssistant() {
        guard !dubVoicesForAssistantRequested else { return }
        dubVoicesForAssistantRequested = true
        let engine = dubEngine
        Task { [weak self] in
            let voices = await DubLanguageChoices.voices(engine: engine)
            self?.dubVoicesForAssistant = voices
        }
    }

    func installLanguageAssets() {
        guard let project = activeProject else { return }
        let generation = profileGeneration
        let languages = projectLanguages
        let engine = editingDefaults.footage.dubEngine.flatMap(DubVoiceEngine.init(rawValue:))
        let probe = languageProbe
        let translationID = UUID()
        jobs.start(.languageAssets, title: "Language Assets — \(project.name)", project: project,
                   profileGeneration: generation, subjectID: String(project.id), cleanup: { [weak self] in
            guard let self else { return }
            if self.languageTranslationInstall?.id == translationID { self.languageTranslationInstall = nil }
            Task { await self.refreshLanguageReadiness() }
        }) { [self] log in
            let assets = await LanguageReadiness.assets(for: languages, dubEngine: engine, probe: probe)
            try Task.checkCancellation()
            let recognizers = assets.filter { $0.kind == .recognizer && $0.installable }
            let total = max(1, assets.filter(\.installable).count)
            log("PROGRESS:0")
            for (index, asset) in recognizers.enumerated() {
                log("Installing \(asset.title) (\(index + 1)/\(recognizers.count))…")
                try await LanguageReadiness.installRecognizer(asset.language)
                log("PROGRESS:\(Double(index + 1) / Double(total))")
            }
            guard generation == profileGeneration, activeProjectID == project.id else { throw CancellationError() }
            let translations = assets.filter { $0.kind == .translation && $0.installable }
            if !translations.isEmpty {
                languageTranslationInstall = LanguageTranslationInstall(id: translationID, projectID: project.id,
                    generation: generation, pending: translations)
                log("Open Sources and approve the translation downloads. Stop cancels this installation.")
                var completed = recognizers.count
                while true {
                    try Task.checkCancellation()
                    guard generation == profileGeneration, activeProjectID == project.id,
                          let work = languageTranslationInstall, work.id == translationID else { throw CancellationError() }
                    if let failure = work.failure { throw ScriptError.invalid(failure) }
                    let done = total - work.pending.count - (work.current == nil ? 0 : 1)
                    if done > completed {
                        completed = done
                        log("Installed \(done) of \(total) language assets.")
                        log("PROGRESS:\(Double(done) / Double(total))")
                    }
                    if work.finished { break }
                    try await Task.sleep(for: .milliseconds(200))
                }
            }
            if assets.contains(where: { $0.kind == .dubVoice && $0.state != .installed }) {
                log("Install dub voices in System Settings. Siri voices also need their Clip Builder Dub shortcut.")
            }
            await refreshLanguageReadiness()
            log(LanguageReadiness.summary(languageAssets) ?? "Project languages are ready on this Mac.")
            return nil
        }
    }
}
