import Foundation

/// Nano's Several Reels: the passages found for every mood as a list of
/// reels, made one after another by the queue.
extension AppStore {
    /// Opens the list. Topics without a name yet get one: it titles the reel.
    func nanoOpenSeveral() {
        guard let video = nano.video, nanoContentIsRead(video, title: "Several Reels") else { return }
        nanoStopReelPlay()
        nano.severalShown = true
        nanoReadSeveralTopics(video, naming: true)
    }

    func nanoReadSeveralTopics(_ video: VideoRecord, naming: Bool = false) {
        guard let database else { return }
        let generation = profileGeneration
        Task {
            let topics = (try? await database.fetchTopicRanges(videoID: video.id)) ?? []
            guard generation == profileGeneration, nano.videoID == video.id else { return }
            nano.severalTopics = topics
            if naming { nameTopics(video: video, topics: topics) }
        }
    }

    func nanoSeveralReels() -> [NanoSeveral.Candidate] {
        let moods = NanoMood.allCases.compactMap { nanoSavedPicks($0) }
        let found = NanoSeveral.candidates(moods, target: NanoPickRules.target(nano.targetSeconds), limits: nano.limits)
        let titles = NanoSeveral.numbered(found.map { NanoSeveral.title($0.ranges, topics: nano.severalTopics, words: nano.words) })
        return zip(found, titles).map { item, title in
            NanoSeveral.Candidate(mood: item.mood, ranges: item.ranges, title: title,
                                  quote: item.ranges.first.map { MiniWizardTranscriptRules.text(for: $0, words: nano.words) } ?? "")
        }
    }

    /// The versions each of them is made in: the ones ticked for this video.
    func nanoSeveralLanguages(_ video: VideoRecord) -> [LanguageTarget] {
        nanoSelectedLanguages(nanoOptions(nano.settings, video: video), video: video)
    }

    func nanoSeveralTotal(_ reels: [NanoSeveral.Candidate], video: VideoRecord) -> NanoSeveral.Total {
        let options = nanoOptions(nano.settings, video: video), languages = nanoSeveralLanguages(video)
        let eleven = settings.ai.elevenLabs ?? ElevenLabsSettings()
        let rate = dubEngine == .elevenLabs ? ElevenLabsDubUsage.likelyCreditsPerCharacter(eleven.model) : 0
        let model = LipSync.model(settings.ai.lipSync?.model)
        return NanoSeveral.total(
            reels.map { reel in
                (reel.seconds, reel.ranges.reduce(0) { $0 + MiniWizardTranscriptRules.text(for: $1, words: nano.words).count })
            },
            versions: languages.count,
            dubs: languages.compactMap(\.dubLanguage).map {
                .init(creditsPerCharacter: rate, dollarsPerSecond: options.lipSyncs($0) ? model.dollarsPerSecond : 0)
            })
    }

    /// One of them into step 3, in place of the passages there (Undo brings those back).
    func nanoEditSeveral(_ reel: NanoSeveral.Candidate) {
        nanoStopReelPlay()
        nano.severalShown = false
        nano.clearSelection()
        nanoEdit { $0.replace(with: reel.clips) }
        guard let design = nanoSeveralDesign else { return }
        nano.settings.setHeadline(reel.title, overlayDesign: design)
        nanoSettingsChanged()
        // Kept for this video like a title typed in the field.
        if !design.isEmpty, let key = nanoOverlayKey(videoID: nano.videoID) { OverlayWords.remember(nano.settings.overlayWords, for: key) }
        nanoSaveDraft()
        nanoTranslateTitle()
    }

    /// The overlay's example words when the recipe has a title; nil without one.
    private var nanoSeveralDesign: [String]? {
        if let key = nanoOverlayKey(videoID: nano.videoID) { return key.design }
        return nano.settings.bool("includeHeadline") ? [] : nil
    }

    /// One Generate for all: voices, reviews and keys are asked about once,
    /// then the reels are made one after another.
    func nanoGenerateSeveral(_ reels: [NanoSeveral.Candidate]) {
        guard let projectID = activeProjectID, let video = nano.video, !reels.isEmpty else { return }
        nanoStopReelPlay()
        nano.severalShown = false
        guard video.isPresent else { presentError(VideoRecord.notPresentReason); return }
        let languages = projectLanguages
        let options = nanoOptions(nano.settings, video: video, languages: languages)
        let requested = nanoSelectedLanguages(options, video: video), all = options.effectiveDubLanguages
        guard !requested.isEmpty else {
            presentNotice("Several Reels", "Every version is switched off. Tick at least one language in step 4.")
            return
        }
        let base = nano.settings, design = nanoSeveralDesign
        let synced = requested.contains { options.lipSyncs($0.dubLanguage) }
        generateCheckingTranscripts(panel: .nano, videos: [video], captions: options.addCaptions, dubLanguages: requested.compactMap(\.dubLanguage),
                                    lipSync: synced, recipeName: nanoRecipe?.name,
                                    passages: reels.flatMap(\.ranges),
                                    stillWanted: { [weak self] in self?.nano.videoID == video.id && self?.activeProjectID == projectID }) { [weak self] skipped in
            guard let self, self.activeProjectID == projectID else { return }
            let targets = UnreviewedTranscriptNotice.targets(requested: requested, allDubs: all, skipping: skipped)
            for reel in reels {
                var settings = base
                if let design { settings.setHeadline(reel.title, overlayDesign: design) }
                self.nanoEnqueue(NanoReelRequest(
                    projectID: projectID, video: video, clips: reel.clips, settings: settings, title: reel.title,
                    headline: settings.headline(overlayDesign: design ?? []), targets: targets, projectLanguages: languages,
                    addedLanguages: self.nano.addedLanguages[video.id] ?? [], lipSync: self.nano.lipSyncChoices[video.id] ?? [:],
                    roomSound: self.nano.roomSoundChoices[video.id], delivery: self.nano.deliveryChoices[video.id],
                    speed: self.nano.speedChoices[video.id]))
            }
        }
    }
}
