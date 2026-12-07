import Foundation
import Synchronization

/// Technique analysis: an AI breakdown of sparring or fight footage for
/// viewers, as drawings with overlay text and a spoken script. Runs as a
/// background job and saves nothing; the review sheet adds what the user
/// keeps. See docs/Technique-Analysis-Plan.md.
extension AppStore {
    func isAnalyzingTechnique(videoID: Int64) -> Bool {
        jobs.running.contains { $0.kind == .techniqueAnalysis && $0.subjectID == String(videoID) }
    }

    /// The calls a run would make before any moment is found; 0 when there
    /// is nothing to analyse (a long video with no scored exchange).
    func techniqueWindows(video: VideoRecord, scope: TechniqueAnalysis.Scope) -> Int {
        let events = (fightEvents[video.id] ?? []).map { (time: $0.time, end: $0.endTime) }
        return TechniqueAnalysis.windows(scope: scope, eventTimes: events, duration: video.duration).count
    }

    func startTechniqueAnalysis(video: VideoRecord, scope: TechniqueAnalysis.Scope, focusKey: String?,
                                depth: TechniqueAnalysis.Depth) {
        guard let database else { return }
        guard video.isLocal else {
            presentNotice("Analyze Technique", "\(video.filename) is not on this Mac. Download or import it first.")
            return
        }
        let events = fightEvents[video.id] ?? []
        let windows = TechniqueAnalysis.windows(scope: scope, eventTimes: events.map { (time: $0.time, end: $0.endTime) },
                                                duration: video.duration)
        guard !windows.isEmpty else {
            presentNotice("Analyze Technique",
                          "This video has no scored exchanges to go by. Score the fight first, or pick a clip and analyze that segment.")
            return
        }
        let names = Dictionary(people.map { ($0.key, $0.name.isEmpty ? $0.key : $0.name) }, uniquingKeysWith: { first, _ in first })
        let hints = events.map {
            TechniqueAnalysis.Hint(time: $0.time, fighter: names[$0.fighterKey] ?? $0.fighterKey,
                                   action: $0.action.replacingOccurrences(of: "_", with: " "))
        }
        let range: ClosedRange<Double>? = if case .segment(let segment) = scope { segment } else { nil }
        let generation = profileGeneration
        let ai = ai
        let url = video.url
        jobs.start(.techniqueAnalysis, title: "Technique: \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: String(video.id)) { [weak self] log in
            let fighters = try await database.fetchVideoPeople(videoID: video.id).map {
                TechniqueAnalysis.Fighter(key: $0.key, name: $0.displayName, descriptor: $0.descriptor)
            }
            let focus = focusKey.flatMap { key in fighters.first { $0.key == key } }
            // One step per part read, then one per moment placed; the second
            // count is not known yet, so the parts take the first half.
            let finished = Mutex(0)
            let read = try await BoundedConcurrency.map(windows, limit: FightSampling.concurrency) { _, window -> WindowOutcome in
                try Task.checkCancellation()
                let sheets = FightSampling.sheets(FightSampling.timestamps(window: window))
                let extraction = await FightFrameSheets.frames(url: url, sheets: sheets)
                let inside = hints.filter { $0.time >= window.start && $0.time <= window.end }
                let prompt = TechniqueAnalysis.prompt(window: window, fighters: fighters, hints: inside,
                                                      focus: focus, depth: depth)
                var outcome = WindowOutcome()
                do {
                    let response = try await ai.call(prompt: prompt, task: .technique, frames: extraction.frames, log: log)
                    outcome.moments = TechniqueAnalysis.parse(response.text, window: window, fighters: fighters,
                                                              stills: extraction.extracted.sorted(), depth: depth)
                    outcome.provenance = response.provenance
                } catch is CancellationError {
                    throw CancellationError()
                } catch AIError.notAuthenticated(let provider, let detail) {
                    // Every part would fail the same way: stop and ask for the sign-in.
                    throw AIError.notAuthenticated(provider: provider, detail: detail)
                } catch {
                    outcome.failure = error.userMessage
                    log("A part could not be read: \(error.userMessage)")
                }
                let done = finished.withLock { count -> Int in
                    count += 1
                    return count
                }
                log("Read part \(done) of \(windows.count)")
                log("PROGRESS:\(Double(done) / Double(windows.count) / 2)")
                return outcome
            }
            let failures = read.compactMap(\.failure)
            if failures.count == read.count, let first = failures.first { throw AppJobEmptyResult(message: first) }
            let moments = TechniqueAnalysis.merged(read.map(\.moments))
            guard !moments.isEmpty else {
                throw AppJobEmptyResult(message: "Nothing specific enough to break down was found in this footage.")
            }

            // The fighter tracker, when it is on, finds the fighters at each
            // moment so the drawing needs one call instead of two.
            let roster = (try? await FighterTracking.roster(database: database, videoID: video.id)) ?? []
            let fixes = (try? await database.fetchFighterBindings(videoID: video.id).map(\.fix)) ?? []
            let placed = Mutex(0)
            let aspects = Mutex<[CGFloat]>([])
            let items = try await BoundedConcurrency.map(moments, limit: FightSampling.concurrency) { _, moment -> TechniqueReview.Item in
                try Task.checkCancellation()
                var figures: [Telestration.Figure] = []
                if let still = await TechniqueFrames.still(url: url, time: moment.time) {
                    aspects.withLock { $0.append(still.aspect) }
                    do {
                        let tracked = await Self.trackedFighters(url: url, moment: moment, roster: roster, fixes: fixes,
                                                                 duration: video.duration, aspect: still.aspect)
                        figures = try await TechniqueFrames.figures(for: moment, fighters: fighters, still: still,
                                                                    ai: ai, tracked: tracked, log: log)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // The moment is kept as text; the user can draw it.
                        log("A drawing could not be placed: \(error.userMessage)")
                    }
                }
                let done = placed.withLock { count -> Int in
                    count += 1
                    return count
                }
                log("Placed drawing \(done) of \(moments.count)")
                log("PROGRESS:\(0.5 + Double(done) / Double(moments.count) / 2)")
                return TechniqueReview.Item(id: moment.id, moment: moment,
                                            drawing: TechniqueAnalysis.drawing(for: moment, figures: figures),
                                            described: moment.marks.count)
            }
            let aspect = aspects.withLock { $0.first } ?? (video.height > 0 ? CGFloat(video.width) / CGFloat(video.height) : 16.0 / 9)
            var review = TechniqueReview(video: video, aspect: aspect, range: range, depth: depth, items: items,
                                         provenance: read.compactMap(\.provenance).first,
                                         failedWindows: failures.count, windows: windows.count,
                                         focusKey: focus?.key, createdAt: Date())
            // Saved before the review opens, in the library the run started
            // in: quitting or closing the sheet no longer costs the analysis,
            // and Team Sync carries it to the other Macs.
            do {
                review.recordID = try await database.saveTechniqueAnalysis(review).id
            } catch {
                ErrorLog.record("Technique analysis", "The analysis could not be saved: \(error.localizedDescription)")
                log("The analysis could not be saved, so it lasts only until this review is closed.")
            }
            guard let self, self.profileGeneration == generation else { return nil }
            return .techniqueAnalysis(review)
        }
    }

    /// The moment's fighter and opponent as the fighter tracker sees them,
    /// read over the second before the moment; empty when the tracker is off
    /// or does not see both.
    nonisolated static func trackedFighters(url: URL, moment: TechniqueAnalysis.Moment, roster: [FighterTracks.Fighter],
                                            fixes: [FighterTracks.Fix],
                                            duration: Double, aspect: CGFloat) async -> [TechniqueAnalysis.Who: FighterPose.Person] {
        let range = FighterTracking.window(around: moment.time, before: 0.6, after: 0.2, duration: duration, fixes: fixes)
        guard let tracks = await FighterTracking.tracks(url: url, range: range, fighters: roster, fixes: fixes,
                                                        aspect: aspect)
        else { return [:] }
        let seen = FighterTracks.fighters(in: tracks, at: moment.time).map { (key: $0.track.key, person: $0.person) }
        return TechniqueAnalysis.who(seen: seen, moment: moment)
    }

    /// Adds each moment's clip (setup, pause, result) to the video's Express
    /// fight footage in the open project. A moment an existing clip already
    /// shows with its setup and result is left as it is. Returns what went
    /// wrong, or nil.
    func addTechniqueClips(_ clips: [(range: ClosedRange<Double>, time: Double)], videoID: Int64) async -> String? {
        guard !clips.isEmpty else { return nil }
        guard let database else { return "No library is open." }
        guard let projectID = activeProjectID else { return "No project is open." }
        do {
            let existing = try await database.fetchFightPicks(projectID: projectID, videoID: videoID)
            let wanted = clips.filter { clip in
                clip.range.upperBound > clip.range.lowerBound && !existing.contains {
                    $0.start <= clip.time - TechniqueAnalysis.minimumLead && $0.end >= clip.time + TechniqueAnalysis.minimumTail
                }
            }
            guard !wanted.isEmpty else { return nil }
            // The Express page showing this video keeps its own list: go through it.
            if let run = miniRuns[.fightMetrics], run.projectID == projectID, run.fight != nil, !isWizardRunning,
               run.video.id == videoID {
                addMiniFightPicks(wanted.map { (range: $0.range, eventIDs: []) })
            } else {
                for clip in wanted {
                    _ = try await database.addFightPick(projectID: projectID, videoID: videoID, start: clip.range.lowerBound,
                                                        end: clip.range.upperBound, eventIDs: [])
                }
            }
            return nil
        } catch {
            ErrorLog.record("Technique analysis", error.localizedDescription)
            return error.localizedDescription
        }
    }

    /// The saved analyses of a video, newest first: this Mac's and the team's.
    func techniqueAnalyses(videoID: Int64) async -> [TechniqueAnalysisRecord] {
        guard let database else { return [] }
        do {
            return try await database.fetchTechniqueAnalyses(videoID: videoID)
        } catch {
            ErrorLog.record("Technique analysis", error.localizedDescription)
            return []
        }
    }

    /// Keeps the review sheet's edits. Returns what went wrong, or nil.
    func updateTechniqueAnalysis(id: Int64, items: [TechniqueReview.Item]) async -> String? {
        guard let database else { return "No library is open." }
        do {
            return try await database.updateTechniqueAnalysis(id: id, items: items)
                ? nil : "This analysis was deleted, so the edit was not saved."
        } catch {
            ErrorLog.record("Technique analysis", error.localizedDescription)
            return error.localizedDescription
        }
    }

    func deleteTechniqueAnalysis(id: Int64) async -> String? {
        guard let database else { return "No library is open." }
        do {
            try await database.deleteTechniqueAnalysis(id: id)
            return nil
        } catch {
            ErrorLog.record("Technique analysis", error.localizedDescription)
            return error.localizedDescription
        }
    }

    /// Add the kept moments of a review to the video as drawings. A moment
    /// that replaces a saved drawing carries that drawing's id. Returns the
    /// first failure, or nil.
    func addTechniqueDrawings(_ drawings: [(replacing: Int64?, drawing: Telestration)], videoID: Int64) async -> String? {
        for item in drawings {
            let record = TelestrationRecord(id: item.replacing ?? 0, videoID: videoID, drawing: item.drawing)
            if let failure = await saveTelestration(record) { return failure }
        }
        return nil
    }
}

private nonisolated struct WindowOutcome: Sendable {
    var moments: [TechniqueAnalysis.Moment] = []
    var provenance: AIProvenance?
    var failure: String?
}

// MARK: - Generated voice

extension AppStore {
    /// The profile's commentary voice; saved with the shared profile.
    func setCommentaryVoice(_ identifier: String) {
        var editing = editingDefaults
        guard editing.commentaryVoice != identifier else { return }
        editing.commentaryVoice = identifier
        var profile = activeProfile
        profile.editing = editing
        do {
            try ProfileStore.save(profile)
        } catch {
            presentError("Commentary voice", error)
            return
        }
        activeProfile = profile
        if let index = profiles.firstIndex(where: { $0.profileName == profile.profileName }) { profiles[index] = profile }
        queueSharedProfileSync()
    }

    /// Says a drawing's script in `voiceID`, as voice takes of the reel
    /// (`voice`) inside the pause, and returns the drawing paced to them.
    /// A job with a status-bar row and Stop. Sentences the voice failed on
    /// keep their estimated length and are counted in the result.
    func generateDrawingVoice(_ drawing: Telestration, voice: TelestratorVoice, voiceID: String,
                              language: String) async throws -> (drawing: Telestration, failed: Int) {
        guard let database else { throw ScriptError.invalid("No library is open.") }
        let sentences = TelestrationVoice.sentences(of: drawing)
        guard !sentences.isEmpty else { throw ScriptError.invalid("This drawing has no script to say.") }
        let library = voiceOver
        var result: (drawing: Telestration, failed: Int) = (drawing, 0)
        try await runVoiceOverJob(title: "Commentary voice: \(sentences.count) sentence\(sentences.count == 1 ? "" : "s")",
                                  group: "technique-voice-\(voice.videoID)") {
            let folder = database.voiceTakesDirectory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var spoken: [TelestrationVoice.Spoken?] = []
            var copied: [URL] = []
            do {
                for sentence in sentences {
                    try Task.checkCancellation()
                    do {
                        let audio = try await DubSynthesizer.shared.synthesize(text: sentence.text, voice: voiceID, rate: 1)
                        let duration = try DubSynthesizer.fileDuration(of: audio)
                        // A copy of its own: the synthesizer's cache may be cleared.
                        let leaf = UUID().uuidString.lowercased() + "." + (audio.pathExtension.isEmpty ? "caf" : audio.pathExtension)
                        let target = folder.appendingPathComponent(leaf)
                        try FileManager.default.copyItem(at: audio, to: target)
                        copied.append(target)
                        spoken.append(TelestrationVoice.Spoken(file: leaf, duration: duration))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        ErrorLog.record("Commentary voice", error.localizedDescription)
                        spoken.append(nil)
                    }
                }
                guard spoken.contains(where: { $0 != nil }) else {
                    throw ScriptError.invalid("The voice could not say any sentence of this script.")
                }
                let plan = TelestrationVoice.plan(drawing, spoken: spoken, projectID: voice.owner.projectID,
                                                  videoID: voice.videoID, language: language)
                if let failure = await library.replaceGenerated(videoID: voice.videoID, time: plan.drawing.time,
                                                                with: plan.takes, owner: voice.owner, database: database) {
                    throw ScriptError.invalid("The voice could not be saved (\(failure)).")
                }
                result = (plan.drawing, spoken.filter { $0 == nil }.count)
            } catch {
                for url in copied { try? FileManager.default.removeItem(at: url) }
                throw error
            }
        }
        return result
    }
}
