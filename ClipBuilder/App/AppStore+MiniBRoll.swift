import Foundation

extension AppStore {
    func setMiniBRoll(_ cuts: [BRollCut], piece: MiniBRollRules.Piece, batchID: String) {
        guard let run = miniRun, run.batchID == batchID, !isWizardRunning,
              let candidate = run.candidates.first(where: { $0.id == piece.id.selectionID && $0.take.id == piece.takeID }),
              candidate.take.plan.clips.indices.contains(piece.id.clipIndex) else { return }
        var plan = candidate.take.plan
        plan.clips[piece.id.clipIndex].brollCuts = MiniBRollRules.retained(cuts, in: piece.range)
        saveMiniCandidatePlan(plan, selectionID: candidate.id, takeID: candidate.take.id)
    }

    func removeAllMiniBRoll(batchID: String) {
        guard let run = miniRun, run.batchID == batchID else { return }
        for candidate in run.candidates {
            var plan = candidate.take.plan
            for index in plan.clips.indices { plan.clips[index].brollCuts = [] }
            saveMiniCandidatePlan(plan, selectionID: candidate.id, takeID: candidate.take.id)
        }
    }
}

extension AppStore {
    func restoreMiniHighlights(flow: MiniWizardFlow) {
        guard let video = flow.video, let projectID = activeProjectID, let database, !isWizardRunning else { return }
        selectMiniFootage(flow: flow)
        guard miniRuns[.highlights] == nil, !isLoadingMiniFootage else { return }
        let profileName = activeProfile.profileName
        let setKey = transcriptFacts[video.id]?.transcriptionKey ?? ""
        let length = flow.length
        guard let batch = MiniWizardMemory.highlightBatch(profileName: profileName, projectID: projectID,
            videoID: video.id, length: length, setKey: setKey) else { return }
        let forget = {
            MiniWizardMemory.forgetHighlightBatch(batch, profileName: profileName, projectID: projectID,
                                                  videoID: video.id, length: length, setKey: setKey)
        }
        let generation = profileGeneration
        let options = miniHighlightsOptions(flow: flow, projectID: projectID, video: video)
        let loadID = beginMiniFootageLoad(stage: "Restoring Express footage")
        miniFootageTask = Task {
            defer { finishMiniFootageLoad(loadID) }
            do {
                var candidates = try await database.miniSavedCandidates(projectID: projectID, miniBatch: batch)
                guard !Task.isCancelled, generation == profileGeneration, activeProjectID == projectID else { return }
                guard !candidates.isEmpty else { forget(); return }
                // Items removed from the reel a moment ago leave the kept list first.
                await settleMiniHighlightUnkeeps()
                guard !Task.isCancelled, generation == profileGeneration, activeProjectID == projectID else { return }
                if let kept = UserDefaults.standard.stringArray(forKey: "mini.kept.\(batch)") {
                    candidates = MiniHighlightReview.settingKept(Set(kept.compactMap(Int64.init)), in: candidates)
                }
                if let order = UserDefaults.standard.stringArray(forKey: MiniWizardMemory.highlightOrderKey(batch)) {
                    let ids = WizardPreviewRows.merging(order.compactMap(Int64.init), into: candidates.map(\.id))
                    let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    candidates = ids.compactMap { byID[$0] }
                }
                guard miniFootageLoadID == loadID else { return }
                miniRuns[.highlights] = MiniWizardRun(projectID: projectID, video: video, footageKind: .highlights,
                    length: flow.length, batchID: batch, candidates: candidates, options: options,
                    selectedSelectionID: candidates.first?.id)
            } catch is CancellationError {
                // Switching source or tab must not remove the remembered batch.
            } catch {
                guard !Task.isCancelled, miniFootageLoadID == loadID, generation == profileGeneration else { return }
                presentError("Could not restore Express footage", error)
            }
        }
    }
}

extension AppStore {
    /// The options a restored Highlights section starts from.
    func miniHighlightsOptions(flow: MiniWizardFlow, projectID: Int64, video: VideoRecord) -> WizardOptions {
        var options = WizardOptions()
        options.projectID = projectID
        options.formatPreset = flow.isPodcastOrInterview ? ReelRecipe.podcastHighlights.id : "custom"
        options.sourceVideoPaths = [video.path ?? ""]
        options.sourcesRestricted = true
        options.manualBRoll = true
        options.targetDurationSeconds = flow.length.seconds
        options.critiqueLoop = false
        return options
    }

    /// A stand-in for the section on screen when it has nothing loaded but
    /// the reel holds items (Highlights kept at another Length, say): the
    /// Settings card and Generate read the source, project and base options
    /// from it. It names no candidates.
    func miniStandInRun(flow: MiniWizardFlow, kind: MiniWizardFlow.FootageKind? = nil,
                        batchID: String = "") -> MiniWizardRun? {
        guard !miniReelItems.isEmpty, let projectID = activeProjectID, let video = flow.video else { return nil }
        return MiniWizardRun(projectID: projectID, video: video, footageKind: kind ?? flow.effectiveFootageKind,
                             length: flow.length, batchID: batchID, candidates: [],
                             options: miniHighlightsOptions(flow: flow, projectID: projectID, video: video))
    }
}
