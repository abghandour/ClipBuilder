import Foundation

/// Step 4: a dub's voices made, heard and corrected before any lip sync is
/// paid (docs/Better-Dubs-Plan.md, part 4; `NanoVoices`).
extension AppStore {
    /// What a listing was read for: another one is another list.
    struct NanoVoicesKey: Equatable {
        var generation: Int
        var videoID: Int64
        var language: String
        var clips: [NanoClip]
        var stamp: UUID
        var edits: DubLineEdits.Stored
        var voices: [String: String]
        var engine: DubVoiceEngine
        var elevenLabs: ElevenLabsSettings
        var delivery: DubDelivery.Asked
        var revision: Int
    }

    func nanoVoicesKey(_ language: String, video: VideoRecord) -> NanoVoicesKey? {
        guard nano.contentVideoID == video.id else { return nil }
        let clips = nano.reading(language).clips.filter(\.isPlayable)
        guard !clips.isEmpty else { return nil }
        return NanoVoicesKey(generation: profileGeneration, videoID: video.id, language: language, clips: clips, stamp: nano.content.stamp,
                             edits: nano.lineEdits, voices: editingDefaults.dubVoices ?? [:], engine: dubEngine,
                             elevenLabs: settings.ai.elevenLabs ?? ElevenLabsSettings(), delivery: nanoAskedDelivery(video),
                             revision: nano.voicesRevision)
    }

    /// The dub's lines, known to be as it is now; nil until read.
    func nanoVoices(_ language: String?, video: VideoRecord) -> NanoVoices.Listing? {
        guard let language, let known = nano.voices[language], known.key == nanoVoicesKey(language, video: video) else { return nil }
        return known.listing
    }

    /// The same, or the lines of a moment ago while the same passages are read again.
    func nanoShownVoices(_ language: String, video: VideoRecord) -> NanoVoices.Listing? {
        guard let known = nano.voices[language], let key = nanoVoicesKey(language, video: video),
              known.key.generation == key.generation, known.key.videoID == key.videoID, known.key.clips == key.clips else { return nil }
        return known.listing
    }

    private func nanoDubSettings(_ key: NanoVoicesKey) -> DubSettings {
        DubSettings(language: key.language, voices: key.voices, engine: key.engine == .mac ? nil : key.engine,
                    context: key.delivery.context ? true : nil, expressive: key.delivery.expressive ? true : nil)
    }

    func nanoReadVoices(_ keys: [NanoVoicesKey]) async {
        guard let database, let video = nano.video else { return }
        for key in keys where nano.voices[key.language]?.key != key && key.videoID == video.id {
            let source = NanoVoices.Source(clips: key.clips, video: video, language: key.language, rows: nano.content.rows, edits: key.edits,
                                           settings: nanoDubSettings(key), elevenLabs: key.elevenLabs)
            do {
                let listing = try await NanoVoices.read(source, speech: .forEngine(key.engine), database: database)
                guard !Task.isCancelled, key.generation == profileGeneration else { return }
                nano.voices[key.language] = (key, listing)
            } catch {
                guard !Task.isCancelled, key.generation == profileGeneration else { return }
                ErrorLog.record("Nano: could not read the dub's lines", error.localizedDescription)
            }
        }
    }

    // MARK: Making them

    private func nanoVoicesJobID(_ videoID: Int64, _ language: String) -> String { "nano-voices-\(videoID)-\(language)" }

    func nanoVoicesJob(_ language: String, video: VideoRecord) -> AppJob? {
        jobs.latest(.dubVoices, subjectID: nanoVoicesJobID(video.id, language))
    }

    /// Make Voices. Who has no voice yet, and transcripts nobody reviewed,
    /// are asked about first, as before every paid dub.
    func nanoMakeVoices(_ language: String, video: VideoRecord) {
        guard nanoSaveWords(), nanoContentIsRead(video, title: "Make Voices") else { return }
        let stillWanted: @MainActor () -> Bool = { [weak self] in
            self?.nano.step == .preview && self?.nano.videoID == video.id && self?.nano.watchingID == nil
        }
        let passages = nanoPassages([.dub(language)])
        guard dubEngine == .elevenLabs else {
            checkDubVoices(panel: .nano, videos: [video], dubLanguages: [language], passages: passages, stillWanted: stillWanted) { [weak self] in
                self?.nanoStartVoices(language, video: video)
            }
            return
        }
        generateCheckingTranscripts(panel: .nano, videos: [video], captions: false, dubLanguages: [language], passages: passages,
                                    stillWanted: stillWanted) { [weak self] skipped in
            if skipped.isEmpty { self?.nanoStartVoices(language, video: video) }
        }
    }

    private func nanoStartVoices(_ language: String, video: VideoRecord) {
        guard let database, let key = nanoVoicesKey(language, video: video) else { return }
        let ai = ai, generation = profileGeneration, id = nanoVoicesJobID(video.id, language)
        let first = NanoModel.VoicesRun(document: NanoDubWords.document(key.clips, path: video.path), settings: nanoDubSettings(key),
                                        words: activeProfile.dubWords ?? [])
        // The running job read its words already: it goes over them once more.
        if nanoVoicesJob(language, video: video)?.status == .running, let running = nano.voicesTokens[id] {
            nano.voicesAgain[running] = first
            return
        }
        // A stopped job may still be ending: what it clears is its own.
        let token = UUID()
        nano.voicesTokens[id] = token
        jobs.start(.dubVoices, title: "\(DubLanguageChoices.languageName(language)) voices — \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: id, reportsFailure: false,
                   cleanup: { [weak self] in
            // What was made before a Stop or an error is paid and stays.
            guard let self, generation == self.profileGeneration else { return }
            self.nano.voicesAgain[token] = nil
            if self.nano.voicesTokens[id] == token { self.nano.voicesTokens[id] = nil }
            self.nanoReadDubsAgain(videoID: video.id)
        }) { [weak self] log in
            var next: NanoModel.VoicesRun? = first
            while let run = next {
                _ = try await DubPreparation.prepare(document: run.document, scenes: [], settings: run.settings, database: database, ai: ai,
                                                     words: run.words, speech: .forEngine(run.settings.engine), log: log)
                try Task.checkCancellation()
                guard let self, generation == self.profileGeneration else { break }
                next = self.nano.voicesAgain.removeValue(forKey: token)
            }
            return nil
        }
    }

    /// After a dub was prepared, here or by Generate: the words it had
    /// translated and the voices it had made.
    func nanoReadDubsAgain(videoID: Int64) {
        guard let database else { return }
        let generation = profileGeneration
        nano.lineEdits = DubLineEdits.load(DubLineEdits.file(database: database.path))
        nanoVoicesChanged()
        // Lines translated on the way go into the open transcript too.
        Task {
            guard let rows = try? await database.fetchTranscripts(videoID: videoID), generation == profileGeneration,
                  nano.contentVideoID == videoID else { return }
            func words(_ rows: [TranscriptRow]) -> [String] { rows.filter(\.isTranslation).map { "\($0.language) \($0.startTime) \($0.text)" } }
            if words(rows) != words(nano.content.rows) { nano.contentRevision += 1 }
        }
    }

    private func nanoVoicesChanged() {
        nano.voicesRevision += 1
        nano.madeRevision += 1
    }

    // MARK: One line

    private func nanoSayAgainJobID(_ line: NanoVoices.Line, _ language: String) -> String { "nano-say-\(language)-\(line.id)" }

    func nanoIsSayingAgain(_ line: NanoVoices.Line, language: String) -> Bool {
        jobs.latest(.dubVoices, subjectID: nanoSayAgainJobID(line, language))?.status == .running
    }

    func nanoSayAgainProblem(_ line: NanoVoices.Line, language: String) -> String? {
        guard case .failed(let message)? = jobs.latest(.dubVoices, subjectID: nanoSayAgainJobID(line, language))?.status else { return nil }
        return message
    }

    /// Buys the line's words once more. The voice it has is kept.
    func nanoSayAgain(_ line: NanoVoices.Line, language: String) {
        guard let database, let voice = line.voice, ElevenLabsVoices.isElevenLabs(voice.voice) else { return }
        let generation = profileGeneration
        jobs.start(.dubVoices, title: "Say again: \(line.text.prefix(40))", project: activeProject, profileGeneration: generation,
                   subjectID: nanoSayAgainJobID(line, language), reportsFailure: false, cleanup: { [weak self] in
            if let self, generation == self.profileGeneration { self.nanoVoicesChanged() }
        }) { log in
            try await ElevenLabsDubUsage.withLogging(enabled: true, log: log) {
                _ = try await DubTakeStore.shared.audio(for: voice, database: database, again: true)
            }
            return nil
        }
    }

    /// Another of the voices this line was already said with.
    func nanoUseVoice(_ take: DubTake) {
        guard let database else { return }
        let generation = profileGeneration
        Task {
            do { try await DubTakeStore.shared.use(take, database: database) }
            catch { if generation == profileGeneration { presentError("The voice could not be changed: \(error.localizedDescription)") } }
            if generation == profileGeneration { nanoVoicesChanged() }
        }
    }

    /// Words still open on another line are saved, and said, first.
    func nanoEditLine(_ line: NanoVoices.Line, language: String, video: VideoRecord) {
        guard let database, let words = line.words, nanoSaveLine(language, video: video) else { return }
        nano.wordsDraft = NanoWordsDraft(passage: line.passage, language: language, file: DubLineEdits.file(database: database.path), lines: [words], lineID: line.id)
    }

    /// Saves the words typed on a line of step 4. The Mac's voices say them
    /// right away; a paid voice waits for its button.
    @discardableResult
    func nanoSaveLine(_ language: String, video: VideoRecord) -> Bool {
        let hadVoices = nanoShownVoices(language, video: video)?.isReady == true || nanoVoicesJob(language, video: video)?.status == .running
        let hasNewWords = nano.wordsDraft.map { $0.language == language && $0.isComplete && !$0.changes.isEmpty } ?? false
        guard nanoSaveWords() else { return false }
        if hasNewWords, hadVoices, dubEngine != .elevenLabs { nanoStartVoices(language, video: video) }
        return true
    }
}
