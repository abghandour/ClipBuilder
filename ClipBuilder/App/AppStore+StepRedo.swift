import Foundation

/// Redoing one step of one file from the Sources inspector's checklist.
/// See docs/Sources-Inspector-Plan.md.
extension AppStore {
    /// Runs the step again. `tag` is a model picker tag ("provider|model")
    /// for the steps an AI model does; `engine` is the transcript's. The
    /// choice is remembered for this file.
    func redoStep(_ kind: FileStepSummary.Kind, video: VideoRecord, tag: String? = nil, engine: TranscriptionEngine? = nil) {
        // Research reads the web, not the video file.
        guard video.isPresent || kind == .fightResearch else { presentError(VideoRecord.notPresentReason); return }
        // "provider|" is a provider on its default model: keep the empty half.
        let parts = (tag ?? "").split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let provider = parts.count == 2 && !parts[0].isEmpty ? parts[0] : nil
        let model = provider != nil && !parts[1].isEmpty ? parts[1] : nil
        if let choice = engine?.id ?? (provider == nil ? nil : tag) {
            FileStepModels.remember(choice, kind: kind, hash: video.hash, profile: activeProfile.profileName)
        }
        switch kind {
        case .people: rerun(.people, video: video, provider: provider, model: model)
        case .scenes: rerun(.analysis, video: video, provider: provider, model: model)
        case .exchanges: rerun(.exchanges, video: video, provider: provider, model: model, reusePeople: true)
        case .transcript: rerun(.transcript, video: video, engine: engine)
        case .fightScore: scoreFightAction(video: video, provider: provider, model: model)
        case .speakerNames: nameSpeakers(video: video)
        case .fightResearch: refreshFightResearch(video: video, provider: provider, model: model)
        }
    }

    /// The work a redo of this step would collide with is running.
    func isStepBusy(_ kind: FileStepSummary.Kind, video: VideoRecord) -> Bool {
        switch kind {
        case .people: isDetectingPeople
        case .scenes, .exchanges: isAnalyzing
        case .transcript: transcribingVideoIDs.contains(video.id)
        case .fightScore: fightScoringInFlight.contains(video.id)
        case .speakerNames: speakerMappingVideoIDs.contains(video.id)
        case .fightResearch: fightResearchInFlight.contains(video.id)
        }
    }

    /// The model picker tag a redo opens on: the file's remembered choice,
    /// else what the task is routed to now.
    func redoModelTag(_ kind: FileStepSummary.Kind, task: String, video: VideoRecord) async -> String {
        let choices = FileStepModels.load(profile: activeProfile.profileName)
        if let saved = FileStepModels.choice(kind, hash: video.hash, in: choices) { return saved }
        let routed = await ai.resolveProviderModel(task: task)
        return "\(routed.provider)|\(routed.model ?? "")"
    }

    /// The engine a transcript redo opens on: the file's remembered one when
    /// it can still be used, else the first offered (the default from Settings).
    func redoEngine(video: VideoRecord, options: [TranscriptionEngine]) -> TranscriptionEngine? {
        let choices = FileStepModels.load(profile: activeProfile.profileName)
        let saved = FileStepModels.choice(.transcript, hash: video.hash, in: choices)
        return options.first { $0.id == saved } ?? options.first
    }
}
