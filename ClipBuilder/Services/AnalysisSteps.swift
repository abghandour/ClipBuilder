import Foundation

/// The analysis steps a recording still needs, by file type, behind the
/// Sources pane's "Analyze (N steps)" footer. Renaming and video generation
/// are not analysis and never count.
nonisolated enum AnalysisSteps {
    /// True when a missing-steps batch must not start (`AppStore.isMissingStepsBatchBusy`).
    static func batchBusy(batchRunning: Bool, analyzing: Bool, detectingPeople: Bool, transcribing: Bool,
                          fightScoring: Bool, mappingSpeakers: Bool) -> Bool {
        batchRunning || analyzing || detectingPeople || transcribing || fightScoring || mappingSpeakers
    }

    enum Step: String, CaseIterable, Sendable {
        case people, scenes, transcript, speakerNames, exchanges, fightScore

        var title: String {
            switch self {
            case .people: "Detect people"
            case .scenes: "Create scenes"
            case .transcript: "Transcribe"
            case .speakerNames: "Name speakers"
            case .exchanges: "Group exchanges"
            case .fightScore: "Score fight action"
            }
        }

        /// What the step produces, for the "?" beside the Analyze button.
        var detail: String {
            switch self {
            case .people: "Finds the faces in the recording so people can be named."
            case .scenes: "Cuts the recording into scenes and describes each one."
            case .transcript: "Turns the speech into a transcript with word times."
            case .speakerNames: "Works out who is talking in each transcript line."
            case .exchanges: "Groups the transcript into question-and-answer exchanges."
            case .fightScore: "Scores the fight action in each scene."
            }
        }

        /// Steps that land in a new analyze batch; the rest update the video in place.
        var needsBatch: Bool { self == .scenes || self == .exchanges }
    }

    /// Fight scoring below this version saw one still a second, missed most
    /// strikes, and counts as missing.
    static let currentFightScoreVersion = 3

    /// What the pipeline produces for a type. Podcast and Interview take the
    /// podcast pass (transcript first, then exchanges); Fight adds scoring;
    /// Talking Head is transcript only; everything else, untyped included, gets the visual pass.
    static func expected(for type: VideoType?) -> [Step] {
        switch type {
        case .podcast, .interview: [.people, .transcript, .speakerNames, .exchanges]
        case .talkingHead: [.transcript]
        case .fight: [.people, .scenes, .fightScore]
        case .recap: [.people, .scenes, .transcript, .fightScore]
        default: [.people, .scenes, .transcript]
        }
    }

    /// Expected steps with no result yet, or one older than the current pipeline.
    static func missing(video: VideoRecord, report: AnalysisCoverage.Report,
                        peopleCount: Int, passes: [AnalysisPassRecord],
                        speakerNaming: SpeakerClusterNaming.Verdict? = nil) -> [Step] {
        expected(for: video.type).filter { step in
            switch step {
            case .people:
                peopleCount == 0 && video.peopleDetectedAt == nil
            case .transcript:
                !report.hasTranscript || !report.transcriptUsable
            case .speakerNames:
                // No map at all (the transcript was redone outside the
                // podcast pass) is as missing as a suspicious one.
                speakerNaming?.isSuspicious == true
                    || (report.hasTranscript && report.transcriptUsable && speakerNaming == nil)
            case .scenes:
                !report.hasRun || report.state == .outdated(stage: "Visual analysis")
                    || report.state == .outdated(stage: AnalysisCoverage.typeChangedStage)
            case .exchanges:
                !report.hasRun || report.state == .missingExchanges
                    || report.state == .outdated(stage: "Podcast exchanges")
                    || report.state == .outdated(stage: AnalysisCoverage.typeChangedStage)
            case .fightScore:
                !fightScoreCurrent(videoID: video.id, passes: passes)
            }
        }
    }

    /// A completed current-version score that is not older than the file's
    /// latest scene analysis. Scenes drive the scoring pass, so a score
    /// taken before the scenes were rebuilt describes footage that no longer
    /// exists in the project.
    static func fightScoreCurrent(videoID: Int64, passes: [AnalysisPassRecord]) -> Bool {
        guard let score = latestFightScore(videoID: videoID, passes: passes) else { return false }
        return !fightScoreOutdated(score, videoID: videoID, passes: passes)
    }

    /// True when a current-version score exists but the scenes were rebuilt after it.
    static func fightScoreOutdated(videoID: Int64, passes: [AnalysisPassRecord]) -> Bool {
        guard let score = latestFightScore(videoID: videoID, passes: passes) else { return false }
        return fightScoreOutdated(score, videoID: videoID, passes: passes)
    }

    private static func latestFightScore(videoID: Int64, passes: [AnalysisPassRecord]) -> AnalysisPassRecord? {
        guard let latest = passes.filter({ $0.videoID == videoID && $0.pass == .fightScore })
            .max(by: { started($0) < started($1) }),
              latest.status == .completed, latest.version >= currentFightScoreVersion else { return nil }
        // Before coverage was persisted, partial passes were incorrectly
        // completed but their summary still recorded the missing windows.
        let summary = FightSampling.noteSummary(latest) ?? ""
        guard !summary.contains(" failed"), !summary.contains(" without frames") else { return nil }
        return latest
    }

    private static func fightScoreOutdated(_ score: AnalysisPassRecord, videoID: Int64, passes: [AnalysisPassRecord]) -> Bool {
        guard let scenes = passes.filter({ $0.videoID == videoID && $0.pass == .scenes && $0.status == .completed })
            .max(by: { started($0) < started($1) }) else { return false }
        return started(score) < started(scenes)
    }

    /// Passes store a fractional epoch; anything else sorts first.
    private static func started(_ pass: AnalysisPassRecord) -> Double { Double(pass.startedAt) ?? 0 }

    static func buttonTitle(count: Int) -> String {
        "Analyze (\(count) step\(count == 1 ? "" : "s"))"
    }

    /// Files with at least one missing step, and the steps summed over them.
    static func summary(_ missing: [Int64: [Step]]) -> (files: Int, steps: Int) {
        let present = missing.filter { !$0.value.isEmpty }
        return (present.count, present.values.reduce(0) { $0 + $1.count })
    }

    static func batchButtonTitle(files: Int, steps: Int) -> String {
        "\(files) file\(files == 1 ? "" : "s") · Analyze \(steps) step\(steps == 1 ? "" : "s")"
    }
}

/// One press of the Sources "N files · Analyze N steps" button. In-place steps
/// (people, transcript, fight score) run first for the files that need nothing
/// else; files that need a new analyze batch wait until that work is idle, so
/// the batch's own people detection is never skipped behind the in-place run.
/// When everything is idle the profile syncs with the team, if attached, so
/// teammates receive the results instead of paying for the same AI work.
nonisolated struct AnalysisStepBatch: Sendable, Equatable {
    /// Files still waiting for their analyze batch, with the steps each needs.
    var batch: [Int64: [AnalysisSteps.Step]]
    var syncWhenDone: Bool
    /// The profile generation that started the run; a switch abandons it.
    var generation: Int = 0
    /// Phase 2's request capture is in flight; the batch stays queued until
    /// analyze actually starts, so a run that could not start is retried.
    var starting: Bool = false
    /// The batch files and languages as they were at the start: switching
    /// project during the in-place phase must not drop Phase 2 files or run
    /// them in the other project's languages.
    var videos: [Int64: VideoRecord] = [:]
    var languages: ProjectLanguages?
    var projectName: String?

    enum Action: Equatable {
        case wait
        case startBatch([Int64: [AnalysisSteps.Step]])
        case finish(sync: Bool)
    }

    static func partition(_ missing: [Int64: [AnalysisSteps.Step]])
        -> (inPlace: [Int64: [AnalysisSteps.Step]], batch: [Int64: [AnalysisSteps.Step]]) {
        var inPlace: [Int64: [AnalysisSteps.Step]] = [:]
        var batch: [Int64: [AnalysisSteps.Step]] = [:]
        for (id, steps) in missing where !steps.isEmpty {
            if steps.contains(where: \.needsBatch) {
                // The batch's podcast pass maps speakers on the transcript
                // it ends up with; naming them in place first would read
                // the transcript the batch is about to replace.
                batch[id] = steps.filter { $0 != .speakerNames }
                // A batch of scenes alone names nobody.
                if steps.contains(.speakerNames), !steps.contains(where: { [.exchanges, .transcript, .people].contains($0) }) {
                    inPlace[id] = [.speakerNames]
                }
            } else {
                inPlace[id] = steps
            }
        }
        return (inPlace, batch)
    }

    /// Decide from the store's in-flight flags what happens next.
    func next(inPlaceBusy: Bool, analyzing: Bool) -> Action {
        if inPlaceBusy || analyzing || starting { return .wait }
        if !batch.isEmpty { return .startBatch(batch) }
        return .finish(sync: syncWhenDone)
    }
}
