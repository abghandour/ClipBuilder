import Foundation

/// Talking Head reels (docs/Talking-Head-Plan.md, phase 3c): the recipe a
/// Talking Head video defaults to, its one whole-clip take, and Sources'
/// one-click Make Talking Head job.
extension AppStore {
    // MARK: Recipe

    /// The newest "Talking head" recipe in the profile.
    var profileTalkingHeadRecipe: VideoRecipe? {
        VideoRecipes.forVideo(videoRecipes, type: .talkingHead).matching.first
    }

    /// What Make Talking Head renders with: the profile's recipe, else the
    /// starter in memory (never saved on its own).
    var talkingHeadRecipe: VideoRecipe? {
        profileTalkingHeadRecipe ?? RecipeStarters.recipe(named: RecipeStarters.talkingHeadName,
                                                          dubSnapshot: profileRecipeDubSnapshot)
    }

    // MARK: Sources one-click

    func isMakingTalkingHead(videoID: Int64) -> Bool {
        jobs.running.contains { $0.kind == .talkingHead && $0.subjectID == String(videoID) }
    }

    /// Sources' Make Talking Head. Without a transcript it transcribes.
    /// Otherwise the transcript review is checked first (the warning runs on
    /// the main actor, before any job), then one job titles and renders the
    /// reel. `projectID` is the project to make it in; nil uses the active
    /// one, which must not be Home. `languages` picks the language versions
    /// (the split button's menu); nil makes every language the recipe asks for.
    /// Home's Make Talking Head with no project to pick: a new project named
    /// after the file, holding the video, then the reel in it.
    func makeTalkingHeadInNewProject(_ video: VideoRecord) {
        guard let database else { return }
        // What makeTalkingHead would refuse, before any project is made for it.
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        guard transcriptFacts[video.id] != nil else {
            runMissingAnalysisSteps([.transcript], video: video)
            return
        }
        if let refusal = talkingHeadRefusal() { presentNotice("Make Talking Head", refusal); return }
        let name = (video.filename as NSString).deletingPathExtension
        let generation = profileGeneration
        let profileName = activeProfile.profileName
        func current() -> Bool { profileGeneration == generation && self.database === database }
        Task {
            do {
                let id = try await database.createProject(profileName: profileName,
                                                          name: name.isEmpty ? "Talking Head" : name,
                                                          videoIDs: [video.id])
                guard current() else { return }
                let fetched = try await database.fetchProjects()
                // The profile changed during the awaits: its project list and
                // jobs are not this library's.
                guard current() else { return }
                projects = fetched
                makeTalkingHead(video, projectID: id)
            } catch {
                guard current() else { return }
                presentError("Could not create the project", error)
            }
        }
    }

    func makeTalkingHead(_ video: VideoRecord, projectID: Int64? = nil, languages: [LanguageTarget]? = nil) {
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        guard transcriptFacts[video.id] != nil else {
            runMissingAnalysisSteps([.transcript], video: video)
            return
        }
        guard let projectID = projectID ?? (isHomeProject ? nil : activeProjectID) else {
            presentNotice("Make Talking Head", "Choose a project to make the reel in.")
            return
        }
        if let refusal = talkingHeadRefusal() { presentNotice("Make Talking Head", refusal); return }
        // The chosen project's languages, read once: what is checked is what is made.
        let projectLanguages = talkingHeadProjectLanguages(projectID)
        let targets = languages ?? talkingHeadTargets(video: video, languages: projectLanguages)
        let dubs = targets.compactMap(\.dubLanguage)
        let captions = talkingHeadCaptions(video: video)
        // A dub checks every speaker's voice and asks for the transcript
        // reviews first, as the wizards do; a skipped language is not made.
        generateCheckingTranscripts(panel: .sources, videos: [video], captions: captions, dubLanguages: dubs,
                                    lipSync: talkingHeadRecipeOptions(video: video, languages: projectLanguages)?.lipSync == true,
                                    recipeName: talkingHeadRecipe?.name) { [weak self] skipped in
            let kept = targets.filter { target in
                guard let code = target.dubLanguage else { return true }
                return !skipped.contains { LanguageTarget.sameCode($0, code) }
            }
            self?.startTalkingHeadJob(video, projectID: projectID, languages: kept, projectLanguages: projectLanguages)
        }
    }

    /// Why a Talking Head render cannot start now; nil when it can.
    private func talkingHeadRefusal() -> String? {
        if let refusal = wizardGenerateRefusal() { return refusal }
        if database == nil { return "No profile is open." }
        return nil
    }

    /// A Talking Head reel is being made (Sources' one-click job).
    var isTalkingHeadRunning: Bool { jobs.hasLiveTask(kind: .talkingHead) }

    /// Why no Generate (wizard, Express, Nano or Make Talking Head) can start
    /// now; nil when one can. The wizard's render and the Talking Head job
    /// share the engine and the selection rows, so each waits for the other.
    func wizardGenerateRefusal() -> String? {
        if isWizardRunning { return "Wait for the current Generate to finish." }
        if isTalkingHeadRunning { return "Wait for the Talking Head reel being made to finish." }
        return nil
    }

    /// The languages of the project a Talking Head reel is made in: a recipe
    /// set to Project's languages dubs into them.
    func talkingHeadProjectLanguages(_ projectID: Int64?) -> ProjectLanguages {
        resolvedLanguages(for: projectID.flatMap { id in projects.first { $0.id == id } } ?? activeProject)
    }

    /// Every language the Talking Head recipe makes for this video.
    func talkingHeadTargets(video: VideoRecord, languages: ProjectLanguages? = nil) -> [LanguageTarget] {
        guard let options = talkingHeadRecipeOptions(video: video, languages: languages) else { return [.native] }
        return LanguageTarget.all(for: options)
    }

    /// The recipe's captions: the spoken language's words reach the reel.
    func talkingHeadCaptions(video: VideoRecord) -> Bool {
        talkingHeadRecipeOptions(video: video)?.addCaptions ?? false
    }

    /// The dub languages the recipe asks for; empty with dub off (Sources'
    /// button is plain then, split when there are any).
    func talkingHeadDubLanguages(video: VideoRecord) -> [String] {
        talkingHeadRecipeOptions(video: video)?.effectiveDubLanguages ?? []
    }

    private func talkingHeadRecipeOptions(video: VideoRecord, languages: ProjectLanguages? = nil) -> WizardOptions? {
        guard let recipe = talkingHeadRecipe else { return nil }
        return talkingHeadOptions(NanoSettings.plain(profile: activeProfile).applying(recipe, profile: activeProfile),
                                  video: video, languages: languages)
    }

    /// The options a Talking Head reel renders with: Nano's reading of the
    /// recipe, always conversational, the one source only. A recipe set to
    /// Project's languages dubs into `languages` (the active project's when nil).
    func talkingHeadOptions(_ settings: NanoSettings, video: VideoRecord, languages: ProjectLanguages? = nil) -> WizardOptions {
        var options = settings.options(profile: activeProfile, conversational: true, bumpers: bumpers)
        options = resolvingProjectDubs(options, videos: [video], languages: languages)
        options.sourceVideoPaths = [video.path ?? ""]
        options.sourcesRestricted = true
        options.accountBenchmarks = igBenchmarks
        options.localHashtags = OnDevicePolicy.isEnabled(item: "hashtags", config: self.settings.ai)
        return options
    }

    /// One job, "Talking Head: <file>": the title is resolved once, the
    /// take is the whole (trimmed) clip, and the engine's render is awaited
    /// here, so Stop cancels it and the row ends when the reel exists.
    /// `projectLanguages`: the destination project's languages as the run
    /// was checked; nil reads them now.
    func startTalkingHeadJob(_ video: VideoRecord, projectID: Int64, languages: [LanguageTarget]? = nil,
                             projectLanguages: ProjectLanguages? = nil) {
        if let refusal = talkingHeadRefusal() { presentNotice("Make Talking Head", refusal); return }
        guard let database, let recipe = talkingHeadRecipe else { return }
        let projectLanguages = projectLanguages ?? talkingHeadProjectLanguages(projectID)
        let profile = activeProfile
        let generation = profileGeneration
        let wizard = wizard
        let ai = ai
        let project = projects.first { $0.id == projectID }
        let joinsProject = projectID != activeProjectID
        jobs.start(.talkingHead, title: "Talking Head: \(video.filename)", project: project,
                   profileGeneration: generation, subjectID: String(video.id)) { [weak self] log in
            guard let self else { return nil }
            func checkContext() throws {
                try Task.checkCancellation()
                guard self.profileGeneration == generation, self.database === database else { throw CancellationError() }
            }
            // Made from Home: the video joins the chosen project first.
            if joinsProject { try await database.assignVideos([video.id], to: projectID) }
            log("Reading the transcript")
            let rows = try await database.fetchTranscripts(videoID: video.id)
            try checkContext()
            guard rows.contains(where: { !$0.isTranslation }) else {
                throw AIError.unusableResponse("\(video.filename) has no transcript. Transcribe it first.")
            }
            var settings = NanoSettings.plain(profile: profile).applying(recipe, profile: profile)
            let range = TalkingHeadRange.seed(duration: video.duration, rows: rows,
                                              trimEdges: settings.fields["trimEdges"]?.bool == true)

            // The title, once: the video's remembered words, the recipe's
            // own, or written by the AI from the transcript.
            var title = ""
            if settings.bool("fixedOverlayEnabled"),
               let template = OverlayTextFill.template(named: settings.string("fixedOverlayTemplate"), in: OverlayTemplateStore.list()) {
                let design = WizardFixedOverlay.dynamicTexts(in: template.composition)
                let key = OverlayWords.Key(profile: profile.profileName, template: template.name, design: design, videoIDs: [video.id])
                var words: [String]?
                switch OverlayWords.step(texts: settings.overlayWords, key: key, entries: OverlayWords.entries(profile: profile.profileName)) {
                case .none: words = design.isEmpty ? [] : settings.overlayWords
                case .use(let remembered): words = remembered
                case .infer:
                    log("Writing the title")
                    let hints = WizardFixedOverlay.dynamicHints(in: template.composition)
                    words = await Task.detached(priority: .userInitiated) {
                        await OverlayWords.infer(template: template.name, design: design, slotHints: hints,
                                                 videos: [video], database: database, ai: ai)
                    }.value
                    try checkContext()
                    if let words {
                        // Nano and Express show the same words for this video.
                        OverlayWords.remember(words, for: key)
                        self.overlayWords.revision += 1
                    }
                }
                if let words {
                    settings.set(OverlayTextFill.textsKey, .string(WizardExpressExtras.joinedTexts(words)))
                    title = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    // Never the design's example words on the reel.
                    log("No title came back from the transcript; the reel has no title.")
                    settings.set("fixedOverlayEnabled", .bool(false))
                }
            }

            var options = self.talkingHeadOptions(settings, video: video, languages: projectLanguages)
            options.projectID = projectID
            let request = NanoReelRequest(projectID: projectID, video: video,
                                         clips: [NanoClip(start: range.lowerBound, end: range.upperBound)],
                                         settings: settings,
                                         title: title.isEmpty ? (video.filename as NSString).deletingPathExtension : title)
            let step1 = options.step1
            try await self.wizardSelectionSaveTask?.value
            try await self.sceneEditSaveTask?.value
            let take = try await database.nanoTake(request, options: step1)
            try checkContext()
            let batchID = UUID().uuidString
            try await AIRunCapture.context.withValue(AIRunCapture()) {
                let prepared = try await self.prepareWizardBatchTakes(database: database, profile: profile,
                    options: options, oneReel: true, cameraFocus: options.formatPreset == "podcast",
                    gatherTakes: { _ in [take] }, combine: { _, takes in takes[0] },
                    stage: { log($0) }, preparationSink: { _ in log })
                try checkContext()
                log("Rendering the reel")
                let targets = languages ?? LanguageTarget.all(for: prepared.options)
                try await wizard.makeReel(take: prepared.takes[0], options: prepared.options, profile: profile,
                                          database: database, batchID: batchID, tagTextPrepared: true,
                                          preparedTagFields: prepared.tagFields, languages: targets, emit: log)
            }
            try checkContext()
            let made = try await database.fetchGeneratedVideos(projectID: projectID)
                .filter { $0.batchID == batchID }.sorted { $0.id < $1.id }
            try checkContext()
            await self.refreshAllNow()
            // A profile switch during the refresh: the timelines would land in the other library.
            try checkContext()
            await self.recordWizardTimelines(made, projectID: projectID, formatName: options.formatPreset)
            if self.profileGeneration == generation, !made.isEmpty {
                let ids = Set(made.map(\.id))
                self.nano.finished = made + self.nano.finished.filter { !ids.contains($0.id) }
                for reel in made { self.nano.finishedVideoIDs[reel.id] = video.id }
            }
            log(title.isEmpty ? "Made without a title" : "Title: \(title)")
            return .talkingHead(TalkingHeadMade(projectID: projectID, videoID: video.id, generatedVideoID: made.first?.id,
                                                videoPath: video.path, title: title, recipe: recipe))
        }
    }

    // MARK: Open in Nano

    /// The finished job's Open in Nano: its project, the Nano tab, the video,
    /// and the recipe it was made with, so the remembered title shows. The
    /// project is loaded first: its load restores the project's own tab,
    /// which must not win over Nano.
    func openTalkingHeadInNeo(_ made: TalkingHeadMade) {
        let generation = profileGeneration
        Task {
            if let load = selectProject(made.projectID) { await load.value }
            guard generation == profileGeneration, activeProjectID == made.projectID else { return }
            isShowingProjectsHome = false
            selectedSection = .wizard
            wizardMode = .nano
            // Nano may not have opened in this profile yet: its look first,
            // so the recipe goes on top of it (and fills the title).
            if nano.generation != profileGeneration { nano.reset(generation: profileGeneration) }
            if nano.settingsProfile != activeProfile.profileName {
                nano.settings = NanoSettings.remembered(profile: activeProfile)
                nano.settingsProfile = activeProfile.profileName
            }
            let recipe = videoRecipe(id: made.recipe.id) ?? made.recipe
            let changesRecipe = nano.settings.recipeID != made.recipe.id
            if nano.sourcesProjectID == made.projectID, let video = nano.videos.first(where: { $0.id == made.videoID }) {
                // The video first: the recipe's title is filled for it.
                nanoOpen(video)
                if changesRecipe { nanoApply(recipe) }
                if let id = made.generatedVideoID, nano.finished.contains(where: { $0.id == id }) { nanoWatch(id) }
            } else {
                // The title is filled once the video's content is read.
                if changesRecipe {
                    nano.settingsBefore = nano.settings
                    nano.settings = nano.settings.applying(recipe, profile: activeProfile)
                    nanoSettingsChanged()
                }
                // Nano opens the remembered video when it next loads this project.
                if let path = made.videoPath {
                    UserDefaults.standard.set(path, forKey: NanoSettings.videoKey(profileName: activeProfile.profileName,
                                                                                 projectID: made.projectID))
                }
                nano.sourcesProjectID = nil
            }
        }
    }
}
