import Foundation

/// One line a wizard tab shows after loading Nano's reel, about what it
/// could not take.
nonisolated struct NanoOpenNotice: Equatable, Sendable {
    var target: NanoOpenIn.Target
    var text: String
}

/// Express's footage for a video, as Nano's Open In checks it.
nonisolated struct NanoExpressFootage: Sendable {
    var setKey: String?
    var picks: [TranscriptPick]
    var otherReelItems: Int
}

/// Nano step 4's Open In (docs/Nano-Open-In-Plan.md). Nano hands the reel
/// over as `pendingNanoOpen`; the Express or Full tab, which owns its
/// settings, asks before replacing work of its own and then loads it with
/// the writes below.
extension AppStore {
    /// The split button: the main part and Builder open the Builder as
    /// before; Express and Full switch tabs and hand the reel over.
    func nanoOpenIn(_ target: NanoOpenIn.Target) {
        guard target != .builder else { nanoMake(.openInEditor); return }
        // Nano's draft must be this project's: after a project switch it
        // holds the old one's until its sources load.
        guard let projectID = activeProjectID, nano.sourcesProjectID == projectID, let video = nano.video,
              nano.draftKey == .init(generation: profileGeneration, projectID: projectID, videoID: video.id),
              !nano.draft.clips.isEmpty else { return }
        guard !isWizardRunning else {
            presentNotice("Open In", "Wait for the reel being made to finish, then open it in the AI Wizard.")
            return
        }
        nano.playback.pause()
        cancelGenerateCheck(panels: [.nano])
        let headline = nanoHeadline
        let clips = nano.draft.clips
        nanoOpenNotice = nil
        // The AI Wizard has one lip sync switch for all dubs: never on when
        // every dub here has it off.
        var look = nano.settings
        if nano.lipSyncChoices[video.id]?.isEmpty == false {
            let options = nanoOptions(nano.settings, video: video)
            look.set("lipSync", .bool(nanoSelectedLanguages(options, video: video).contains { options.lipSyncs($0.dubLanguage) }))
        }
        if nano.roomSoundChoices[video.id] != nil { look.set("dubRoomSound", .bool(nanoKeepsRoom(video))) }
        if nano.deliveryChoices[video.id] != nil {
            let said = nanoDelivery(video)
            look.set("dubContext", .bool(said.context))
            look.set("dubExpressive", .bool(said.expressive))
        }
        if nano.speedChoices[video.id] != nil { look.set("reelSpeed", nanoSpeed(video).map(JSONSetting.number) ?? .null) }
        pendingNanoOpen = NanoOpenIn.Request(target: target, profileName: activeProfile.profileName, projectID: projectID,
            videoID: video.id, videoPath: video.path ?? "", videoName: video.filename,
            recipeID: nano.settings.recipeID, settings: look, passages: NanoOpenIn.passages(clips),
            title: NanoPlan.title(clips: clips, words: nano.words, headline: headline), headline: headline,
            overlayDesign: nanoOverlayKey(videoID: video.id)?.design ?? [])
        wizardMode = target == .express ? .express : .full
    }

    /// Cancel in the target tab's question: back to Nano, nothing loaded.
    func nanoOpenCancelled() {
        pendingNanoOpen = nil
        wizardMode = .nano
    }

    /// The request is still for the profile and project on screen.
    func nanoOpenIsCurrent(_ request: NanoOpenIn.Request) -> Bool {
        request.profileName == activeProfile.profileName && request.projectID == activeProjectID
    }

    // MARK: Express

    /// What Express already holds for the video: the transcript set its
    /// picks are read through, the picks, and how many other items its reel
    /// has. Nil when it could not be read or the request is no longer current.
    func nanoExpressFootage(_ request: NanoOpenIn.Request) async -> NanoExpressFootage? {
        guard let database, nanoOpenIsCurrent(request) else { return nil }
        let generation = profileGeneration
        await flushMiniReel()
        guard generation == profileGeneration, nanoOpenIsCurrent(request) else { return nil }
        do {
            // Pick writes already queued land first, so the check sees them.
            _ = try? await transcriptPickSaveTask?.value
            let (setKey, picks) = try await database.transcriptPicksWithSet(projectID: request.projectID, videoID: request.videoID)
            let reel = try await database.fetchExpressReelItems(projectID: request.projectID, videoID: request.videoID)
            guard generation == profileGeneration, nanoOpenIsCurrent(request) else { return nil }
            return NanoExpressFootage(setKey: setKey, picks: picks, otherReelItems: reel.count { $0.kind != .transcript })
        } catch {
            if generation == profileGeneration { presentError("Could not read Express's selections", error) }
            return nil
        }
    }

    enum NanoPicksWrite { case loaded, changed, failed }

    /// Nano's passages become the video's Express transcript picks, in
    /// order, if the picks are still the ones `footage` read (on its set);
    /// `.changed` when they moved on, so Express asks again. Picks that
    /// already match are left alone, so their ids, units, B-roll cuts and
    /// Undo stay. Otherwise what Express held of the old picks (the loaded
    /// run, its Undo steps) goes. Queued behind other pick writes.
    func nanoWriteExpressPicks(_ request: NanoOpenIn.Request, footage: NanoExpressFootage) async -> NanoPicksWrite {
        guard let database, nanoOpenIsCurrent(request), !isWizardRunning, !miniEditsBlocked else { return .failed }
        let generation = profileGeneration
        await flushMiniReel()
        guard generation == profileGeneration, nanoOpenIsCurrent(request), !isWizardRunning, !miniEditsBlocked else { return .failed }
        let previous = transcriptPickSaveTask
        let write = Task { () throws -> Bool in
            _ = try? await previous?.value
            // Superseded, cancelled or switched away while queued (review17 #3).
            guard generation == self.profileGeneration, self.pendingNanoOpen == request,
                  self.nanoOpenIsCurrent(request) else { return false }
            return try await database.replaceTranscriptPicksForNano(projectID: request.projectID, videoID: request.videoID,
                ranges: request.passages, setKey: footage.setKey, expected: footage.picks)
        }
        transcriptPickSaveTask = Task { _ = try await write.value }
        let wrote: Bool
        do {
            wrote = try await write.value
        } catch is NanoOpenPicksChanged {
            return .changed
        } catch TranscriptPickSetError.changed {
            return .changed
        } catch {
            if generation == profileGeneration { presentError("Could not load Nano's passages into Express", error) }
            return .failed
        }
        guard generation == profileGeneration, nanoOpenIsCurrent(request) else { return .failed }
        guard wrote else { return .loaded }
        // Undo steps name the picks that were replaced; a transcript load
        // under way read the old ones.
        forgetAllMiniUndo()
        cancelMiniFootageLoad()
        MiniWizardRunCache.invalidateTranscripts(&miniRuns, videoIDs: [request.videoID])
        miniFootageRevision &+= 1
        refreshMiniReelSections(videoID: request.videoID)
        appendLog(\.wizardLog, ["Express: loaded \(request.passages.count) passages from Nano."])
        return .loaded
    }

    // MARK: Full

    /// Nano's reel as a kept selection of the Full wizard (Take 1 is the
    /// reel's plan), made the active one. Returns its id.
    func nanoSaveFullSelection(_ request: NanoOpenIn.Request) async -> Int64? {
        // Saved already for this request (the tab was left before it applied).
        if let saved = nanoOpenSavedSelections[request.id] { return saved }
        guard let database, nanoOpenIsCurrent(request), !isWizardRunning,
              let video = videos.first(where: { $0.id == request.videoID }) else { return nil }
        let generation = profileGeneration
        let headline = NanoOpenIn.fullPlanHeadline(request)
        // No headline means none: the plan must not fall back to the settings' title.
        var settings = request.settings
        if headline == nil { settings.headline = nil }
        let reel = NanoReelRequest(projectID: request.projectID, video: video,
                                   clips: request.passages.map { NanoClip(start: $0.lowerBound, end: $0.upperBound) },
                                   settings: settings, title: request.title, headline: headline)
        var options = nanoOptions(request.settings, video: video)
        options.projectID = request.projectID
        do {
            _ = try? await wizardSelectionSaveTask?.value
            guard generation == profileGeneration, nanoOpenIsCurrent(request), !isWizardRunning else { return nil }
            let id = try await database.nanoFullSelection(reel, name: NanoOpenIn.fullSelectionName(request),
                                                          options: options.step1)
            guard generation == profileGeneration, nanoOpenIsCurrent(request) else { return nil }
            // The passages' scenes may be new library rows.
            await refreshAllNow()
            await refreshWizardSelections()
            guard generation == profileGeneration, nanoOpenIsCurrent(request) else { return nil }
            activeWizardSelectionID = id
            nanoOpenSavedSelections[request.id] = id
            appendLog(\.wizardLog, ["AI Wizard: loaded Nano's reel as the selection “\(NanoOpenIn.fullSelectionName(request))”."])
            return id
        } catch {
            if generation == profileGeneration { presentError("Could not load Nano's reel into the AI Wizard", error) }
            return nil
        }
    }
}
