import Foundation

/// Where a Generate held by the unreviewed-transcript warning came from:
/// that page shows the warning, and its generate panel the "Transcripts
/// reviewed" bar afterwards.
enum GeneratePanel: Hashable, Sendable {
    case sources, fullWizard, express, nano

}

/// A Generate held by the unreviewed-transcript warning
/// (docs/Talking-Head-Plan.md, 2d): the alert lists `entries`; Generate
/// Anyway runs `generate`; Review Transcripts… opens the transcript editor
/// on the first video with a language not reviewed.
struct UnreviewedTranscriptPrompt: Identifiable {
    let id = UUID()
    var panel: GeneratePanel
    /// The profile and project the Generate was asked in: project ids
    /// repeat across profiles, so both are checked before it runs.
    var profileGeneration: Int
    var projectID: Int64?
    /// The page's `generatePanelEpochs` value when asked: a page that went
    /// away since owns the closures, so the prompt is dropped.
    var panelEpoch: Int = 0
    var videos: [VideoRecord]
    var entries: [UnreviewedTranscriptNotice.Entry]
    /// A wizard run that dubs: the alert names one language with Review,
    /// Skip and Generate Anyway, and "Don't warn" does not apply. The run's
    /// dub languages before any skip; empty for every other run.
    var dubLanguages: [String] = []
    /// Dub languages Skip took out; `generate` renders without them.
    var skipped: Set<String> = []
    /// Reads the states again, after the transcript editor closes.
    var recheck: @MainActor () async -> [UnreviewedTranscriptNotice.Entry]
    /// Renders, leaving out the dub languages given.
    var generate: @MainActor (Set<String>) -> Void

    var isDubbing: Bool { !dubLanguages.isEmpty }

    /// Asked in the profile and project open now, on the page still shown.
    @MainActor func isCurrent(in store: AppStore) -> Bool {
        profileGeneration == store.profileGeneration && projectID == store.activeProjectID
            && panelEpoch == store.generatePanelEpoch(panel)
    }

    /// The dub languages still in the run.
    var remainingDubs: [String] { UnreviewedTranscriptNotice.remaining(dubLanguages, skipping: skipped) }

    /// What the dubbing alert says; nil for other runs or when all is reviewed.
    var dubPrompt: UnreviewedTranscriptNotice.DubPrompt? {
        guard isDubbing else { return nil }
        return UnreviewedTranscriptNotice.dubPrompt(entries, dubLanguages: remainingDubs)
    }

    /// The video the editor opens on and the languages it shows.
    var reviewTarget: (video: VideoRecord, languages: [String])? {
        if let dub = dubPrompt, let video = videos.first(where: { $0.id == dub.videoID }) {
            return (video, dub.code.isEmpty ? [] : [dub.code])
        }
        guard let entry = UnreviewedTranscriptNotice.firstUnreviewed(entries),
              let video = videos.first(where: { $0.id == entry.videoID }) else { return nil }
        return (video, UnreviewedTranscriptNotice.focusLanguages(entry.lines))
    }

    /// The same run without `code`'s dub.
    func skipping(_ code: String) -> UnreviewedTranscriptPrompt {
        var next = self
        next.skipped.insert(code)
        next.entries = UnreviewedTranscriptNotice.skipping(code, in: entries)
        return next
    }
}

/// People who must get a dub voice before a dubbing Generate goes on
/// (docs/Nano-Steps-Plan.md, point 3). The page that asked shows the
/// "Voices for the <Language> dub" sheet; Continue runs `proceed`.
struct DubVoicesPrompt: Identifiable {
    let id = UUID()
    var panel: GeneratePanel
    var profileGeneration: Int
    var projectID: Int64?
    var panelEpoch: Int = 0
    /// The video Clone from This Video… takes the speech from.
    var videoID: Int64?
    var speakers: [DubVoiceCheck.Speaker]
    /// Every dub language of the run.
    var languages: [String]
    /// The languages each voice must be offered in (`AppStore.dubVoiceCheckLanguages`).
    var checked: [String]
    var recipeName: String?
    /// The speakers are a reel's, not the whole video's.
    var inReel = false
    /// The button that closes the sheet: Continue goes on to the run held here.
    var confirm = "Continue"
    var proceed: @MainActor () -> Void

    /// Asked in the profile and project open now, on the page still shown.
    @MainActor func isCurrent(in store: AppStore) -> Bool {
        profileGeneration == store.profileGeneration && projectID == store.activeProjectID
            && panelEpoch == store.generatePanelEpoch(panel)
    }
}

/// A Generate that asks for lip sync on a Mac with no Sync Labs key. The
/// page that asked shows the alert; Generate Anyway runs `proceed`.
struct LipSyncKeyPrompt: Identifiable {
    let id = UUID()
    var panel: GeneratePanel
    var profileGeneration: Int
    var projectID: Int64?
    var panelEpoch: Int = 0
    var proceed: @MainActor () -> Void

    /// Asked in the profile and project open now, on the page still shown.
    @MainActor func isCurrent(in store: AppStore) -> Bool {
        profileGeneration == store.profileGeneration && projectID == store.activeProjectID
            && panelEpoch == store.generatePanelEpoch(panel)
    }
}

extension AppStore {
    /// How many times `panel`'s page went away (`dropGeneratePrompts`).
    func generatePanelEpoch(_ panel: GeneratePanel) -> Int { generatePanelEpochs[panel] ?? 0 }

    /// Stops the voice or review check that is reading, when it was asked
    /// from one of `panels` (any page when nil), so the next Generate or
    /// Continue is not ignored while an abandoned check finishes.
    func cancelGenerateCheck(panels: Set<GeneratePanel>? = nil) {
        // The key alert holds a run checked for what was open then.
        if let prompt = lipSyncKeyPrompt, panels?.contains(prompt.panel) ?? true { lipSyncKeyPrompt = nil }
        guard generateCheckID != nil else { return }
        if let panels, let panel = generateCheckPanel, !panels.contains(panel) { return }
        generateCheckTask?.cancel()
        generateCheckTask = nil
        generateCheckID = nil
        generateCheckPanel = nil
    }

    /// A Generate from `panel` is being checked or waits on the user's answer.
    func holdsGenerate(_ panel: GeneratePanel) -> Bool {
        (generateCheckID != nil && generateCheckPanel == panel) || lipSyncKeyPrompt?.panel == panel
            || dubVoicesPrompt?.panel == panel || unreviewedTranscriptPrompt?.panel == panel
    }

    /// Marks the check `check` finished, if it is still the one reading.
    private func endGenerateCheck(_ check: UUID) {
        guard generateCheckID == check else { return }
        generateCheckID = nil
        generateCheckPanel = nil
        generateCheckTask = nil
    }

    /// The profile's switch and the open project's "Don't warn for this project".
    var warnsUnreviewedTranscripts: Bool {
        editingDefaults.warnsUnreviewedTranscripts && skipUnreviewedTranscriptWarning != true
    }

    /// Runs `generate` now, or holds it behind the unreviewed-transcript
    /// warning when a language whose words reach the reel is not reviewed:
    /// the spoken language when `captions` is on or any dub is made, and
    /// each dub's translation. With the warning off, `generate` runs at
    /// once (synchronously); otherwise the states are read off the main
    /// actor first. Every Generate of the wizard pages, Nano and Sources'
    /// Make Talking Head goes through here, for the main part and each
    /// language in the split button's menu.
    func generateCheckingTranscripts(panel: GeneratePanel, videos: [VideoRecord], captions: Bool,
                                     dubLanguages: [String], lipSync: Bool = false,
                                     generate: @escaping @MainActor () -> Void) {
        generateCheckingTranscripts(panel: panel, videos: videos, captions: captions, dubLanguages: dubLanguages, lipSync: lipSync,
                                    generateSkipping: { _ in generate() })
    }

    /// As above; `generateSkipping` gets the dub languages the user chose to
    /// skip in the dubbing alert (empty when none). A Generate that
    /// dubs first asks when `lipSync` is on and this Mac has no key for it,
    /// then checks every speaker has a dub voice, then always asks while a
    /// counted language is unreviewed, whatever "Don't warn" says.
    /// `passages`: the source times the reel plays (one video); only who
    /// speaks there needs a voice.
    func generateCheckingTranscripts(panel: GeneratePanel, videos: [VideoRecord], captions: Bool,
                                     dubLanguages: [String], lipSync: Bool = false, recipeName: String? = nil,
                                     passages: [ClosedRange<Double>]? = nil,
                                     stillWanted: (@MainActor () -> Bool)? = nil,
                                     generateSkipping: @escaping @MainActor (Set<String>) -> Void) {
        // A second click while the first one's check is reading does nothing:
        // it would make the reel twice.
        guard generateCheckID == nil else { return }
        var seen = Set<Int64>()
        let videos = videos.filter { seen.insert($0.id).inserted }
        let dubs = LanguageTarget.cleaned(dubLanguages)
        // Every Generate that dubs, the wizards' and Sources' Make Talking
        // Head alike, checks voices and always asks for reviews before any
        // paid voice or lip sync (docs/Nano-Steps-Plan.md, points 3 and 5).
        guard !dubs.isEmpty else {
            checkTranscriptReviews(panel: panel, videos: videos, captions: captions, dubLanguages: dubs,
                                   dubbing: false, stillWanted: stillWanted, generate: generateSkipping)
            return
        }
        let checkVoices: @MainActor () -> Void = { [weak self] in
            self?.checkDubVoices(panel: panel, videos: videos, dubLanguages: dubs, recipeName: recipeName,
                                 passages: passages, stillWanted: stillWanted) { [weak self] in
                // Left meanwhile (another step): no review prompt for it.
                guard stillWanted?() ?? true else { return }
                self?.checkTranscriptReviews(panel: panel, videos: videos, captions: captions, dubLanguages: dubs,
                                             dubbing: true, stillWanted: stillWanted, generate: generateSkipping)
            }
        }
        // First: a dub that would come out without lip sync is not worth its voices.
        if lipSync {
            checkLipSyncKey(panel: panel, stillWanted: stillWanted, then: checkVoices)
        } else {
            checkVoices()
        }
    }

    /// `stillWanted` is asked once the states are read: false (the user
    /// moved on meanwhile) neither prompts nor generates.
    private func checkTranscriptReviews(panel: GeneratePanel, videos: [VideoRecord], captions: Bool,
                                        dubLanguages: [String], dubbing: Bool,
                                        stillWanted: (@MainActor () -> Bool)? = nil,
                                        generate: @escaping @MainActor (Set<String>) -> Void) {
        guard dubbing || warnsUnreviewedTranscripts, !videos.isEmpty, captions || !dubLanguages.isEmpty else {
            generate([])
            return
        }
        let generation = profileGeneration
        let projectID = activeProjectID
        let epoch = generatePanelEpoch(panel)
        let check = UUID()
        generateCheckID = check
        generateCheckPanel = panel
        generateCheckTask = Task {
            let entries = await unreviewedTranscriptEntries(videos: videos, captions: captions, dubLanguages: dubLanguages)
            endGenerateCheck(check)
            // Cancelled, or the page, project or profile went away meanwhile.
            guard !Task.isCancelled, generation == profileGeneration, projectID == activeProjectID,
                  epoch == generatePanelEpoch(panel), stillWanted?() ?? true else { return }
            guard UnreviewedTranscriptNotice.shouldWarn(entries, enabled: dubbing || warnsUnreviewedTranscripts) else {
                generate([])
                return
            }
            reviewedGenerateOffer = nil
            unreviewedTranscriptPrompt = UnreviewedTranscriptPrompt(
                panel: panel, profileGeneration: generation, projectID: projectID, panelEpoch: epoch,
                videos: videos, entries: entries,
                dubLanguages: dubbing ? dubLanguages : [],
                recheck: { [weak self] in
                    await self?.unreviewedTranscriptEntries(videos: videos, captions: captions,
                                                            dubLanguages: dubLanguages) ?? []
                },
                generate: generate)
        }
    }

    /// Drops the held Generates, voices sheets and "Transcripts reviewed"
    /// bars of these panels (their page went away).
    func dropGeneratePrompts(_ panels: Set<GeneratePanel>) {
        // Checks, rechecks and re-asks still running for these pages end with them.
        for panel in panels { generatePanelEpochs[panel, default: 0] &+= 1 }
        cancelGenerateCheck(panels: panels)
        if let prompt = unreviewedTranscriptPrompt, panels.contains(prompt.panel) { unreviewedTranscriptPrompt = nil }
        if let offer = reviewedGenerateOffer, panels.contains(offer.panel) { reviewedGenerateOffer = nil }
        if let prompt = dubVoicesPrompt, panels.contains(prompt.panel) { dubVoicesPrompt = nil }
        if let prompt = lipSyncKeyPrompt, panels.contains(prompt.panel) { lipSyncKeyPrompt = nil }
    }

    /// The dubbing alert's Skip: the run goes on without `code`, asking again
    /// for the next language not reviewed, if any.
    func skipDubLanguage(_ code: String, in prompt: UnreviewedTranscriptPrompt) {
        let next = prompt.skipping(code)
        if next.dubPrompt == nil {
            unreviewedTranscriptPrompt = nil
            next.generate(next.skipped)
        } else {
            // The alert closes and opens again on the next language, once
            // its dismissal has run (it clears the prompt on the way out).
            unreviewedTranscriptPrompt = nil
            let generation = profileGeneration
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                guard generation == self.profileGeneration, next.isCurrent(in: self),
                      self.unreviewedTranscriptPrompt == nil else { return }
                self.unreviewedTranscriptPrompt = next
            }
        }
    }

    /// Each video's counted languages with their review state; one read
    /// on the Database actor for every video.
    func unreviewedTranscriptEntries(videos: [VideoRecord], captions: Bool,
                                     dubLanguages: [String]) async -> [UnreviewedTranscriptNotice.Entry] {
        let states = await transcriptReviewState(videos: videos.map(\.id), languages: dubLanguages)
        return videos.map { video in
            UnreviewedTranscriptNotice.Entry(
                videoID: video.id, name: video.filename,
                lines: UnreviewedTranscriptNotice.lines(states: states[video.id] ?? [:], captions: captions,
                                                        dubLanguages: dubLanguages))
        }
    }

    // MARK: Lip sync before a dub

    /// Runs `then` once this Mac has a Sync Labs key; otherwise holds it
    /// behind the alert. A keychain that could not be read is not "no key":
    /// the run goes on and the reel says what happened. `keyState` is read
    /// off the main actor.
    func checkLipSyncKey(panel: GeneratePanel, stillWanted: (@MainActor () -> Bool)? = nil,
                         keyState: @escaping @Sendable () -> Bool? = { LipSyncService.keyState },
                         then: @escaping @MainActor () -> Void) {
        guard generateCheckID == nil else { return }
        let generation = profileGeneration
        let projectID = activeProjectID
        let epoch = generatePanelEpoch(panel)
        let check = UUID()
        generateCheckID = check
        generateCheckPanel = panel
        generateCheckTask = Task {
            let state = await Task.detached { keyState() }.value
            endGenerateCheck(check)
            guard !Task.isCancelled, generation == profileGeneration, projectID == activeProjectID,
                  epoch == generatePanelEpoch(panel), stillWanted?() ?? true else { return }
            guard state == false else { then(); return }
            lipSyncKeyPrompt = LipSyncKeyPrompt(panel: panel, profileGeneration: generation, projectID: projectID,
                                                panelEpoch: epoch, proceed: {
                guard stillWanted?() ?? true else { return }
                then()
            })
        }
    }

    /// The alert's Generate Anyway. The next check may show an alert of its
    /// own, so it waits for this one to close, held as a check: another
    /// Generate meanwhile does nothing, and leaving the page ends it.
    func proceedWithoutLipSyncKey(_ prompt: LipSyncKeyPrompt) {
        lipSyncKeyPrompt = nil
        guard generateCheckID == nil else { return }
        let check = UUID()
        generateCheckID = check
        generateCheckPanel = prompt.panel
        generateCheckTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            endGenerateCheck(check)
            guard !Task.isCancelled, prompt.isCurrent(in: self) else { return }
            prompt.proceed()
        }
    }

    // MARK: Voices before a dub

    /// The languages a person's one voice must be offered in. ElevenLabs
    /// voices speak every language; a Mac or Siri voice speaks one, so only
    /// the first dub language is checked and the dub picks a stock voice
    /// for the others, as it always has.
    func dubVoiceCheckLanguages(_ languages: [String]) -> [String] {
        let cleaned = LanguageTarget.cleaned(languages)
        return dubEngine == .elevenLabs ? cleaned : Array(cleaned.prefix(1))
    }

    /// The voices the profile's dub engine offers in each language.
    func dubVoiceLists(_ languages: [String]) async -> [String: [DubSynthesizer.Voice]] {
        let speech = DubPreparation.Speech.forEngine(dubEngine)
        var lists: [String: [DubSynthesizer.Voice]] = [:]
        for language in languages {
            lists[language] = await speech.voices(language).filter { !DubSynthesizer.Voice.isNovelty($0.identifier) }
        }
        return lists
    }

    /// Everyone the dub will hear in the videos, as the dub names them
    /// (`DubVoiceCheck.heard`): a line's own speaker, else the speaker map's
    /// (unnamed voices take the roster's people or "speaker-N"), else
    /// "unknown". A Talking Head video, never speaker-mapped, is its one
    /// unknown speaker.
    /// `passages`: only those heard in these source times (a reel's).
    func dubSpeakers(videos: [VideoRecord], passages: [ClosedRange<Double>]? = nil) async -> [DubVoiceCheck.Speaker] {
        guard let database else { return [] }
        let generation = profileGeneration
        var heard: [DubVoiceCheck.Heard] = []
        var rosterNames: [String: String] = [:]
        for video in videos {
            let read = await speakerTurns(videoID: video.id)
            let rows = (try? await database.fetchTranscripts(videoID: video.id)) ?? []
            guard generation == profileGeneration else { return [] }
            for person in read.roster where !person.key.isEmpty && rosterNames[person.key] == nil {
                rosterNames[person.key] = person.name
            }
            heard = DubVoiceCheck.merging(heard, DubVoiceCheck.heard(
                rows: rows, turns: DubPlanning.namingTurns(read.turns, roster: read.roster), within: passages))
        }
        return heard.map { item in
            let name = people.first { $0.key == item.key }?.displayName
                ?? rosterNames[item.key].flatMap { $0.isEmpty ? nil : $0 }
                ?? DubPlanning.speakerLabel(item.key)
            return DubVoiceCheck.Speaker(key: item.key, name: name, aloneSeconds: item.aloneSeconds)
        }
    }

    /// Runs `then` once every speaker in `videos` has a dub voice usable in
    /// the run's languages; otherwise holds it behind the voices sheet.
    /// `stillWanted` is asked once the check has read everything: false
    /// (the user moved on meanwhile) drops the Generate.
    func checkDubVoices(panel: GeneratePanel, videos: [VideoRecord], dubLanguages: [String], recipeName: String? = nil,
                        passages: [ClosedRange<Double>]? = nil, stillWanted: (@MainActor () -> Bool)? = nil,
                        then: @escaping @MainActor () -> Void) {
        let dubs = LanguageTarget.cleaned(dubLanguages)
        guard !dubs.isEmpty, !videos.isEmpty else { then(); return }
        let generation = profileGeneration
        let projectID = activeProjectID
        let checked = dubVoiceCheckLanguages(dubs)
        let epoch = generatePanelEpoch(panel)
        let check = UUID()
        generateCheckID = check
        generateCheckPanel = panel
        generateCheckTask = Task {
            let speakers = await dubSpeakers(videos: videos, passages: passages)
            let lists = await dubVoiceLists(checked)
            endGenerateCheck(check)
            guard !Task.isCancelled, generation == profileGeneration, projectID == activeProjectID,
                  epoch == generatePanelEpoch(panel), stillWanted?() ?? true else { return }
            let gaps = DubVoiceCheck.gaps(speakers: speakers.map(\.key), voices: editingDefaults.dubVoices ?? [:],
                                          available: lists.mapValues { Set($0.map(\.identifier)) })
            guard DubVoiceCheck.needsVoices(gaps) else { then(); return }
            dubVoicesPrompt = DubVoicesPrompt(panel: panel, profileGeneration: generation, projectID: projectID,
                                              panelEpoch: epoch,
                                              videoID: videos.first?.id,
                                              speakers: speakers, languages: dubs, checked: checked,
                                              recipeName: recipeName, inReel: passages != nil, proceed: then)
        }
    }
}
