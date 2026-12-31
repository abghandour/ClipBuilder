import Foundation

/// Coverage comes from saved runs and content, never a visual-analysis timestamp.
nonisolated enum AnalysisCoverage {
    /// Fight coverage is independent of visual/podcast pipeline versions.
    /// The note older builds wrote on a cancelled scoring receipt for a
    /// video that is not fight footage. Nothing was attempted, so such rows
    /// are not scoring history (no receipt is written for the skip now).
    static let unsupportedFightNote = "Video does not support fight scoring"

    static func isTypeSkip(_ pass: AnalysisPassRecord) -> Bool {
        pass.pass == .fightScore && pass.status == .cancelled && pass.note == unsupportedFightNote
    }

    /// True when the latest receipt of some pass kind did not complete. A
    /// failure that a later attempt fixed is history, not unfinished work.
    static func hasUnfinishedPasses(videoID: Int64, passes: [AnalysisPassRecord]) -> Bool {
        var latest: [AnalysisPassRecord.Pass: AnalysisPassRecord.Status] = [:]
        for pass in passes where pass.videoID == videoID && !isTypeSkip(pass) { latest[pass.pass] = pass.status }
        return latest.values.contains { $0 != .completed }
    }

    static func fightMessage(videoID: Int64, passes: [AnalysisPassRecord], legacyEvents: [FightEventRecord]) -> String {
        let rows = passes.filter { $0.videoID == videoID && !isTypeSkip($0) }
        var parts: [String] = []
        for pass in [AnalysisPassRecord.Pass.fightScore, .strikePose] {
            let matching = rows.filter { $0.pass == pass }
            let label = pass == .fightScore ? "scored" : "pose"
            if let completed = matching.last(where: { $0.status == .completed }) {
                parts.append("\(label) v\(completed.version)" + (pass == .fightScore && completed.version < 2 ? " (no attempts)" : ""))
                if pass == .fightScore, AnalysisSteps.fightScoreOutdated(videoID: videoID, passes: passes) {
                    parts.append("scenes changed since")
                }
            } else if pass == .fightScore && !legacyEvents.isEmpty {
                parts.append("scored v1 (no attempts)")
            }
            if let latest = matching.last, latest.status != .completed {
                parts.append("\(pass == .fightScore ? "scoring" : "pose") \(latest.status.rawValue)")
            }
        }
        return parts.isEmpty ? "Not scored" : parts.joined(separator: " · ")
    }

    nonisolated struct Report: Equatable, Sendable {
        var qaCount: Int
        var hasTranscript: Bool
        /// False when the transcript exists but is in the wrong language for
        /// the video or too thin: the transcript step is still missing.
        var transcriptUsable: Bool = true
        var hasRun: Bool
        var latestPipeline: Int?
        var unfinishedWork: Bool = false
        var sameAsActive: Bool? = nil
        /// The type the active run was captured as, when recorded.
        var ranAs: VideoType? = nil
        var state: State
    }

    nonisolated enum State: Equatable, Sendable {
        case upToDate
        case needsAnalysis
        case transcriptOnly
        case missingExchanges
        case outdated(stage: String)
        case untyped
    }

    nonisolated enum Action: Equatable, Sendable {
        case analyze, runExchanges, setType
        /// A transcript-only type (Talking Head) needs only its transcript.
        case transcribe

        var title: String {
            switch self {
            case .analyze: "Analyze"
            case .runExchanges: "Run exchanges"
            case .setType: "Set type"
            case .transcribe: "Transcribe"
            }
        }
    }

    static func report(video: VideoRecord, runs: [AnalysisRun], scenes: [SceneRecord],
                       transcriptCount: Int) -> Report {
        let active = ActiveLayers.resolve(videoID: video.id, pinnedRunKey: video.activeRunKey, runs: runs, passes: [])
        return report(video: video, activeRun: active.run, scenes: scenes, transcriptCount: transcriptCount)
    }

    static func report(video: VideoRecord, activeRun: AnalysisRun?, scenes: [SceneRecord],
                       transcriptCount: Int, transcriptUsable: Bool = true, transcriptKey: String? = nil,
                       passes: [AnalysisPassRecord] = [],
                       hasCheckpoint: Bool = false, duplicateOf: AnalysisRun? = nil) -> Report {
        let latest = activeRun
        let qaCount = scenes.count { $0.videoID == video.id && (activeRun == nil || $0.runID == activeRun?.id) && !$0.ignored && $0.tags.contains("q&a") }
        let pipeline = AISettingsJSON.decode(AnalysisRunSettings.self, latest?.settingsJSON)?.pipeline
        let state: State
        if video.type?.transcriptOnly == true {
            // Only the transcript is analyzed, so a usable one is up to date
            // with or without a run, including a run from before the video
            // was re-typed.
            state = transcriptCount > 0 && transcriptUsable ? .upToDate : .needsAnalysis
        } else if latest == nil {
            state = transcriptCount > 0 ? .transcriptOnly : .needsAnalysis
        } else if video.type == nil && qaCount == 0 {
            // A run exists and the type is still unknown: the classifier
            // found nothing (or the visual pass never set one), so the
            // user must choose before anything type-specific can run.
            state = .untyped
        } else if typeChanged(run: latest, type: video.type) {
            state = .outdated(stage: typeChangedStage)
        } else if video.type?.usesPodcastPass == true && qaCount == 0 && !exchangesCompleted(run: latest, passes: passes) {
            state = .missingExchanges
        } else if video.type?.usesPodcastPass == true, exchangesFromOtherTranscript(run: latest, transcriptKey: transcriptKey) {
            state = .outdated(stage: "Podcast exchanges")
        } else if (pipeline ?? 0) < AnalysisPipeline.current(for: video.type) {
            state = .outdated(stage: video.type?.usesPodcastPass == true ? "Podcast exchanges" : "Visual analysis")
        } else {
            state = .upToDate
        }
        return Report(qaCount: qaCount, hasTranscript: transcriptCount > 0, transcriptUsable: transcriptUsable, hasRun: latest != nil,
                      latestPipeline: pipeline,
                      // A transcript-only file (Talking Head) never resumes an analysis.
                      unfinishedWork: video.type?.transcriptOnly != true
                          && (hasCheckpoint || hasUnfinishedPasses(videoID: video.id, passes: passes)),
                      sameAsActive: duplicateOf.map { $0.id == activeRun?.id }, ranAs: runType(latest), state: state)
    }

    static let typeChangedStage = "Type changed"

    /// The run's own exchanges receipt completed: a Q&A pass that found no
    /// exchanges is done, as `AnalysisDuplicates.missingPasses` counts it,
    /// not missing. Receipts are in write order, so the last one is current.
    static func exchangesCompleted(run: AnalysisRun?, passes: [AnalysisPassRecord]) -> Bool {
        guard let run, let runKey = run.runKey else { return false }
        return passes.last { $0.videoID == run.videoID && $0.pass == .exchanges && $0.runKey == runKey }?.status == .completed
    }

    /// The type the run was captured as, when its request recorded one.
    static func runType(_ run: AnalysisRun?) -> VideoType? {
        AISettingsJSON.decode(AnalysisRequest.self, run?.requestJSON)?.videoType.flatMap(VideoType.init(rawValue:))
    }

    /// True when the active run analyzed the footage as another type than
    /// the one it has now: its scenes or exchanges were built with the
    /// wrong prompt and the wrong pass.
    static func typeChanged(run: AnalysisRun?, type: VideoType?) -> Bool {
        guard let type, let ran = runType(run) else { return false }
        return ran != type
    }

    /// True when the run grouped its exchanges from a transcript set other
    /// than the active one (transcribed again in another language, say):
    /// its exchanges no longer line up with the lines on screen.
    static func exchangesFromOtherTranscript(run: AnalysisRun?, transcriptKey: String?) -> Bool {
        guard let transcriptKey, !transcriptKey.isEmpty,
              let runKey = AISettingsJSON.decode(AnalysisRequest.self, run?.requestJSON)?.transcriptKey else { return false }
        return runKey != transcriptKey
    }

    static func action(for state: State, type: VideoType? = nil) -> Action? {
        if type?.transcriptOnly == true { return state == .upToDate ? nil : .transcribe }
        return switch state {
        case .upToDate: nil
        case .needsAnalysis, .transcriptOnly: .analyze
        case .missingExchanges: .runExchanges
        case .outdated(let stage): stage == "Podcast exchanges" ? .runExchanges : .analyze
        case .untyped: .setType
        }
    }

    static func message(for state: State, type: VideoType?) -> String {
        if let type, type.transcriptOnly, state != .upToDate {
            return "A \(type.label.lowercased()) video is only transcribed, and this one has no usable transcript yet. Choose Transcribe to make one."
        }
        return switch state {
        case .upToDate:
            "Analysis is up to date."
        case .needsAnalysis:
            "This recording has not been analyzed. Choose Analyze to run its analysis stages."
        case .transcriptOnly:
            "This recording has a transcript but no analysis run. Choose Analyze to add scenes and, for Podcast or Interview, Q&A exchanges."
        case .missingExchanges:
            "Exchanges were never grouped for this \(type?.label.lowercased() ?? "recording"). Choose Run exchanges to group its questions and answers for Express."
        case .outdated(let stage) where stage == typeChangedStage:
            "This recording was analyzed as another type; it is now \(type?.label ?? "untyped"). Choose Analyze to redo its analysis as \(type?.label ?? "this type")."
        case .outdated(let stage):
            "\(stage) was made with an older version of the app. Choose \(action(for: state)?.title ?? "Analyze") to update it."
        case .untyped:
            "This recording has no type, so analysis cannot tell a talk from a fight. Set the type, then analyze."
        }
    }

    /// The type-change message naming both types, when the run recorded one.
    static func typeChangedMessage(ran: VideoType?, now: VideoType?) -> String {
        "Analyzed as \(ran?.label ?? "another type"); it is now \(now?.label ?? "untyped"). Choose Analyze to redo the analysis as \(now?.label ?? "this type")."
    }

    /// A state alone cannot distinguish an old pass from a current pass with no candidates.
    static func message(for report: Report, type: VideoType?) -> String {
        if type?.transcriptOnly == true { return message(for: report.state, type: type) }
        if report.sameAsActive == true { return "Up to date, same settings." }
        if report.state == .outdated(stage: typeChangedStage) { return typeChangedMessage(ran: report.ranAs, now: type) }
        if report.state == .upToDate, type?.usesPodcastPass == true, report.qaCount == 0 {
            return "Analysis is up to date. Its Q&A pass ran and found no exchanges."
        }
        if report.state == .missingExchanges,
           (report.latestPipeline ?? 0) >= AnalysisPipeline.current(for: type) {
            return "No exchanges were found for this \(type?.label.lowercased() ?? "recording"). Choose Run exchanges to try podcast exchanges again."
        }
        return message(for: report.state, type: type)
    }
}
