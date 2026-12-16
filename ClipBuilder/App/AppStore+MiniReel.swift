import Foundation

/// The project and source video a reel belongs to.
nonisolated struct MiniReelKey: Hashable, Sendable {
    var projectID: Int64
    var videoID: Int64
}

/// The Express reel (docs/Express-Reel-List-Plan.md): one ordered list of
/// everything selected across the Footage sections. Membership is owned by
/// each section (qa_picks, transcript_picks.kept, fight_picks, the Highlights
/// kept memory); the reel mirrors it whenever `miniRuns` changes and keeps
/// the order and a snapshot per item in `express_reel_items`.
extension AppStore {
    /// Reads the reel for this source when it changes; nothing is written
    /// until the read has landed.
    func loadMiniReel(projectID: Int64, videoID: Int64) {
        let key = MiniReelKey(projectID: projectID, videoID: videoID)
        guard miniReelKey != key else { return }
        miniReelKey = key
        miniReelLoaded = false
        miniReelItems = []
        miniReelSectionOrder = [:]
        miniReelCachedUnits = nil
        miniReelHighlightBatch = nil
        guard let database else { return }
        let generation = profileGeneration
        let previous = miniReelSaveTask
        let drops = miniReelHighlightDrops[videoID]
        Task {
            _ = try? await previous?.value
            var items: [MiniReelItem]
            do {
                items = try await database.fetchExpressReelItems(projectID: projectID, videoID: videoID)
            } catch {
                if generation == profileGeneration { presentError("Could not load the reel", error) }
                return
            }
            guard generation == profileGeneration, miniReelKey == key else { return }
            // The video moved to another transcript set while this was read:
            // the rows may still hold the old set's Highlights.
            if drops != miniReelHighlightDrops[videoID] { items.removeAll { $0.kind == .highlights } }
            miniReelItems = items
            miniReelLoaded = true
            reconcileMiniReel()
            loadMiniReelSectionOrder(key: key)
        }
    }

    /// Reads, for every section the reel names, the order its list shows
    /// its items in, without loading the section onto the page: Q&A
    /// exchanges, transcript and fight picks by position, and each
    /// remembered Highlights batch's candidates in their kept order.
    private func loadMiniReelSectionOrder(key: MiniReelKey) {
        guard let database else { return }
        let kinds = Set(miniReelItems.map(\.kind))
        let generation = profileGeneration
        let batches = rememberedHighlightBatches(key: key)
        // Before the library's transcript facts are read the active set is
        // unknown, and so is which batch is the remembered one.
        let factsRead = transcriptFactsScope == "\(profileGeneration).\(key.projectID)"
        miniReelSectionRead &+= 1
        let read = miniReelSectionRead
        Task {
            var order: [MiniReelRules.Key: Int] = [:]
            // Sections whose whole list was read: an item of theirs that is
            // not in it names something the source no longer has.
            var whole: Set<MiniWizardFlow.FootageKind> = []
            var transcriptUnits: [[Int64]]?
            // Every candidate of the remembered Highlights batches, or nil
            // when one could not be read (then nothing is known to be gone).
            var highlightIDs: Set<Int64>? = kinds.contains(.highlights) && factsRead ? [] : nil
            func record(_ kind: MiniWizardFlow.FootageKind, _ ids: [Int64]) {
                for (index, id) in ids.enumerated() { order[.init(kind: kind, itemID: id)] = index }
            }
            if kinds.contains(.qa),
               let rows = try? await miniTranscriptRows(videoID: key.videoID),
               let scenes = try? await database.fetchScenes(projectID: key.projectID, scope: .active, includeExcluded: true) {
                let videoScenes = scenes.filter { $0.videoID == key.videoID }
                let ids = await Task.detached(priority: .utility) {
                    TranscriptQASections.sections(scenes: videoScenes, rows: rows, labels: [:]).map(\.id)
                }.value
                record(.qa, ids)
                whole.insert(.qa)
            }
            if kinds.contains(.transcript),
               let picks = try? await database.fetchTranscriptPicks(projectID: key.projectID, videoID: key.videoID) {
                // The list's rows are units: a unit's picks share its place.
                let units = TranscriptPickUnits.units(picks)
                for (index, unit) in units.enumerated() {
                    for pick in unit { order[.init(kind: .transcript, itemID: pick.id)] = index }
                }
                transcriptUnits = units.map { $0.map(\.id) }
                whole.insert(.transcript)
            }
            if kinds.contains(.fightMetrics),
               let picks = try? await database.fetchFightPicks(projectID: key.projectID, videoID: key.videoID) {
                record(.fightMetrics, picks.map(\.id))
            }
            if kinds.contains(.highlights) {
                for batch in batches.sorted() {
                    // The same candidates the section restores (a selection needs a take).
                    guard let ids = try? await database.miniSavedCandidates(projectID: key.projectID, miniBatch: batch)
                        .map(\.id) else { highlightIDs = nil; continue }
                    highlightIDs?.formUnion(ids)
                    let saved = UserDefaults.standard.stringArray(forKey: MiniWizardMemory.highlightOrderKey(batch))?
                        .compactMap(Int64.init) ?? []
                    record(.highlights, WizardPreviewRows.merging(saved, into: ids))
                }
            }
            // A newer read was started since (the transcript set changed
            // again): these lists may be of a set that is no longer in use.
            guard generation == profileGeneration, miniReelKey == key, read == miniReelSectionRead else { return }
            miniReelSectionOrder = order
            miniReelCachedUnits = transcriptUnits
            // Exchanges and transcript picks belong to a transcript set.
            // After a change of set (now, or while this project was closed)
            // the reel may still list the old set's: removing one there
            // would uncheck a pick of a set that is not on screen. A loaded
            // section reconciles its own items.
            let stale = whole.filter { kind in
                !(miniRuns[kind].map { $0.projectID == key.projectID && $0.video.id == key.videoID && $0.hasFootage } ?? false)
            }
            var items = miniReelItems.filter {
                !stale.contains($0.kind) || order[.init(kind: $0.kind, itemID: $0.itemID)] != nil
            }
            // Generating again replaces a Length's batch. The run on screen
            // speaks only for its own batch (see `reconcileMiniReel`), so the
            // replaced batch's items would stay listed beside the new ones.
            // The batches are looked up again: one remembered while this
            // read was under way is not in its lists.
            if let highlightIDs, rememberedHighlightBatches(key: key) == batches {
                let loaded = miniRuns[.highlights].flatMap {
                    $0.projectID == key.projectID && $0.video.id == key.videoID ? $0.candidates.map(\.id) : nil
                } ?? []
                items = MiniReelRules.droppingHighlights(items, notIn: highlightIDs.union(loaded))
            }
            guard miniReelLoaded, items != miniReelItems else { return }
            miniReelItems = items
            saveMiniReel()
        }
    }

    /// The source's transcript set changed: read its sections' lists again
    /// and drop the reel items that are no longer in them.
    func refreshMiniReelSections(videoID: Int64) {
        guard let key = miniReelKey, key.videoID == videoID, miniReelLoaded else { return }
        loadMiniReelSectionOrder(key: key)
    }

    func clearMiniReel() {
        miniReelGenerateTask?.cancel()
        miniReelGenerateTask = nil
        miniReelReveal = nil
        miniReelKey = nil
        miniReelLoaded = false
        miniReelItems = []
    }

    /// Brings the reel in line with every loaded section of its source:
    /// unkept items leave, newly kept ones join at the end, snapshots refresh.
    func reconcileMiniReel() {
        guard miniReelLoaded, let key = miniReelKey else { return }
        var items = miniReelItems
        for (kind, run) in miniRuns where run.projectID == key.projectID && run.video.id == key.videoID && run.hasFootage {
            // A Highlights run speaks only for its own batch (one per Length):
            // items from another length's batch stay in the reel.
            let known: Set<Int64>? = kind == .highlights ? Set(run.candidates.map(\.id)) : nil
            items = MiniReelRules.reconcile(items, kind: kind, kept: MiniReelRules.kept(run: run), known: known)
        }
        // A pick made of several passages plays back to back, in its own order.
        if let units = miniReelTranscriptUnits(key: key) { items = MiniReelRules.groupingUnits(items, units: units) }
        // Another Highlights batch came on screen (generated again, opened
        // from the history): the reel may hold the batch it replaced.
        let batch = miniRuns[.highlights].flatMap {
            $0.projectID == key.projectID && $0.video.id == key.videoID && $0.hasFootage ? $0.batchID : nil
        }
        let replaced = batch != nil && batch != miniReelHighlightBatch
            && items.contains { $0.kind == .highlights }
        if let batch { miniReelHighlightBatch = batch }
        defer { if replaced { loadMiniReelSectionOrder(key: key) } }
        guard items != miniReelItems else { return }
        miniReelItems = items
        saveMiniReel()
    }

    /// Writes after a short pause: a trim drag refreshes snapshots on every
    /// tick, and only the last state needs to reach the table.
    private func saveMiniReel(debounce: Bool = true) {
        guard let database, let key = miniReelKey else { return }
        let items = miniReelItems
        let previous = miniReelSaveTask
        previous?.cancel()
        let generation = profileGeneration
        miniReelSaveTask = Task {
            _ = try? await previous?.value
            if debounce { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            do {
                try await database.replaceExpressReelItems(projectID: key.projectID, videoID: key.videoID, items: items)
            } catch {
                if generation == profileGeneration { presentError("Could not save the reel", error) }
                throw error
            }
        }
    }

    /// Pick completions can reconcile the reel and enqueue another save.
    func flushMiniReel() async {
        await miniUndoStepTask?.value
        var flushed = false
        while true {
            // A trim saves through the scene and plan queues, and its
            // completion can change the reel: they drain before the reel does.
            let transcript = transcriptPickSaveTask
            let fight = fightPickSaveTask
            let qa = qaPickSaveTask
            let trim = sceneEditSaveTask
            let plan = wizardSelectionSaveTask
            let unkeep = miniHighlightUnkeepTask
            _ = try? await transcript?.value
            _ = try? await fight?.value
            _ = try? await qa?.value
            _ = try? await trim?.value
            _ = try? await plan?.value
            await unkeep?.value
            if miniReelLoaded, !flushed {
                saveMiniReel(debounce: false)
                flushed = true
            }
            let reel = miniReelSaveTask
            _ = try? await reel?.value
            if transcript == transcriptPickSaveTask, fight == fightPickSaveTask, qa == qaPickSaveTask,
               trim == sceneEditSaveTask, plan == wizardSelectionSaveTask, unkeep == miniHighlightUnkeepTask,
               reel == miniReelSaveTask { return }
        }
    }

    /// Undo or Redo brought `restored` back into the reel: they return to
    /// where the step had them. Everything else keeps the order it has
    /// now, and a pick's passages stay together as they are linked now.
    func restoreMiniReelOrder(_ order: [MiniReelRules.Key], restored: Set<MiniReelRules.Key>) {
        guard miniReelLoaded, !restored.isEmpty else { return }
        var items = MiniReelRules.restoringPlacement(miniReelItems, saved: order, restored: restored)
        if let key = miniReelKey, let units = miniReelTranscriptUnits(key: key) {
            items = MiniReelRules.groupingUnits(items, units: units)
        }
        guard items != miniReelItems else { return }
        miniReelItems = items
        saveMiniReel()
    }

    /// A List drop: `clipIDs` is the whole list in its new order.
    func reorderMiniReel(_ clipIDs: [String]) {
        guard miniReelLoaded, !isWizardRunning, !isLoadingMiniFootage, !miniEditsBlocked else { return }
        var items = MiniReelRules.reordered(miniReelItems, clipIDs: clipIDs)
        // A passage dragged among its pick's passages changes their order
        // in the pick itself (the list, the numbers in the transcript); the
        // pick's passages stay together wherever it was dropped.
        var pickOrder: [Int64]?
        if let key = miniReelKey, let units = miniReelTranscriptUnits(key: key) {
            let dragged = MiniReelRules.movedItem(from: miniReelItems, to: items, units: units)
            let moved = MiniReelRules.unitOrders(items, units: units)
            items = MiniReelRules.groupingUnits(items, units: moved, moved: dragged)
            if moved != units { pickOrder = moved.flatMap { $0 } }
        }
        guard items != miniReelItems || pickOrder != nil else { return }
        if items != miniReelItems {
            miniReelItems = items
            saveMiniReel()
        }
        guard let pickOrder, let key = miniReelKey else { return }
        if miniReelLoadedTranscript(key: key) != nil {
            reorderMiniTranscriptPicks(pickOrder)
        } else if let database {
            // The Transcript section is not on the page: its picks take the
            // order in the table, or loading it later would put the reel back.
            miniReelCachedUnits = MiniReelRules.unitOrders(items, units: miniReelCachedUnits ?? [])
            let previous = transcriptPickSaveTask
            let generation = profileGeneration
            transcriptPickSaveTask = Task {
                _ = try? await previous?.value
                do {
                    try await database.reorderTranscriptPicks(projectID: key.projectID, videoID: key.videoID, ids: pickOrder)
                } catch {
                    if generation == profileGeneration { presentError("Could not reorder the picks", error) }
                    throw error
                }
            }
        }
    }

    private func miniReelLoadedTranscript(key: MiniReelKey) -> [TranscriptPick]? {
        guard let run = miniRuns[.transcript], run.projectID == key.projectID, run.video.id == key.videoID else { return nil }
        return run.transcript?.picks
    }

    /// The Transcript section's units as pick ids: from the loaded section,
    /// else as last read for the reel; nil when neither is known.
    private func miniReelTranscriptUnits(key: MiniReelKey) -> [[Int64]]? {
        if let picks = miniReelLoadedTranscript(key: key) { return TranscriptPickUnits.units(picks).map { $0.map(\.id) } }
        return miniReelCachedUnits
    }

    /// The reel's clips that are passages of one transcript pick, each
    /// with a key naming the pick: what the List tab draws and drags as one
    /// item. From the same units a drop is regrouped by.
    var miniReelGroupKeys: [String: String] {
        guard let key = miniReelKey, let units = miniReelTranscriptUnits(key: key) else { return [:] }
        var result: [String: String] = [:]
        for unit in units where unit.count > 1 {
            guard let first = unit.first else { continue }
            for id in unit { result[MiniReelRules.clipID(kind: .transcript, itemID: id)] = "unit-\(first)" }
        }
        return result
    }

    /// Delete on a List row: the item leaves the reel and is unselected in
    /// its section (a fight pick, which has no Keep box, is deleted).
    func removeMiniReelItem(clipID: String) {
        // Not while a section loads: a load that already read its picks
        // would publish the item again and the reconcile would restore it.
        guard miniReelLoaded, !isWizardRunning, !isLoadingMiniFootage, !miniEditsBlocked, let key = miniReelKey,
              let item = MiniReelRules.item(miniReelItems, clipID: clipID), let database else { return }
        let run = miniRuns[item.kind].flatMap { $0.projectID == key.projectID && $0.video.id == key.videoID ? $0 : nil }
        let generation = profileGeneration
        switch item.kind {
        case .qa:
            if let run, let qa = run.qa {
                setMiniQAKept(qa.kept.subtracting([item.itemID]), batchID: run.batchID)
            } else {
                let previous = qaPickSaveTask
                qaPickSaveTask = Task {
                    _ = try? await previous?.value
                    do {
                        try await database.applyQAPickDelta(projectID: key.projectID, videoID: key.videoID,
                                                            inserted: [], deleted: [item.itemID])
                    } catch {
                        if generation == profileGeneration { presentError("Could not save the kept exchanges", error) }
                        throw error
                    }
                }
            }
        case .transcript:
            if let picks = run?.transcript?.picks {
                setMiniTranscriptPicksKept(Set(picks.filter(\.kept).map(\.id)).subtracting([item.itemID]))
            } else {
                let previous = transcriptPickSaveTask
                transcriptPickSaveTask = Task {
                    _ = try? await previous?.value
                    do {
                        try await database.setTranscriptPickKept(projectID: key.projectID, id: item.itemID, kept: false)
                    } catch {
                        if generation == profileGeneration { presentError("Could not save the pick", error) }
                        throw error
                    }
                }
            }
        case .fightMetrics:
            if run?.fight != nil {
                deleteMiniFightPick(item.itemID)
            } else {
                let previous = fightPickSaveTask
                fightPickSaveTask = Task {
                    _ = try? await previous?.value
                    do {
                        try await database.deleteFightPick(projectID: key.projectID, id: item.itemID)
                    } catch {
                        if generation == profileGeneration { presentError("Could not delete the pick", error) }
                        throw error
                    }
                }
            }
        case .highlights:
            // Only the batch holding the candidate owns it: an item kept at
            // another Length is unkept in that batch's memory.
            if let run, run.candidates.contains(where: { $0.id == item.itemID }) {
                setMiniHighlightsKept(MiniHighlightReview.keptIDs(run.candidates).subtracting([item.itemID]),
                                      batchID: run.batchID)
            } else {
                unkeepUnloadedHighlight(item.itemID, key: key)
            }
        }
        // A loaded section already dropped the row through the reconcile.
        let items = MiniReelRules.removing(miniReelItems, clipID: clipID)
        guard items != miniReelItems else { return }
        miniReelItems = items
        saveMiniReel()
    }

    /// Remove All on the List: every item leaves the reel and its section.
    /// A loaded section loses all its items in one change, so one Undo
    /// brings them back; items of sections not loaded go one by one.
    func removeAllMiniReelItems() {
        guard miniReelLoaded, !isWizardRunning, !isLoadingMiniFootage, !miniEditsBlocked,
              let key = miniReelKey else { return }
        let items = miniReelItems
        var handled = Set<String>()
        for kind in Set(items.map(\.kind)) {
            guard let run = miniRuns[kind], run.projectID == key.projectID, run.video.id == key.videoID else { continue }
            let ofKind = items.filter { $0.kind == kind }
            let ids = Set(ofKind.map(\.itemID))
            switch kind {
            case .qa:
                guard let qa = run.qa else { continue }
                setMiniQAKept(qa.kept.subtracting(ids), batchID: run.batchID)
                handled.formUnion(ofKind.map(\.clipID))
            case .transcript:
                guard let picks = run.transcript?.picks else { continue }
                setMiniTranscriptPicksKept(Set(picks.filter(\.kept).map(\.id)).subtracting(ids))
                handled.formUnion(ofKind.map(\.clipID))
            case .highlights:
                // Only the candidates this batch holds; others are unkept in
                // their own batch's memory below.
                let owned = ids.intersection(run.candidates.map(\.id))
                guard !owned.isEmpty else { continue }
                setMiniHighlightsKept(MiniHighlightReview.keptIDs(run.candidates).subtracting(owned), batchID: run.batchID)
                handled.formUnion(ofKind.filter { owned.contains($0.itemID) }.map(\.clipID))
            case .fightMetrics:
                // Fight picks have no Undo history.
                continue
            }
        }
        for item in items where !handled.contains(item.clipID) { removeMiniReelItem(clipID: item.clipID) }
        // A loaded section already dropped its rows through the reconcile.
        var remaining = miniReelItems
        for clipID in handled { remaining = MiniReelRules.removing(remaining, clipID: clipID) }
        guard remaining != miniReelItems else { return }
        miniReelItems = remaining
        saveMiniReel()
    }

    /// Select on a List row: asks the page to open the item's section and
    /// select it there.
    func revealMiniReelItem(clipID: String) {
        guard let item = MiniReelRules.item(miniReelItems, clipID: clipID) else { return }
        miniReelReveal = item.key
    }

    /// Delete on a Highlights item whose section is not loaded: the kept
    /// memory of the remembered batch holding that candidate loses it, so a
    /// later restore does not bring it back.
    private func unkeepUnloadedHighlight(_ selectionID: Int64, key: MiniReelKey) {
        guard let database else { return }
        let generation = profileGeneration
        let defaults = UserDefaults.standard
        let batches = rememberedHighlightBatches(key: key)
        let previous = miniHighlightUnkeepTask
        miniHighlightUnkeepTask = Task {
            await previous?.value
            for batch in batches {
                guard let ids = try? await database.fetchWizardSelections(projectID: key.projectID, miniBatch: batch).map(\.id),
                      ids.contains(selectionID), generation == profileGeneration else { continue }
                let kept = Set(defaults.stringArray(forKey: "mini.kept.\(batch)")?.compactMap(Int64.init) ?? ids)
                defaults.set(kept.subtracting([selectionID]).sorted().map(String.init), forKey: "mini.kept.\(batch)")
                // The batch came on screen while this looked for it: the
                // run was built from the list as it was, and would put the
                // item back in the reel.
                if let run = miniRuns[.highlights], run.batchID == batch,
                   MiniHighlightReview.keptIDs(run.candidates).contains(selectionID) {
                    miniRuns[.highlights]?.candidates = MiniHighlightReview.settingKept(
                        MiniHighlightReview.keptIDs(run.candidates).subtracting([selectionID]), in: run.candidates)
                }
            }
        }
    }

    /// Every queued removal has reached its batch's kept list: a reader of
    /// that list waits here, so it cannot bring a removed item back.
    func settleMiniHighlightUnkeeps() async {
        while let pending = miniHighlightUnkeepTask {
            await pending.value
            if pending == miniHighlightUnkeepTask { return }
        }
    }

    /// The Highlights batches remembered for this source, one per Length.
    private func rememberedHighlightBatches(key: MiniReelKey) -> Set<String> {
        let profileName = activeProfile.profileName
        let setKey = transcriptFacts[key.videoID]?.transcriptionKey ?? ""
        return Set(MiniWizardFlow.Length.allCases.compactMap {
            MiniWizardMemory.highlightBatch(profileName: profileName, projectID: key.projectID,
                                            videoID: key.videoID, length: $0, setKey: setKey)
        })
    }

    /// The video moved to another transcript set: its Highlights reel items
    /// name candidates of the set that was left, which Generate could no
    /// longer resolve. They leave the reel (every project's); kept
    /// candidates rejoin when that set's Highlights are loaded again.
    /// The open reel is trimmed at once and saved as usual; only reels that
    /// are not open are trimmed in the table, so a Highlights run restored
    /// right after cannot lose the items it just added.
    func dropMiniReelHighlights(videoID: Int64) {
        miniReelHighlightDrops[videoID, default: 0] &+= 1
        var openProject: Int64?
        // Only a reel that has landed is saved by its owner; one still being
        // read is trimmed in the table like the others, and by its reader.
        if let key = miniReelKey, key.videoID == videoID, miniReelLoaded {
            openProject = key.projectID
            if miniReelItems.contains(where: { $0.kind == .highlights }) {
                miniReelItems.removeAll { $0.kind == .highlights }
                saveMiniReel()
            }
        }
        guard let database else { return }
        // Joins the save queue: a save still waiting for this video's reel
        // (it was open a moment ago) would otherwise write the old
        // Highlights back after the delete, and a reel loaded next waits for
        // it. Nothing in it checks for cancellation, so the next save's
        // cancel of its predecessor cannot skip it.
        let previous = miniReelSaveTask
        miniReelSaveTask = Task {
            _ = try? await previous?.value
            try? await database.deleteExpressReelItems(videoID: videoID, kind: .highlights, exceptProject: openProject)
        }
    }

    /// The saved candidates of the remembered Highlights batches other than
    /// the loaded one that hold reel items, with each batch's kept memory
    /// applied: Generate resolves another Length's reel items from them.
    private func otherHighlightCandidates(key: MiniReelKey) async -> [MiniWizardCandidate] {
        guard let database else { return [] }
        let wanted = Set(miniReelItems.filter { $0.kind == .highlights }.map(\.itemID))
        let loaded = miniRuns[.highlights].flatMap {
            $0.projectID == key.projectID && $0.video.id == key.videoID ? $0.batchID : nil
        }
        guard !wanted.isEmpty else { return [] }
        var result: [MiniWizardCandidate] = []
        for batch in rememberedHighlightBatches(key: key).sorted() where batch != loaded {
            guard var candidates = try? await database.miniSavedCandidates(projectID: key.projectID, miniBatch: batch),
                  candidates.contains(where: { wanted.contains($0.id) }) else { continue }
            await settleMiniHighlightUnkeeps()
            if let kept = UserDefaults.standard.stringArray(forKey: "mini.kept.\(batch)") {
                candidates = MiniHighlightReview.settingKept(Set(kept.compactMap(Int64.init)), in: candidates)
            }
            result += candidates.filter { wanted.contains($0.id) }
        }
        return result
    }

    /// The Highlights candidates' kept set; remembered per batch next to
    /// their order, as before the reel.
    func setMiniHighlightsKept(_ kept: Set<Int64>, batchID: String) {
        guard !miniEditsBlocked, let run = miniRuns[.highlights], run.batchID == batchID, !isWizardRunning else { return }
        if kept != MiniHighlightReview.keptIDs(run.candidates) { recordMiniUndo(.highlights) }
        miniRuns[.highlights]?.candidates = MiniHighlightReview.settingKept(kept, in: run.candidates)
        UserDefaults.standard.set(kept.sorted().map(String.init), forKey: "mini.kept.\(batchID)")
    }

    // MARK: - Generate

    /// Generate, Preview or Edit from the Generate panel: one reel from the
    /// whole list in list order. Every section the reel names is loaded
    /// first, then each records its selections in turn, then the render.
    /// `only` limits the render to those sections' items (History's
    /// Re-render makes the opened Highlights batch alone); nil renders the
    /// whole reel. `otherLengths` false leaves out Highlights kept from
    /// other Lengths' batches (Re-render makes the opened entry alone).
    /// A reel still being read is waited for.
    /// `languages` picks which language versions Generate makes (the split
    /// Generate button's menu); nil makes every language the settings ask for.
    func generateMiniReel(settings: MiniWizardSettings, flow: MiniWizardFlow, mode: WizardBatchMode = .render,
                          only: Set<MiniWizardFlow.FootageKind>? = nil, otherLengths: Bool = true,
                          languages: [LanguageTarget]? = nil) {
        guard !isWizardRunning, miniReelGenerateTask == nil, let key = miniReelKey,
              let video = flow.video, key.videoID == video.id, key.projectID == activeProjectID else { return }
        // A dub that follows the project takes its languages as Generate starts.
        let settings = resolvingProjectDubs(settings, flow: flow)
        let generation = profileGeneration
        miniReelGenerateTask = Task {
            defer { miniReelGenerateTask = nil }
            // Stops when the source, project or profile changes meanwhile.
            let stillWanted: () -> Bool = { [weak self] in
                guard let self, !Task.isCancelled, generation == self.profileGeneration,
                      self.miniReelKey == key, self.miniFootageVideoID == key.videoID else { return false }
                return true
            }
            while !miniReelLoaded, stillWanted() { try? await Task.sleep(for: .milliseconds(50)) }
            guard stillWanted(), miniReelLoaded else { return }
            let kinds = MiniReelRules.kinds(miniReelItems.filter { only?.contains($0.kind) ?? true })
            guard !kinds.isEmpty else { return }
            await ensureMiniRunsLoaded(kinds: kinds, flow: flow, stillWanted: stillWanted)
            guard stillWanted(), !isWizardRunning else { return }
            let missing = kinds.filter { miniRuns[$0] == nil }
            if !missing.isEmpty {
                appendLog(\.wizardLog, ["Express: \(missing.map(\.label).joined(separator: ", ")) footage is not available; its reel items are left out."])
            }
            let others = otherLengths && kinds.contains(.highlights) ? await otherHighlightCandidates(key: key) : []
            guard stillWanted(), !isWizardRunning else { return }
            recordMiniReelSelections(kinds: kinds.filter { miniRuns[$0] != nil }[...]) { [weak self] in
                guard let self, generation == self.profileGeneration, self.miniReelKey == key else { return }
                self.generateMiniVideos(settings: settings, flow: flow, mode: mode, only: only, otherHighlights: others,
                                        languages: languages)
            }
        }
    }

    /// Loads the sections the reel names that are not loaded yet, one at a
    /// time (the footage loader runs one load at a time), then returns the
    /// page to the section it was showing.
    private func ensureMiniRunsLoaded(kinds: [MiniWizardFlow.FootageKind], flow: MiniWizardFlow,
                                      stillWanted: () -> Bool) async {
        for kind in kinds where miniRuns[kind] == nil {
            if let task = miniFootageTask { await task.value }
            guard stillWanted(), miniRuns[kind] == nil, !isWizardRunning else { continue }
            var kindFlow = flow
            kindFlow.footageKind = kind
            guard kindFlow.effectiveFootageKind == kind else { continue }
            if kind == .highlights { restoreMiniHighlights(flow: kindFlow) } else { generateMiniFootage(flow: kindFlow) }
            if let task = miniFootageTask { await task.value }
        }
        if stillWanted() { selectMiniFootage(flow: flow) }
    }

    /// Q&A, Transcript and Fight picks become selections section by section;
    /// Highlights candidates already are.
    private func recordMiniReelSelections(kinds: ArraySlice<MiniWizardFlow.FootageKind>,
                                          then: @escaping @MainActor () -> Void) {
        guard let kind = kinds.first else { then(); return }
        let rest = kinds.dropFirst()
        let next: @MainActor () -> Void = { [weak self] in self?.recordMiniReelSelections(kinds: rest, then: then) }
        guard let run = miniRuns[kind], run.keptCount > 0 else { next(); return }
        switch kind {
        case .qa: recordMiniQASelections(then: next)
        case .transcript: recordMiniTranscriptSelections(then: next)
        case .fightMetrics: recordMiniFightSelections(then: next)
        case .highlights: next()
        }
    }
}
