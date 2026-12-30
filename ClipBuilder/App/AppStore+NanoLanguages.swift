import Foundation

/// Nano's languages (docs/Nano-Languages-Plan.md): which ones a reel is made
/// in, each dub's own passages, and whether they make sense.
extension AppStore {
    // MARK: Step 2's list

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
        nano.addedLanguages[video.id]?.removeAll { LanguageTarget.sameCode($0, code) }
        nanoCloseMissingLanguage(video)
        nanoSaveDraft()
    }

    /// Who has no voice yet in each dub language: nothing for a language
    /// whose voices are ready, nil for one whose voices could not be read.
    func nanoVoiceGaps(_ video: VideoRecord, languages: [String]) async -> [String: [String]?] {
        let speakers = await dubSpeakers(videos: [video])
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

    /// Every passage of the languages switched on that needs a look.
    func nanoLanguageWarnings(_ video: VideoRecord) -> [(language: String?, warnings: [(number: Int, text: String)])] {
        var result: [(language: String?, warnings: [(number: Int, text: String)])] = []
        for target in nanoSelectedLanguages(nanoOptions(nano.settings, video: video), video: video) {
            let found = nano.reading(target.dubLanguage).warnings(notes: nano.passageNotes, isDub: target.isDub)
            if !found.isEmpty { result.append((language: target.dubLanguage, warnings: found)) }
        }
        return result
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
    /// never asked about twice. `again` asks about all of them.
    func nanoCheckPassages(again: Bool = false) {
        guard let video = nano.video, nano.contentVideoID == video.id, let database, let key = nano.draftKey, nanoSaveWords() else { return }
        let language = nano.language, code = NanoModel.languageKey(language)
        let entries = again ? nano.reading(language).entries.filter { $0.passage.state != .leftOut && !$0.words.isEmpty } : nanoUnchecked(language)
        guard !entries.isEmpty, !nanoIsChecking(language) else { return }
        nano.checkProblems[code] = nil
        nano.checkingPassages[code] = Set(entries.map(\.id))
        let name = nanoLanguageName(language, video: video)
        let original = runSpokenLanguages(videos: [video]).first
        let meaning = NanoPassageCheck.meaningLanguage
        let generation = profileGeneration
        let ai = ai
        let edits = nano.lineEdits
        jobs.start(.passageCheck, title: "Check \(name) passages — \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: nanoCheckJobID(video.id, language), reportsFailure: false) { [weak self] log in
            do {
                let clips = entries.map(\.passage.clip)
                var spoken: [UUID: String] = [:]
                var rows: [TranscriptRow] = []
                if let language {
                    spoken = try await NanoPassageCheck.spoken(clips, video: video, language: language, edits: edits, ai: ai, database: database, log: log)
                    // Lines translated just now are part of what was checked.
                    rows = try await database.fetchTranscripts(videoID: video.id)
                    // They go under the transcript's lines and into the keys,
                    // whatever the AI answers below. Compared by their words: a
                    // stand-in line is replaced by its translation in place.
                    func words(_ rows: [TranscriptRow]) -> [String] {
                        rows.filter { $0.isTranslation && $0.language == language }.map { "\($0.startTime) \($0.text)" }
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
                                              task: .translate, timeout: 120, maximumAttempts: 2, log: log)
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
