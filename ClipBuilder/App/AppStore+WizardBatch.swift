import Foundation

/// The render both wizards share: kept takes become separate videos or one
/// reel, rendered one after another with every caption requested up front,
/// traits and reports finishing while the next reel renders, and a timings
/// summary at the end. Express gathers its takes from its candidates; the
/// AI Wizard from its saved selections' best takes.
/// What the shared batch does with its takes: render them (Generate),
/// build each one's Builder timeline with every setting applied (Open in
/// Editor), or render each one small and plain for a framing check (Rough cut).
nonisolated enum WizardBatchMode: Equatable, Sendable {
    case render, openInEditor, roughCut
    /// Prepare the reel's dub and open its review; nothing is rendered.
    case dubReview
    /// A recipe's double-click: a rough cut of the opening seconds, rendered
    /// straight away and opened in the rough cut sheet.
    case quickPreview(seconds: Double)
    /// Nano's Play: the whole rough cut rendered straight away and played
    /// on the page; no sheet opens.
    case inlineRoughCut

    /// Both rough cut modes: small, plain, with Express's Overlays tab.
    var isRoughCut: Bool {
        switch self {
        case .roughCut, .quickPreview, .inlineRoughCut: true
        default: false
        }
    }
}

/// The batch's takes after the shared preparation, and the options they render with.
nonisolated struct WizardBatchTakes: Sendable {
    var takes: [WizardSelectionTake]
    var options: WizardOptions
    var tagFields: [PersonTagField]
}

/// A batch made from the Nano tab: its reels show on the tab, not in the
/// results sheet, and its rough cuts come back to it.
struct NanoBatch {
    static let namespace = "neo"
    var onReels: @MainActor ([GeneratedVideoRecord]) -> Void
}

extension AppStore {
    /// The steps Generate and Open in Editor share: gather the takes, choose
    /// the camera focus, combine into one reel, write the name tag text, and
    /// the one-reel hard-cut default.
    func prepareWizardBatchTakes(database: Database, profile: BrandProfile, options: WizardOptions,
                                 oneReel: Bool, cameraFocus: Bool,
                                 gatherTakes: @Sendable (Database) async throws -> [WizardSelectionTake],
                                 combine: @Sendable (Database, [WizardSelectionTake]) async throws -> WizardSelectionTake,
                                 stage: (String) -> Void,
                                 preparationSink: (_ stage: String?) -> @Sendable (String) -> Void) async throws -> WizardBatchTakes {
        let wizard = wizard
        var takes = try await gatherTakes(database)
        guard !takes.isEmpty else { throw WizardSelectionError.missingTake }
        if cameraFocus, options.requestedFraming.subject == .auto,
           takes.contains(where: { $0.plan.framing == nil }) {
            let name = "Choosing camera focus"
            stage(name)
            let emit = preparationSink(name)
            takes = try await WizardTiming.measure("camera focus", emit: emit) {
                try await wizard.chooseCameraFocus(takes: takes, options: options,
                                                   profile: profile, database: database, emit: emit)
            }
        }
        if oneReel, takes.count > 1 {
            try Task.checkCancellation()
            takes = [try await combine(database, takes)]
        }
        var tagFields: [PersonTagField] = []
        if options.usesNameTags, var tagPlan = takes.first?.plan {
            tagPlan.clips = takes.flatMap { $0.plan.clips }
            let scenes = try await database.fetchScenes(ids: SceneReferences.ids(in: tagPlan))
            let emit = preparationSink(nil)
            tagFields = try await WizardTiming.measure("tag text", emit: emit) {
                try await wizard.prepareTagText(plan: tagPlan, options: options, profile: profile,
                    sceneMap: Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, $0) }),
                    database: database, emit: emit)
            }
        }
        var renderOptions = options
        // One reel joins takes with hard cuts unless the user chose a transition.
        if oneReel, options.transitionChoice == nil {
            renderOptions.allowedTransitions = ["cut"]
        }
        return WizardBatchTakes(takes: takes, options: renderOptions, tagFields: tagFields)
    }

    func generateWizardBatch(projectID: Int64, options: WizardOptions, oneReel: Bool, cameraFocus: Bool,
                             formatName: String, stopMessage: String, failureTitle: String,
                             gatherTakes: @escaping @Sendable (Database) async throws -> [WizardSelectionTake],
                             combine: @escaping @Sendable (Database, [WizardSelectionTake]) async throws -> WizardSelectionTake,
                             source: WizardRunResults.Source = .wizard,
                             highlight: WizardHighlightCapture? = nil,
                             mode: WizardBatchMode = .render,
                             roughCutOverlays: RoughCutOverlays? = nil,
                             nano: NanoBatch? = nil,
                             languages: [LanguageTarget]? = nil,
                             onResults: @escaping @MainActor () -> Void = {}) {
        // A recipe's own AI models ride with every task the batch starts
        // (`AITaskRouting`): the jobs' tasks inherit the task-local.
        AITaskRouting.$overrides.withValue(AITaskRouting.cleaned(options.aiModels) ?? [:]) {
            routedWizardBatch(projectID: projectID, options: options, oneReel: oneReel, cameraFocus: cameraFocus,
                              formatName: formatName, stopMessage: stopMessage, failureTitle: failureTitle,
                              gatherTakes: gatherTakes, combine: combine, source: source, highlight: highlight,
                              mode: mode, roughCutOverlays: roughCutOverlays, nano: nano, languages: languages,
                              onResults: onResults)
        }
    }

    private func routedWizardBatch(projectID: Int64, options: WizardOptions, oneReel: Bool, cameraFocus: Bool,
                                   formatName: String, stopMessage: String, failureTitle: String,
                             gatherTakes: @escaping @Sendable (Database) async throws -> [WizardSelectionTake],
                             combine: @escaping @Sendable (Database, [WizardSelectionTake]) async throws -> WizardSelectionTake,
                             source: WizardRunResults.Source = .wizard,
                             highlight: WizardHighlightCapture? = nil,
                             mode: WizardBatchMode = .render,
                             roughCutOverlays: RoughCutOverlays? = nil,
                             nano: NanoBatch? = nil,
                             languages: [LanguageTarget]? = nil,
                             onResults: @escaping @MainActor () -> Void = {}) {
        guard let database else { return }
        if let refusal = wizardGenerateRefusal() {
            presentNotice(mode == .render ? "Generate" : "Wait a moment", refusal)
            return
        }
        // Nano stamps its own recipe.
        let options = nano == nil ? stampingRecipe(options, express: source == .express) : options
        let namespace = nano != nil ? NanoBatch.namespace
            : source == .express ? WizardAssistant.expressNamespace : WizardAssistant.fullNamespace
        switch mode {
        case .openInEditor:
            openWizardBatchInEditor(database: database, projectID: projectID, options: options, oneReel: oneReel,
                                    cameraFocus: cameraFocus, gatherTakes: gatherTakes, combine: combine)
            return
        case .dubReview:
            reviewWizardBatchDub(database: database, projectID: projectID, options: options, oneReel: oneReel,
                                 cameraFocus: cameraFocus, gatherTakes: gatherTakes, combine: combine)
            return
        case .roughCut:
            // Preview opens the sheet with the cuts prepared, not rendered;
            // Play in the sheet renders them.
            // Express's sheet starts its Overlays tab from the page's choices.
            renderWizardBatchRoughCut(database: database, projectID: projectID, options: options, oneReel: oneReel,
                                      cameraFocus: cameraFocus, gatherTakes: gatherTakes, combine: combine,
                                      namespace: namespace,
                                      extras: RoughCutExtras(overlays: roughCutOverlays), renderCuts: false)
            return
        case .inlineRoughCut:
            renderWizardBatchRoughCut(database: database, projectID: projectID, options: options, oneReel: oneReel,
                                      cameraFocus: cameraFocus, gatherTakes: gatherTakes, combine: combine,
                                      namespace: namespace, extras: RoughCutExtras(overlays: roughCutOverlays),
                                      renderCuts: true, inline: true)
            return
        case .quickPreview(let seconds):
            renderWizardBatchRoughCut(database: database, projectID: projectID, options: options, oneReel: oneReel,
                                      cameraFocus: cameraFocus, gatherTakes: gatherTakes, combine: combine,
                                      namespace: namespace,
                                      extras: RoughCutExtras(look: options.lookPreset, transition: options.transitionChoice,
                                                             overlays: roughCutOverlays, maxSeconds: seconds), renderCuts: true)
            return
        case .render:
            // A rough cut, Open in Editor or dub review still preparing this
            // project's takes writes the same rows (camera focus, combine).
            guard !isWizardBatchJobRunning(projectID: projectID) else { return }
        }
        let profile = activeProfile
        let generation = profileGeneration
        let wizard = wizard
        // Every language the options ask for, unless the caller picked some.
        let languageTargets = languages ?? LanguageTarget.all(for: options)
        beginWizardSelectionWork(projectID: projectID, stage: "Making reel 1", options: options)
        let timings = WizardTiming.Collector()
        let batchStarted = ContinuousClock.now
        let shown = WizardBatchResultsShown()
        wizardTask = Task {
            await AIRunCapture.context.withValue(AIRunCapture()) {
                defer { finishWizardSelectionWork(generation: generation) }
                var renderBatches: Set<String> = []
                // Timing lines fold into one summary per reel; everything else is logged.
                // Stage detail only follows lines from the stage on screen.
                func sink(group: String, stage: String? = nil, prefix: String = "") -> @Sendable (String) -> Void {
                    { message in
                        if timings.record(message, group: group) { return }
                        let line = message.hasPrefix("VIDEO:") ? message : prefix + message
                        Task { @MainActor in
                            guard generation == self.profileGeneration, self.isWizardRunning else { return }
                            self.appendLog(\.wizardLog, [line])
                            if let stage, self.wizardStatus?.stage == stage { self.wizardStatus?.detail = message }
                        }
                    }
                }
                do {
                    try await wizardSelectionSaveTask?.value
                    try await sceneEditSaveTask?.value
                    let prepared = try await prepareWizardBatchTakes(database: database, profile: profile,
                        options: options, oneReel: oneReel, cameraFocus: cameraFocus,
                        gatherTakes: gatherTakes, combine: combine,
                        stage: { stage in
                            wizardStatus = WizardRunStatus(stage: stage, fraction: 0)
                            appendLog(\.wizardLog, [stage])
                        },
                        preparationSink: { stage in sink(group: "Preparation", stage: stage) })
                    let takes = prepared.takes
                    let renderOptions = prepared.options
                    let tagFields = prepared.tagFields
                    // Each separate video owns a timeline, rather than becoming another version of the first.
                    let batches = takes.map { _ in UUID().uuidString }
                    renderBatches = Set(batches)
                    let count = takes.count
                    let preparedTagFields = tagFields
                    // Reels render one after another; each reel's traits and
                    // report run while the next reel renders.
                    try await WizardReelBatch.run(count: count, render: { index in
                        guard await generation == self.profileGeneration else { throw CancellationError() }
                        let stage = "Making reel \(index + 1) of \(count)"
                        await MainActor.run {
                            self.wizardStatus = WizardRunStatus(stage: stage, fraction: Double(index) / Double(count))
                            self.appendLog(\.wizardLog, [stage])
                        }
                        return try await wizard.makeReel(take: takes[index], options: renderOptions, profile: profile,
                            database: database, batchID: batches[index], tagTextPrepared: true,
                            preparedTagFields: preparedTagFields, deferFinish: true, languages: languageTargets,
                            emit: sink(group: "Reel \(index + 1) of \(count)", stage: stage))
                    }, finishEmit: { index, line in
                        sink(group: "Reel \(index + 1) of \(count)", prefix: "Reel \(index + 1): ")(line)
                    }, waiting: { pending in
                        Task { @MainActor in
                            guard generation == self.profileGeneration, self.isWizardRunning else { return }
                            self.wizardStatus = WizardRunStatus(
                                stage: pending == 1 ? "Finishing the last reel" : "Finishing \(pending) reels", fraction: 1)
                        }
                    }, rendered: {
                        // Every reel exists: show them while traits, reports
                        // and critiques finish.
                        await self.showWizardBatchResults(database: database, projectID: projectID,
                            batches: Set(batches), source: source, generation: generation,
                            formatName: formatName, highlight: highlight, shown: shown, nano: nano, onResults: onResults)
                    })
                } catch is CancellationError {
                    if generation == profileGeneration { appendLog(\.wizardLog, [stopMessage]) }
                } catch {
                    if generation == profileGeneration { presentError(failureTitle, error) }
                }
                guard generation == profileGeneration else { return }
                if !timings.groupNames.isEmpty {
                    appendLog(\.wizardLog, timings.summaryLines(total: WizardTiming.seconds(batchStarted.duration(to: .now))))
                }
                await refreshAllNow()
                guard generation == profileGeneration else { return }
                await refreshWizardSelections()
                let fresh = ((try? await database.fetchGeneratedVideos(projectID: projectID)) ?? [])
                    .filter { renderBatches.contains($0.batchID ?? "") }.sorted { $0.id < $1.id }
                guard generation == profileGeneration else { return }
                if !fresh.isEmpty {
                    if let id = shown.id {
                        // The sheet opened as the reels rendered, and their timelines
                        // and highlights were recorded then: it gets the critiques now.
                        if wizardResults?.id == id { wizardResults?.videos = fresh }
                        nano?.onReels(fresh)
                    } else {
                        onResults()
                        if let nano { nano.onReels(fresh) }
                        else { wizardResults = WizardRunResults(videos: fresh, source: source) }
                        await recordWizardTimelines(fresh, projectID: projectID, formatName: formatName)
                        if let highlight, generation == profileGeneration { await recordHighlights(forGenerated: fresh, projectID: projectID, capture: highlight) }
                    }
                }
            }
        }
    }

    /// Opens the results sheet on a batch's reels once they are all
    /// rendered, while their finishing work still runs, and records their
    /// timelines and highlights (neither waits on the finishing work).
    private func showWizardBatchResults(database: Database, projectID: Int64, batches: Set<String>,
                                        source: WizardRunResults.Source, generation: Int,
                                        formatName: String, highlight: WizardHighlightCapture?,
                                        shown: WizardBatchResultsShown, nano: NanoBatch?,
                                        onResults: @MainActor () -> Void) async {
        func current() -> Bool { !Task.isCancelled && generation == profileGeneration && isWizardRunning }
        await refreshAllNow()
        guard current() else { return }
        let fresh = ((try? await database.fetchGeneratedVideos(projectID: projectID)) ?? [])
            .filter { batches.contains($0.batchID ?? "") }.sorted { $0.id < $1.id }
        guard current(), !fresh.isEmpty else { return }
        onResults()
        let results = WizardRunResults(videos: fresh, source: source)
        if let nano { nano.onReels(fresh) } else { wizardResults = results }
        shown.id = results.id
        await recordWizardTimelines(fresh, projectID: projectID, formatName: formatName)
        // Highlights write through the active profile's database.
        guard generation == profileGeneration else { return }
        if let highlight { await recordHighlights(forGenerated: fresh, projectID: projectID, capture: highlight) }
    }

    /// The AI Wizard's Generate: every selection in this project that has a
    /// best take renders with the Settings card's look, as separate videos or
    /// one reel, like Express's kept candidates.
    func generateWizardSelections(options: WizardOptions, oneReel: Bool, selectionIDs: Set<Int64>? = nil,
                                  mode: WizardBatchMode = .render, languages: [LanguageTarget]? = nil) {
        guard let projectID = activeProjectID else { return }
        let kept = wizardSelections.filter {
            $0.selection.projectID == projectID && $0.selection.bestTakeID != nil
                && (selectionIDs?.contains($0.id) ?? true)
        }
        guard !kept.isEmpty else { return }
        let refs = kept.map { ($0.id, $0.selection.bestTakeID!) }
        let combinedName = kept.count == 1 ? kept[0].selection.name : "\(kept[0].selection.name) + \(kept.count - 1) more"
        var options = options
        options.projectID = projectID
        options.accountBenchmarks = igBenchmarks
        options.localHashtags = OnDevicePolicy.isEnabled(item: "hashtags", config: settings.ai)
        let highlight = WizardHighlightCapture(flow: .fullSelection, settings: highlightSettings(options: options))
        generateWizardBatch(projectID: projectID, options: options, oneReel: oneReel,
                            cameraFocus: options.formatPreset == "podcast" || options.formatPreset == "interview",
                            formatName: options.formatPreset,
                            stopMessage: "Render stopped.", failureTitle: "Could not make the reels",
                            gatherTakes: { database in
            var takes: [WizardSelectionTake] = []
            for (selectionID, takeID) in refs {
                try Task.checkCancellation()
                guard let selection = try await database.wizardSelection(id: selectionID), selection.projectID == projectID else {
                    throw WizardSelectionError.missingSelection
                }
                let saved = try await database.fetchWizardSelectionTakes(selectionID: selectionID)
                guard let take = saved.first(where: { $0.id == takeID }) else { throw WizardSelectionError.missingTake }
                takes.append(take)
            }
            return takes
        }, combine: { database, takes in
            try await database.recordCombinedWizardTake(projectID: projectID, name: combinedName,
                                                        takes: takes, options: options.step1)
        }, highlight: highlight, mode: mode, languages: languages)
    }

    /// True while an Open in Editor job is building timelines for this project.
    func isOpeningWizardInEditor(projectID: Int64?) -> Bool {
        guard let projectID else { return false }
        return jobs.running.contains { $0.kind == .openInEditor && $0.projectID == projectID }
    }

    /// True while a rough cut is rendering for this project.
    func isRoughCutRunning(projectID: Int64?) -> Bool {
        guard let projectID else { return false }
        return jobs.running.contains { $0.kind == .roughCut && $0.projectID == projectID }
    }

    /// True while either Builder-bound batch job (Open in Editor, Rough cut)
    /// runs for this project; Generate and both buttons wait for it.
    func isWizardBatchJobRunning(projectID: Int64?) -> Bool {
        isOpeningWizardInEditor(projectID: projectID) || isRoughCutRunning(projectID: projectID)
            || isPreparingDubReview(projectID: projectID)
    }

    /// Where one rough cut job's files live: per profile database and per
    /// job, so a review still on screen never sees another job's files.
    nonisolated static func roughCutDirectory(database: Database, jobID: UUID) -> URL {
        SettingsStore.cacheDirectory.appendingPathComponent("rough-cuts", isDirectory: true)
            .appendingPathComponent(database.path.deletingPathExtension().lastPathComponent, isDirectory: true)
            .appendingPathComponent(jobID.uuidString, isDirectory: true)
    }

    /// Deletes rough cut folders no retained job result still points at.
    /// The listing and deleting run off the main actor; which folders are
    /// live is read on it after the listing, so a folder another job claims
    /// meanwhile (claimed before it is made) is never in the doomed set.
    private func pruneRoughCuts(keeping current: URL) async {
        let root = current.deletingLastPathComponent()
        guard let folders = try? await AppJobWork.run({
            try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        }) else { return }
        let live = Set(jobs.items.flatMap { job -> [URL] in
            guard case .roughCut(let review)? = job.result else { return [] }
            return review.cuts.compactMap { $0.url?.deletingLastPathComponent() }
        }).union([current]).union(roughCutDirectoriesInUse).map(\.standardizedFileURL)
        let doomed = folders.filter { !live.contains($0.standardizedFileURL) }
        guard !doomed.isEmpty else { return }
        // Not tied to the job: a Stop must not leave half the old folders.
        await Task.detached(priority: .utility) {
            for folder in doomed { try? FileManager.default.removeItem(at: folder) }
        }.value
    }

    /// Rough cut: the batch's shared preparation with every non-framing
    /// layer turned off (`WizardRoughCut.options`), each take's document
    /// built as Open in Editor would, stripped (`WizardRoughCut.strip`) and
    /// rendered small through the exact-preview path. Nothing is saved to
    /// the library; the files sit in the cache until the next rough cut of
    /// the project. The result opens a player sheet with Generate.
    /// `renderCuts: false` stops after the documents are built: the review
    /// carries unrendered cuts and their preview clips, and the sheet's Play
    /// starts the render (`rerunRoughCut`).
    @discardableResult
    private func renderWizardBatchRoughCut(database: Database, projectID: Int64, options: WizardOptions,
                                           oneReel: Bool, cameraFocus: Bool,
                                           gatherTakes: @escaping @Sendable (Database) async throws -> [WizardSelectionTake],
                                           combine: @escaping @Sendable (Database, [WizardSelectionTake]) async throws -> WizardSelectionTake,
                                           namespace: String, requestID: UUID = UUID(),
                                           extras: RoughCutExtras = RoughCutExtras(), renderCuts: Bool = true,
                                           inline: Bool = false) -> UUID? {
        guard !isWizardBatchJobRunning(projectID: projectID) else { return nil }
        let profile = activeProfile
        let generation = profileGeneration
        let wizard = wizard
        let renderer = multitrackRenderer
        let project = projects.first { $0.id == projectID } ?? activeProject
        let roughOptions = WizardRoughCut.options(options, extras: extras)
        let pauseEligibilityOptions = WizardRoughCut.pauseEligibilityOptions(options, extras: extras, oneReel: oneReel)
        let jobID = UUID()
        let directory = Self.roughCutDirectory(database: database, jobID: jobID)
        // The request outlives the job so the review sheet can run it again
        // with other framing; requests no retained review points at go.
        var retained = Set(jobs.items.compactMap { job -> UUID? in
            guard case .roughCut(let review)? = job.result else { return nil }
            return review.requestID
        })
        // A rough cut still running in another project keeps its request too.
        retained.formUnion(roughCutRequests.filter { isRoughCutRunning(projectID: $0.value.projectID) }.keys)
        // A Regenerate keeps the timelines its request already built.
        let builtDocuments = roughCutRequests[requestID]?.documents ?? [:]
        roughCutRequests = roughCutRequests.filter { retained.contains($0.key) }
        roughCutRequests[requestID] = RoughCutRequest(projectID: projectID, options: options, oneReel: oneReel,
            cameraFocus: cameraFocus, gatherTakes: gatherTakes, combine: combine, namespace: namespace,
            documents: builtDocuments)
        let framing = options.requestedFraming
        let canvasAspect = options.renderSettings.aspectRatio
        let strikeRevision = strikeHighlightRevision
        let drawingRevision = telestrationRevision
        let useMusic = pauseEligibilityOptions.useMusic, musicFolder = pauseEligibilityOptions.musicFolder
        let musicTrack = pauseEligibilityOptions.musicTrack
        let title = extras.maxSeconds.map { "\(Int($0)) s preview" } ?? (renderCuts ? "Rough cut" : "Rough cut preview")
        return jobs.start(.roughCut, title: "\(title) — \(project?.name ?? "Project")", project: project,
                   profileGeneration: generation, subjectID: "wizard-rough-\(projectID)") { [weak self] log in
            guard let self else { return nil }
            func checkContext() throws {
                try Task.checkCancellation()
                guard self.profileGeneration == generation, self.database === database else { throw CancellationError() }
            }
            try await self.wizardSelectionSaveTask?.value
            try await self.sceneEditSaveTask?.value
            let prepared = try await self.prepareWizardBatchTakes(database: database, profile: profile,
                options: roughOptions, oneReel: oneReel, cameraFocus: cameraFocus,
                gatherTakes: gatherTakes, combine: combine,
                stage: { log($0) }, preparationSink: { _ in log })
            // Preparation can return after a Stop; nothing on disk changes until
            // the job is known to be current.
            try checkContext()
            let count = prepared.takes.count
            if renderCuts {
                // Claimed before pruning so another project's rough cut,
                // starting while this one renders, leaves the folder alone.
                self.roughCutDirectoriesInUse.insert(directory)
            }
            // The folder belongs to the review once the job returns it; until
            // then a failure or Stop takes it away. AppJobs stores the result
            // in the same main-actor turn the body returns, so releasing the
            // claim here leaves no window where the folder is unowned. The
            // release is registered before the folder is made, so a failed
            // createDirectory does not keep the claim for the session.
            var handedOver = false
            defer {
                if renderCuts {
                    self.roughCutDirectoriesInUse.remove(directory)
                    if !handedOver {
                        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
                    }
                }
            }
            if renderCuts {
                await self.pruneRoughCuts(keeping: directory)
                try await AppJobWork.run {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                }
            }
            var cuts: [RoughCut] = []
            var failures: [String] = []
            var previewClips: [WizardPreviewClip] = []
            let editing = profile.editing ?? ProfileEditingDefaults(seedingFrom: SettingsStore.loadSettings())
            try await WizardStrikeHighlightSnapshot.$current.withValue(WizardStrikeHighlightSnapshot()) {
            for (index, take) in prepared.takes.enumerated() {
                try checkContext()
                log("PROGRESS:\(Double(index) / Double(max(1, count)))")
                log(renderCuts ? (count == 1 ? "Rendering the rough cut…" : "Rendering rough cut \(index + 1) of \(count)…")
                    : (count == 1 ? "Preparing the rough cut…" : "Preparing rough cut \(index + 1) of \(count)…"))
                let selectionName = try? await database.wizardSelection(id: take.selectionID)?.name
                try checkContext()
                let base = selectionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let name = base.isEmpty ? (count == 1 ? "Rough cut" : "Rough cut \(index + 1)") : base
                do {
                    // Read per take: an edit made while the job runs changes it.
                    let music = await WizardRoughCut.musicFingerprint(useMusic: useMusic, folder: musicFolder, track: musicTrack)
                    try checkContext()
                    let footage = self.roughCutFootage(music: music)
                    let key = WizardRoughCut.documentKey(take: take, options: prepared.options,
                        eligibility: pauseEligibilityOptions, tagFields: prepared.tagFields, profile: profile,
                        extras: extras, footage: footage)
                    let document: TimelineDocument
                    if let key, let built = self.roughCutRequests[requestID]?.documents[key] {
                        log("Reusing the prepared timeline")
                        document = built
                    } else {
                        document = WizardRoughCut.strip(try await wizard.editorDocument(take: take, options: prepared.options,
                            profile: profile, database: database, tagTextPrepared: true,
                            preparedTagFields: prepared.tagFields, pauseEligibilityOptions: pauseEligibilityOptions,
                            emit: log), extras: extras)
                        try checkContext()
                        // Kept only if nothing it was built from changed meanwhile.
                        if let key {
                            let music = await WizardRoughCut.musicFingerprint(useMusic: useMusic, folder: musicFolder, track: musicTrack)
                            try checkContext()
                            if self.roughCutFootage(music: music) == footage {
                                // One timeline per take: the latest settings replace older ones.
                                let prefix = "\(take.id)\u{1F}"
                                // Read, then write: reading the dictionary inside its own
                                // optional-chained assignment is an exclusivity conflict.
                                if var request = self.roughCutRequests[requestID] {
                                    request.documents = request.documents.filter { !$0.key.hasPrefix(prefix) }
                                    request.documents[key] = document
                                    self.roughCutRequests[requestID] = request
                                }
                            }
                        }
                    }
                    try checkContext()
                    let sceneIDs = Set(take.sceneIDs).union(document.videoTrack.compactMap(\.sceneID))
                    let scenes = try await database.fetchScenes(ids: sceneIDs)
                    try checkContext()
                    let takeClips = WizardPreviewClips.rendered(document, take: take, name: name, scenes: scenes,
                                                                xfadeDuration: editing.transitions.xfadeDuration)
                    let fillerCuts = WizardPreviewClips.fillerMarkers(of: document, scenes: scenes,
                                                                      xfadeDuration: editing.transitions.xfadeDuration)
                    guard renderCuts else {
                        cuts.append(RoughCut(url: nil, name: name, duration: RoughCut.plannedDuration(of: takeClips),
                                             takeID: take.id, fillerCuts: fillerCuts))
                        previewClips += takeClips
                        continue
                    }
                    let result = try await renderer.render(document: document, scenes: scenes, profile: profile,
                                                           database: database, preview: true, emit: log)
                    // The exact-preview path leaves its file to the caller.
                    defer { try? FileManager.default.removeItem(at: result.url) }
                    try checkContext()
                    let destination = directory.appendingPathComponent("rough-\(index + 1).mp4")
                    var duration = result.duration
                    if let maxSeconds = extras.maxSeconds, duration > maxSeconds + 0.05 {
                        try await WizardRoughCut.cut(result.url, to: maxSeconds, into: destination)
                        duration = maxSeconds
                    } else {
                        // A whole clip copy; off the main actor the job body runs on.
                        let source = result.url
                        try await AppJobWork.run { try FileManager.default.copyItemReplacing(at: source, to: destination) }
                    }
                    cuts.append(RoughCut(url: destination, name: name, duration: duration, takeID: take.id,
                                         fillerCuts: fillerCuts.filter { extras.maxSeconds == nil || $0.time < duration }))
                    previewClips += extras.maxSeconds == nil ? takeClips : WizardRoughCut.limited(takeClips, to: duration)
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    try checkContext()
                    failures.append(name)
                    self.logEvent("job", "Rough cut: \"\(name)\" failed: \(error.userMessage)")
                    log("Could not render \"\(name)\": \(error.userMessage)")
                }
            }
            }
            try checkContext()
            let failureNote = failures.isEmpty ? ""
                : " Failed: \(failures.map { "\"\($0)\"" }.joined(separator: ", "))."
            guard !cuts.isEmpty else {
                let verb = renderCuts ? "render" : "prepare"
                throw AppJobEmptyResult(message: count == 1 ? "Could not \(verb) the rough cut.\(failureNote)"
                                        : "Could not \(verb) any of the \(count) rough cuts.\(failureNote)")
            }
            log((renderCuts ? (cuts.count == 1 ? "Rough cut ready (\(cuts[0].duration.timecode))." : "\(cuts.count) rough cuts ready.")
                : (cuts.count == 1 ? "Rough cut prepared; press play to render it." : "\(cuts.count) rough cuts prepared; press play to render them."))
                + failureNote)
            handedOver = true
            // What the sheet's framing rows need: the recordings behind the
            // takes and their footage type.
            let takeScenes = try await database.fetchScenes(ids: Set(prepared.takes.flatMap { take in
                take.sceneIDs + take.plan.clips.map(\.sceneID) }))
            let videoIDs = Array(Set(takeScenes.map(\.videoID))).sorted()
            let sourceType = videoIDs.lazy.compactMap { id in self.videos.first { $0.id == id }?.type }.first ?? .other
            return .roughCut(RoughCutReview(projectID: projectID, cuts: cuts, namespace: namespace, requestID: requestID,
                framing: framing, sourceType: sourceType, videoIDs: videoIDs, canvasAspect: canvasAspect,
                extras: extras, previewClips: previewClips,
                strikeRevision: strikeRevision, drawingRevision: drawingRevision, inline: inline ? true : nil))
        }
    }

    /// The state of the footage a rough-cut timeline is built from, for
    /// `WizardRoughCut.documentKey`: scenes, recordings, transcripts, people
    /// and their tag text, strike marks, drawings and the music the cuts may
    /// snap to (`WizardRoughCut.musicFingerprint`).
    private func roughCutFootage(music: String) -> String {
        let counters = [scenesVersion, videosVersion, transcriptCountsVersion, videoPeopleVersion,
                        personTagFieldsVersion, strikeHighlightRevision, telestrationRevision].map(String.init)
        return (counters + [music]).joined(separator: "|")
    }

    /// The review sheet's "Regenerate": the same takes, page and options
    /// as the stored request, with the sheet's framing, effect and
    /// transition. A new job; the open sheet watches it by the returned id
    /// and swaps in its cuts.
    @discardableResult
    func rerunRoughCut(requestID: UUID, framing: Framing, extras: RoughCutExtras = RoughCutExtras()) -> UUID? {
        guard let database, let request = roughCutRequests[requestID] else {
            presentNotice("Rough cut", "That rough cut's request is gone. Start a new one from the page.")
            return nil
        }
        guard !isWizardRunning, !isWizardBatchJobRunning(projectID: request.projectID) else {
            presentNotice("Rough cut", "The Wizard is already working on this project.")
            return nil
        }
        var options = request.options
        options.framing = framing
        roughCutRequests[requestID]?.options = options
        // The recipe's own AI models, as when the rough cut was first made.
        return AITaskRouting.$overrides.withValue(AITaskRouting.cleaned(options.aiModels) ?? [:]) {
            renderWizardBatchRoughCut(database: database, projectID: request.projectID, options: options,
                                      oneReel: request.oneReel, cameraFocus: request.cameraFocus,
                                      gatherTakes: request.gatherTakes, combine: request.combine,
                                      namespace: request.namespace, requestID: requestID, extras: extras)
        }
    }

    /// True while a review-only dub is being prepared for this project.
    func isPreparingDubReview(projectID: Int64?) -> Bool {
        guard let projectID else { return false }
        return jobs.running.contains { $0.kind == .dub && $0.subjectID == "wizard-dub-review-\(projectID)" }
    }

    /// Review dub, without Generate: the batch's shared preparation, then the
    /// first reel's take becomes the document Generate would render
    /// (`WizardEngine.editorDocument`, which also prepares its dub) and its
    /// dub opens for review. Saving the review remembers the voices and the
    /// reworded lines, which the next Generate picks up; no video is rendered.
    private func reviewWizardBatchDub(database: Database, projectID: Int64, options: WizardOptions,
                                      oneReel: Bool, cameraFocus: Bool,
                                      gatherTakes: @escaping @Sendable (Database) async throws -> [WizardSelectionTake],
                                      combine: @escaping @Sendable (Database, [WizardSelectionTake]) async throws -> WizardSelectionTake) {
        guard !isPreparingDubReview(projectID: projectID), !isWizardBatchJobRunning(projectID: projectID) else { return }
        let languages = options.effectiveDubLanguages
        guard !languages.isEmpty else {
            presentNotice("Review dub", "Turn Dub on and choose a language first.")
            return
        }
        let profile = activeProfile
        let generation = profileGeneration
        let wizard = wizard
        let project = projects.first { $0.id == projectID } ?? activeProject
        let names = Dictionary(people.map { ($0.key, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        jobs.start(.dub, title: "Prepare dub review — \(project?.name ?? "Project")", project: project,
                   profileGeneration: generation, subjectID: "wizard-dub-review-\(projectID)") { [weak self] log in
            guard let self else { return nil }
            try await self.wizardSelectionSaveTask?.value
            try await self.sceneEditSaveTask?.value
            let prepared = try await self.prepareWizardBatchTakes(database: database, profile: profile,
                options: options, oneReel: oneReel, cameraFocus: cameraFocus,
                gatherTakes: gatherTakes, combine: combine,
                stage: { log($0) }, preparationSink: { _ in log })
            func checkContext() throws {
                try Task.checkCancellation()
                guard self.profileGeneration == generation, self.database === database else { throw CancellationError() }
            }
            try checkContext()
            guard let take = prepared.takes.first else {
                throw AppJobEmptyResult(message: "There is no reel to dub yet. Keep footage first.")
            }
            if prepared.takes.count > 1 { log("Reviewing the first of \(prepared.takes.count) reels.") }
            // Every dub language Generate makes, reviewed in one sheet.
            var reviews: [DubPreparation.Prepared] = []
            for language in languages {
                log(languages.count > 1 ? "Preparing the \(DubLanguageChoices.languageName(language)) dub…" : "Preparing the dub…")
                let languageOptions = LanguageTarget.options(prepared.options, for: .dub(language), runIncludesDub: true)
                let document = try await WizardStrikeHighlightSnapshot.$current.withValue(WizardStrikeHighlightSnapshot()) {
                    try await wizard.editorDocument(take: take, options: languageOptions, profile: profile,
                        database: database, tagTextPrepared: true, preparedTagFields: prepared.tagFields, emit: log)
                }
                // The cards the document points at are only needed by a timeline that is kept.
                let cardFolders = Set(document.videoTrack.compactMap(\.videoFile)
                    .filter { WizardEngine.isWizardCard($0) }
                    .map { URL(fileURLWithPath: $0).deletingLastPathComponent() })
                let root = WizardEngine.wizardCardsRoot.path
                let doomed = cardFolders.filter { $0.deletingLastPathComponent().path == root }
                if !doomed.isEmpty {
                    Task.detached(priority: .utility) { for folder in doomed { try? FileManager.default.removeItem(at: folder) } }
                }
                try checkContext()
                // The render left this language out (the reel is spoken in
                // it, or mutes its source) or found no speech for it: the
                // other languages are still reviewed.
                guard let settings = document.dub, let lines = document.dubLines, !lines.isEmpty else {
                    log("\(DubLanguageChoices.languageName(language)): nothing to dub, left out of the review.")
                    continue
                }
                let scenes = try await database.fetchScenes(ids: Set(document.videoTrack.compactMap(\.sceneID)))
                try checkContext()
                reviews.append(await DubPreparation.reopening(document: document, scenes: scenes, settings: settings,
                                                              lines: lines, speakerNames: names, database: database))
                try checkContext()
            }
            guard !reviews.isEmpty else { throw AppJobEmptyResult(message: "This reel has no speech to dub.") }
            return .dub(DubReview(languages: reviews, target: .beforeRender, profileGeneration: generation))
        }
    }

    /// Open in Editor: the batch's shared preparation, then each reel's take
    /// becomes the document Generate would render (`WizardEngine.editorDocument`)
    /// saved as its own Builder timeline, named after its selection. A
    /// background job with a status-bar row; the first timeline opens in the
    /// Builder when every one is saved.
    private func openWizardBatchInEditor(database: Database, projectID: Int64, options: WizardOptions,
                                         oneReel: Bool, cameraFocus: Bool,
                                         gatherTakes: @escaping @Sendable (Database) async throws -> [WizardSelectionTake],
                                         combine: @escaping @Sendable (Database, [WizardSelectionTake]) async throws -> WizardSelectionTake) {
        guard !isWizardBatchJobRunning(projectID: projectID) else { return }
        let profile = activeProfile
        let generation = profileGeneration
        let wizard = wizard
        let project = projects.first { $0.id == projectID } ?? activeProject
        jobs.start(.openInEditor, title: "Open in Editor — \(project?.name ?? "Project")", project: project,
                   profileGeneration: generation, subjectID: "wizard-editor-\(projectID)") { [weak self] log in
            guard let self else { return nil }
            try await self.wizardSelectionSaveTask?.value
            try await self.sceneEditSaveTask?.value
            let prepared = try await self.prepareWizardBatchTakes(database: database, profile: profile,
                options: options, oneReel: oneReel, cameraFocus: cameraFocus,
                gatherTakes: gatherTakes, combine: combine,
                stage: { log($0) }, preparationSink: { _ in log })
            let count = prepared.takes.count
            // Every save goes through the database captured at the start; the
            // context is rechecked after every suspension so Stop or a profile
            // switch never saves a later reel into the wrong profile.
            func checkContext() throws {
                try Task.checkCancellation()
                guard self.profileGeneration == generation, self.database === database else { throw CancellationError() }
            }
            var created: [(id: Int64, name: String)] = []
            var failures: [String] = []
            try await WizardStrikeHighlightSnapshot.$current.withValue(WizardStrikeHighlightSnapshot()) {
            for (index, take) in prepared.takes.enumerated() {
                try checkContext()
                log("PROGRESS:\(Double(index) / Double(max(1, count)))")
                log(count == 1 ? "Building the timeline…" : "Building timeline \(index + 1) of \(count)…")
                let selectionName = try? await database.wizardSelection(id: take.selectionID)?.name
                try checkContext()
                let base = selectionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let name = base.isEmpty ? (count == 1 ? "Wizard reel" : "Wizard reel \(index + 1)") : base
                do {
                    let document = try await wizard.editorDocument(take: take, options: prepared.options,
                        profile: profile, database: database, tagTextPrepared: true,
                        preparedTagFields: prepared.tagFields, emit: log)
                    try checkContext()
                    let json = try await AppJobWork.run { String(data: try JSONEncoder().encode(document), encoding: .utf8) }
                    guard let json else {
                        throw AppJobEmptyResult(message: "Could not encode the timeline.")
                    }
                    let id = try await database.createTimeline(projectID: projectID, name: name, documentJSON: json)
                    try checkContext()
                    created.append((id, name))
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    try checkContext()
                    failures.append(name)
                    let reason = (error as? AppJobEmptyResult)?.message ?? error.userMessage
                    self.logEvent("job", "Open in Editor: \"\(name)\" failed: \(reason)")
                    self.logEvent("error", "Open in Editor: \"\(name)\" failed: \(reason)")
                    log("Could not build \"\(name)\": \(reason)")
                }
            }
            }
            try checkContext()
            let failureNote = failures.isEmpty ? ""
                : " Failed: \(failures.map { "\"\($0)\"" }.joined(separator: ", "))."
            guard let first = created.first else {
                throw AppJobEmptyResult(message: count == 1 ? "Could not build the timeline.\(failureNote)"
                                        : "Could not build any of the \(count) timelines.\(failureNote)")
            }
            // Open the first saved timeline only after every save finished and
            // the job still belongs to the active profile.
            let updatedProjects = try await database.fetchProjects()
            try checkContext()
            self.projects = updatedProjects
            if self.activeProjectID == projectID {
                let updatedTimelines = try await database.fetchTimelines(projectID: projectID)
                try checkContext()
                if self.activeProjectID == projectID {
                    self.timelines = updatedTimelines
                    if let timeline = updatedTimelines.first(where: { $0.id == first.id }) {
                        self.openTimelineRecord(timeline)
                        self.builderPlanResult = BuilderPlanResult(store: self, openRequested: false)
                    }
                }
            }
            log((created.count == 1 ? "Saved \"\(first.name)\" and opened it in the Builder."
                : "Saved \(created.count) timelines; opened \"\(first.name)\" in the Builder.") + failureNote)
            return nil
        }
    }
}

extension AppStore {
    /// Where a generated reel's filler cuts land, read from its recorded timeline.
    func fillerCutMarkers(for video: GeneratedVideoRecord) async -> [FillerCutRules.Marker] {
        // Most reels have none: skip the decode and the scene fetch for them.
        guard video.timelineJSON.contains("applied_filler_spans"), let database else { return [] }
        let json = video.timelineJSON, xfade = editingDefaults.transitions.xfadeDuration
        return await Self.fillerCutMarkers(json: json, database: database, xfadeDuration: xfade)
    }

    @concurrent private nonisolated static func fillerCutMarkers(json: String, database: Database,
                                                     xfadeDuration: Double) async -> [FillerCutRules.Marker] {
        guard let document = try? JSONDecoder().decode(TimelineDocument.self, from: Data(json.utf8)),
              let spans = document.appliedFillerSpans, !spans.isEmpty,
              var scenes = try? await database.fetchScenes(ids: Set(document.videoTrack.compactMap(\.sceneID))) else { return [] }
        // Trimmed clips carry a file and a range, no scene: any scene of the cut recordings names their file.
        for videoID in spans.keys where !scenes.contains(where: { $0.videoID == videoID }) {
            scenes += (try? await database.fetchScenes(videoID: videoID)) ?? []
        }
        var markers = WizardPreviewClips.fillerMarkers(of: document, scenes: scenes, xfadeDuration: xfadeDuration)
        if let pieces = document.reelSpeed?.pieces {
            for index in markers.indices { markers[index].time = ReelSpeed.map(markers[index].time, pieces) }
        }
        return markers
    }
}

/// The results sheet a wizard batch opened before its finishing work ended.
final class WizardBatchResultsShown {
    var id: UUID?
}
