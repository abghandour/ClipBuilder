import Foundation

/// Nano's languages (docs/Nano-Languages-Plan.md): which ones a reel is made
/// in, each dub's own passages, and whether they make sense.
extension AppStore {
    // MARK: Step 3's list

    func nanoLanguageRows(_ video: VideoRecord) -> [NanoLanguagePick.Row] {
        let options = nanoOptions(nano.settings, video: video, added: [])
        return NanoLanguagePick.rows(recipe: nanoDubLanguages(options, video: video), followsProject: nanoDubsFollowProject,
                                     added: options.muteSource ? [] : nano.addedLanguages[video.id] ?? [],
                                     offered: options.muteSource ? [] : LanguageTarget.cleaned(projectLanguages.dub),
                                     spoken: runSpokenLanguages(videos: [video]),
                                     skipped: nano.skippedLanguages[video.id] ?? [])
    }

    /// A row's switch. One the recipe does not make is added to the reel.
    func nanoSwitchLanguage(_ row: NanoLanguagePick.Row, video: VideoRecord) {
        if row.source == .offered, let code = row.target.dubLanguage { nanoAddLanguage(code, video: video) }
        else { nanoToggleLanguage(row.target, video: video) }
    }

    func nanoAddLanguage(_ code: String, video: VideoRecord) {
        guard nano.draftKey?.videoID == video.id else { return }
        let target = LanguageTarget.dub(code)
        if let row = nanoLanguageRows(video).first(where: { $0.id == NanoLanguagePick.key(target) }), row.source != .offered {
            if !row.isOn { nanoToggleLanguage(row.target, video: video) }
            return
        }
        nano.addedLanguages[video.id, default: []].append(code)
        nanoSaveDraft()
        // Switched off once, then added again: on.
        if nano.skippedLanguages[video.id]?.contains(NanoLanguagePick.key(target)) == true { nanoToggleLanguage(target, video: video) }
    }

    func nanoRemoveAddedLanguage(_ code: String, video: VideoRecord) {
        guard nano.draftKey?.videoID == video.id else { return }
        // The last language stays.
        guard NanoLanguagePick.canSwitch(.dub(code), in: nanoLanguageRows(video)) else { return }
        nano.addedLanguages[video.id]?.removeAll { LanguageTarget.sameCode($0, code) }
        nanoCloseMissingLanguage(video)
        nanoSaveDraft()
    }

    /// Step 4's lip sync switch: for one dub of this reel; the recipe stays as it is.
    func nanoSetLipSync(_ on: Bool, language: String, video: VideoRecord) {
        guard nano.draftKey?.videoID == video.id else { return }
        let key = NanoLanguagePick.key(.dub(language))
        // As the recipe has it: nothing to remember, so a changed recipe is followed.
        let recipe = nanoOptions(nano.settings, video: video, lipSync: [:]).lipSyncs(language)
        nano.lipSyncChoices[video.id, default: [:]][key] = on == recipe ? nil : on
        nanoSaveDraft()
    }

    /// Whether the room is heard under this reel's dubs.
    func nanoKeepsRoom(_ video: VideoRecord) -> Bool {
        nano.roomSoundChoices[video.id] ?? (nano.settings.bool("dubRoomSound"))
    }

    /// Step 4's room sound switch: for every dub of this reel; the recipe stays as it is.
    func nanoSetRoomSound(_ on: Bool, video: VideoRecord) {
        guard nano.draftKey?.videoID == video.id else { return }
        nano.roomSoundChoices[video.id] = on == nano.settings.bool("dubRoomSound") ? nil : on
        nanoSaveDraft()
    }

    /// The switches for how this reel's dubs are said, the recipe's where it has no own.
    func nanoDelivery(_ video: VideoRecord) -> (context: Bool, expressive: Bool) {
        let own = nano.deliveryChoices[video.id]
        return (own?.context ?? nano.settings.bool("dubContext"), own?.expressive ?? nano.settings.bool("dubExpressive"))
    }

    /// The same, as they count with the voices chosen now.
    func nanoAskedDelivery(_ video: VideoRecord) -> DubDelivery.Asked {
        let said = nanoDelivery(video)
        return .init(context: said.context, expressive: said.expressive, engine: dubEngine, model: elevenLabsModel)
    }

    /// Step 4's Delivery menu: for every dub of this reel; the recipe stays as it is.
    func nanoSetDelivery(context: Bool? = nil, expressive: Bool? = nil, video: VideoRecord) {
        guard nano.draftKey?.videoID == video.id else { return }
        var own = nano.deliveryChoices[video.id] ?? DubDeliveryChoice()
        if let context { own.context = context == nano.settings.bool("dubContext") ? nil : context }
        if let expressive { own.expressive = expressive == nano.settings.bool("dubExpressive") ? nil : expressive }
        nano.deliveryChoices[video.id] = own.isEmpty ? nil : own
        nanoSaveDraft()
    }

    /// How fast this reel plays, the recipe's where it has no own; nil is normal.
    func nanoSpeed(_ video: VideoRecord) -> Double? {
        ReelSpeed.valid(nano.speedChoices[video.id] ?? nano.settings.fields["reelSpeed"]?.number)
    }

    /// Step 4's Speed menu: for every version of this reel; the recipe stays as it is.
    func nanoSetSpeed(_ speed: Double?, video: VideoRecord) {
        guard nano.draftKey?.videoID == video.id else { return }
        let recipe = ReelSpeed.valid(nano.settings.fields["reelSpeed"]?.number)
        nano.speedChoices[video.id] = speed == recipe ? nil : speed ?? 1
        nanoSaveDraft()
    }

    /// How fast each part of a version plays, as its voices are known now;
    /// empty at normal speed.
    func nanoSpeedPieces(_ language: String?, video: VideoRecord) -> [ReelSpeed.Piece] {
        guard let speed = nanoSpeed(video) else { return [] }
        let clips = nano.reading(language).clips
        var cuts: [Double] = [], length = 0.0
        for clip in clips { length += clip.duration; cuts.append(length) }
        return ReelSpeed.pieces(duration: length, speed: speed,
                                lines: language.flatMap { nanoShownVoices($0, video: video) }?.heard ?? [], cuts: cuts)
    }

    /// A version's tick in step 4. One already made is ticked to make it once more.
    func nanoTick(_ target: LanguageTarget, video: VideoRecord, made: Bool) {
        guard made else { nanoToggleLanguage(target, video: video); return }
        if nano.makeAgain.remove(target) == nil { nano.makeAgain.insert(target) }
    }

    /// Who has no voice yet in each dub language: nothing for a language
    /// whose voices are ready, nil for one whose voices could not be read.
    /// `passages`: who speaks in the reel; nil counts the whole video.
    func nanoVoiceGaps(_ video: VideoRecord, languages: [String], passages: [ClosedRange<Double>]?) async -> [String: [String]?] {
        let speakers = await dubSpeakers(videos: [video], passages: passages)
        let chosen = Set(dubVoiceCheckLanguages(languages))
        let lists = await dubVoiceLists(languages)
        return Dictionary(uniqueKeysWithValues: languages.map { language in
            let list = lists[language] ?? []
            guard !list.isEmpty else { return (language, nil) }
            // Mac voices are given out by themselves in every language after the first.
            guard chosen.contains(language) else { return (language, []) }
            let gaps = DubVoiceCheck.gaps(speakers: speakers.map(\.key), voices: editingDefaults.dubVoices ?? [:],
                                          available: [language: Set(list.map(\.identifier))])
            return (language, speakers.filter { gaps[$0.key] != nil }.map(\.name))
        })
    }

    /// The source times these versions play; nil with no passages yet or the
    /// transcript unread, when nobody can say. Empty when these versions left
    /// every passage out: no one is heard, not the whole video.
    func nanoPassages(_ targets: [LanguageTarget]) -> [ClosedRange<Double>]? {
        // A dub's passages run to the end of their sentences, which only the
        // words can say.
        guard let videoID = nano.videoID, nano.contentVideoID == videoID, !nano.draft.clips.isEmpty else { return nil }
        return targets.flatMap { nano.reading($0.dubLanguage).clips.map(\.range) }
    }

    /// Choose… in step 3 and Change… in step 4: the voices sheet for every dub of this reel.
    func nanoChooseVoices(_ video: VideoRecord) {
        let picked = nanoSelectedLanguages(nanoOptions(nano.settings, video: video), video: video).filter(\.isDub)
        let dubs = picked.compactMap(\.dubLanguage)
        guard !dubs.isEmpty, dubVoicesPrompt == nil else { return }
        let step = nano.step
        let generation = profileGeneration, projectID = activeProjectID, epoch = generatePanelEpoch(.nano)
        // Nobody to list in a reel without passages: the video's people then.
        let passages = nanoPassages(picked).flatMap { $0.isEmpty ? nil : $0 }
        Task {
            // A popover it was asked from closes first.
            async let pause: Void? = try? Task.sleep(for: .milliseconds(300))
            let speakers = await dubSpeakers(videos: [video], passages: passages)
            _ = await pause
            guard generation == profileGeneration, projectID == activeProjectID, epoch == generatePanelEpoch(.nano),
                  nano.videoID == video.id, nano.step == step, dubVoicesPrompt == nil else { return }
            dubVoicesPrompt = DubVoicesPrompt(panel: .nano, profileGeneration: generation, projectID: projectID, panelEpoch: epoch,
                                              videoID: video.id, speakers: speakers, languages: dubs,
                                              checked: dubVoiceCheckLanguages(dubs), recipeName: nil,
                                              inReel: passages != nil, confirm: "Done", proceed: {})
        }
    }

    // MARK: The open language

    /// The tabs of step 3: the original, then every dub switched on.
    /// Just the original means no tabs.
    func nanoLanguageTabs(_ video: VideoRecord) -> [String?] {
        [nil] + nanoSelectedLanguages(nanoOptions(nano.settings, video: video), video: video).compactMap(\.dubLanguage)
    }

    func nanoOpenLanguage(_ language: String?) {
        guard nano.language != language, nanoSaveWords() else { return }
        let selected = nano.selectedClipID
        nanoStopReelPlay()
        nano.clearSelection()
        nano.language = language
        nano.roughCutShown = false
        nano.selectedLineID = nil
        // The same passage stays selected, with this language's ends.
        if let selected, nano.shownClips.contains(where: { $0.id == selected }) { nano.selectedClipID = selected }
    }

    /// The open language went out of the reel: back to the original. Step 4
    /// shows only what will be made, so there the first one switched on.
    func nanoCloseMissingLanguage(_ video: VideoRecord) {
        // Its words cannot stay open: they are saved, or the reason is told.
        if let draft = nano.wordsDraft, !nanoLanguageTabs(video).contains(where: { $0 == draft.language }), !nanoSaveWords() { nano.wordsDraft = nil }
        if nano.step == .preview {
            let picked = nanoSelectedLanguages(nanoOptions(nano.settings, video: video), video: video)
            if !picked.contains(where: { $0.dubLanguage == nano.language }), let first = picked.first {
                nanoOpenLanguage(first.dubLanguage)
                return
            }
        }
        if let language = nano.language, !nanoLanguageTabs(video).contains(where: { $0 == language }) { nanoOpenLanguage(nil) }
    }

    /// "Portuguese", for the original's tab.
    func nanoLanguageName(_ language: String?, video: VideoRecord) -> String {
        (language ?? runSpokenLanguages(videos: [video]).first).map(DubLanguageChoices.languageName) ?? "Original"
    }

    // MARK: A dub's passages

    /// New ends for a passage, in the open language only.
    func nanoTrim(_ id: UUID, to range: ClosedRange<Double>) {
        guard let language = nano.language else { nanoEdit { $0.trim(id, to: range) }; return }
        guard range.upperBound > range.lowerBound, let original = nano.draft.clips.first(where: { $0.id == id }) else { return }
        nanoEdit { $0.setEdit(.custom(range, of: original), for: id, language: NanoModel.languageKey(language)) }
    }

    /// The passage words dragged over in a dub's tab stand for: the selected
    /// one, else the one they overlap most.
    func nanoPassage(for range: ClosedRange<Double>) -> NanoClip? {
        func overlap(_ clip: NanoClip) -> Double { min(clip.end, range.upperBound) - max(clip.start, range.lowerBound) }
        return nano.shownClips.filter { overlap($0) > 0 }.max { overlap($0) < overlap($1) }
    }

    /// The words dragged over become that passage's, in the open dub.
    func nanoUseWords(_ range: ClosedRange<Double>) {
        guard nano.language != nil, let clip = nanoPassage(for: range) else { return }
        nanoTrim(clip.id, to: TranscriptQATrim.clamped(range, limits: nano.limits))
        nano.wordRange = nil
        nano.selectedClipID = clip.id
    }

    enum NanoPassageChoice { case matchOriginal, suggested, leaveOut, putBack, keepMine }

    func nanoChoose(_ choice: NanoPassageChoice, passage id: UUID) {
        guard let language = nano.language, let original = nano.draft.clips.first(where: { $0.id == id }),
              let shown = nano.reading(language).entries.first(where: { $0.id == id })?.passage else { return }
        let edit: NanoPassageEdit?
        switch choice {
        case .matchOriginal: edit = NanoPassageEdit.choice(.original, of: original)
        case .leaveOut: edit = NanoPassageEdit.choice(.leftOut, of: original)
        case .suggested, .putBack: edit = nil
        case .keepMine: edit = NanoPassageEdit.custom(shown.clip.range, of: original)
        }
        // A version always has something to play.
        if choice == .leaveOut, nano.shownClips.count < 2 { return }
        nanoEdit { $0.setEdit(edit, for: id, language: NanoModel.languageKey(language)) }
    }

    /// Step 4's Fix: that language's passage in step 3.
    func nanoFix(_ language: String?, number: Int) {
        guard nanoGo(.transcript) else { return }
        nanoOpenLanguage(language)
        if let clip = nano.draft.clips[safe: number - 1] { nanoSelect(clip.id) }
    }

    // MARK: Does it make sense

    private func nanoCheckJobID(_ videoID: Int64, _ language: String?) -> String { "nano-check-\(videoID)-\(NanoModel.languageKey(language))" }

    func nanoIsChecking(_ language: String?) -> Bool {
        guard let id = nano.videoID else { return false }
        return jobs.latest(.passageCheck, subjectID: nanoCheckJobID(id, language))?.status == .running
    }

    /// The passages of the open language nobody has checked as they are now.
    func nanoUnchecked(_ language: String?) -> [NanoLanguageReading.Entry] {
        nano.reading(language).entries.filter { $0.passage.state != .leftOut && !$0.words.isEmpty && nano.passageNotes[$0.key] == nil }
    }

    /// Asks the AI about the open language's unchecked passages, as one
    /// background job; the answers are remembered, so the same passages are
    /// never asked about twice. `again` asks about all of them. A dub's lines
    /// are translated first (`DubPassages`); `translateAgain` also those that
    /// have words. `passage`: only that one.
    func nanoCheckPassages(again: Bool = false, translateAgain: Bool = false, passage: UUID? = nil) {
        guard let video = nano.video, nano.contentVideoID == video.id, let database, let key = nano.draftKey, nanoSaveWords() else { return }
        let language = nano.language, code = NanoModel.languageKey(language)
        let entries = (again || translateAgain ? nano.reading(language).entries.filter { $0.passage.state != .leftOut && !$0.words.isEmpty }
                       : nanoUnchecked(language)).filter { passage == nil || $0.id == passage }
        guard !entries.isEmpty, !nanoIsChecking(language) else { return }
        nano.checkProblems[code] = nil
        nano.translateProblems[code] = nil
        nano.checkingPassages[code] = Set(entries.map(\.id))
        nano.translatingPassages[code] = language == nil ? [] : Set(entries.map(\.id))
        let remark = passage == nil ? nil : entries.first.flatMap { nano.passageNotes[$0.key]?.remark }
        let name = nanoLanguageName(language, video: video)
        let original = runSpokenLanguages(videos: [video]).first
        let meaning = NanoPassageCheck.meaningLanguage
        let generation = profileGeneration
        let ai = ai
        let before = nano.lineEdits, dubWords = activeProfile.dubWords ?? []
        jobs.start(.passageCheck, title: "\(translateAgain ? "Translate" : "Check") \(name) passages — \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: nanoCheckJobID(video.id, language), reportsFailure: false) { [weak self] log in
            do {
                let clips = entries.map(\.passage.clip)
                var spoken: [UUID: String] = [:]
                var rows: [TranscriptRow] = []
                var edits = before
                if let language {
                    let said = try await NanoPassageCheck.spoken(clips, video: video, language: language, edits: before, words: dubWords,
                                                                 translateAgain: translateAgain, remark: remark, ai: ai,
                                                                 database: database, log: log)
                    spoken = said.texts
                    edits = said.edits
                    if let self, generation == self.profileGeneration {
                        // Read anew: words typed on a card meanwhile are in the file too.
                        self.nano.lineEdits = DubLineEdits.load(DubLineEdits.file(database: database.path))
                        if self.nano.videoID == video.id { self.nano.translateProblems[code] = said.problem }
                    }
                    // Lines translated just now are part of what was checked.
                    rows = try await database.fetchTranscripts(videoID: video.id)
                    if let self, generation == self.profileGeneration { self.nano.translatingPassages[code] = [] }
                    // They go under the transcript's lines and into the keys,
                    // whatever the AI answers below. Compared by their words: a
                    // stand-in line is replaced by its translation in place.
                    func words(_ rows: [TranscriptRow]) -> [String] {
                        rows.translations(into: language).map { "\($0.startTime) \($0.text)" }
                    }
                    if let self, generation == self.profileGeneration, self.nano.draftKey == key,
                       words(rows) != words(self.nano.content.rows) { self.nano.contentRevision += 1 }
                }
                let items = entries.map { entry in
                    NanoPassageCheck.Item(
                        key: language == nil ? entry.key : NanoPassageCheck.key(entry.passage.clip.range, language: language, meaning: meaning,
                                                                                 original: entry.words, rows: rows, edits: edits),
                        range: entry.passage.clip.range, original: entry.words,
                        spoken: language == nil ? entry.words : spoken[entry.id] ?? "")
                }.filter { !$0.spoken.isEmpty }
                guard !items.isEmpty else { throw AIError.unusableResponse("there is no \(name) speech in these passages") }
                let reply = try await ai.call(prompt: NanoPassageCheck.prompt(items, language: language, original: original, meaning: meaning),
                                              task: language == nil ? .translate : .dubTranslation, timeout: 120, maximumAttempts: 2, thinkingBudget: 0, log: log)
                let same = (language ?? original).map { SameLanguageTranslations.isSame(meaning, spoken: $0) } ?? false
                guard let notes = NanoPassageCheck.parse(reply.text, items: items, sameLanguage: same) else {
                    throw AIError.unusableResponse("the reply did not cover every passage")
                }
                let file = NanoPassageCheck.file(database: database.path)
                await Task.detached { try? NanoPassageCheck.remember(notes, file: file) }.value
                guard let self, generation == self.profileGeneration else { return nil }
                self.nano.passageNotes.merge(notes) { $1 }
                log("\(notes.values.count(where: \.makesSense)) of \(notes.count) make sense")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let self, generation == self.profileGeneration, self.nano.videoID == video.id {
                    self.nano.checkProblems[code] = error.userMessage
                }
                throw error
            }
            return nil
        }
    }
}
