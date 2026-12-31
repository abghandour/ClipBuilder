import Foundation

/// The dub words of Nano's step 3: edited by hand, shortened or lengthened to fit
/// (`NanoDubWords`, `DubLineEdits`).
extension AppStore {
    /// Opens a passage's words for editing. Words typed on another card are saved first.
    func nanoEditWords(_ passage: UUID, language: String, lines: [NanoDubWords.Line]) {
        guard let database, nanoSaveWords() else { return }
        nanoSelect(passage)
        nano.wordsDraft = NanoWordsDraft(passage: passage, language: language, file: DubLineEdits.file(database: database.path), lines: lines)
    }

    /// Saves the open words; false when they could not be, and they stay open.
    @discardableResult
    func nanoSaveWords() -> Bool {
        guard let error = nano.flushWords() else { return true }
        presentError("The words could not be saved: \(error.localizedDescription)")
        return false
    }

    /// The words the lines had before the user or a fit changed them: the
    /// AI's, or the transcript's translation where there are none, or when
    /// `transcript` asks for it.
    func nanoForgetWords(_ lines: [NanoDubWords.Line], passage: UUID, transcript: Bool = false) {
        // What is being typed on this card goes too; another card's is saved.
        if nano.wordsDraft?.passage == passage, nano.wordsDraft?.language == nano.language { nano.wordsDraft = nil }
        guard nanoSaveWords() else { return }
        nanoSaveLineEdits(Dictionary(lines.compactMap { line -> (String, DubLineEdits.Edit?)? in
            // Back from the transcript's: it has no edit of its own now.
            guard var edit = line.edit ?? (transcript ? nil : line.kept.map {
                DubLineEdits.Edit(text: $0, base: DubTakeCutter.normalized(line.base), translated: $0)
            }) else { return nil }
            guard transcript || edit.translated != nil else { return (line.id, nil) }
            edit.text = edit.translated ?? edit.text
            edit.shortened = nil
            edit.lengthened = nil
            edit.usesTranscript = transcript ? true : nil
            return (line.id, edit)
        }, uniquingKeysWith: { first, _ in first }))
    }

    @discardableResult
    func nanoSaveLineEdits(_ changes: [String: DubLineEdits.Edit?]) -> Bool {
        guard let database else { return false }
        guard !changes.isEmpty else { return true }
        do {
            nano.lineEdits = try DubLineEdits.save(changes, file: DubLineEdits.file(database: database.path))
            return true
        } catch {
            presentError("The words could not be saved: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Shorten and Lengthen to Fit

    private func nanoShortenJobID(_ videoID: Int64, _ language: String, _ passage: UUID) -> String {
        "nano-shorten-\(videoID)-\(language)-\(passage)"
    }

    func nanoIsShortening(_ passage: UUID, language: String) -> Bool {
        guard let id = nano.videoID else { return false }
        return jobs.latest(.passageCheck, subjectID: nanoShortenJobID(id, language, passage))?.status == .running
    }

    /// Asks the AI for shorter words for the lines that do not fit, or fuller
    /// ones for those over before the speaker is (`longer`). Nothing is bought; the result shows on the card, to edit or take back.
    func nanoFitWords(_ passage: UUID, language: String, lines: [NanoDubWords.Line], longer: Bool) {
        let long = longer ? NanoDubWords.tooShort(lines) : NanoDubWords.tooLong(lines)
        guard let video = nano.video, database != nil, !long.isEmpty, !nanoIsShortening(passage, language: language) else { return }
        let generation = profileGeneration, ai = ai
        let before = nano.lineEdits
        let problem = NanoModel.shortenKey(passage, language: language)
        nano.shortenProblems[problem] = nil
        jobs.start(.passageCheck, title: "\(longer ? "Lengthen" : "Shorten") \(DubLanguageChoices.languageName(language)) words — \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: nanoShortenJobID(video.id, language, passage), reportsFailure: false) { [weak self] log in
            do {
                let whole = lines.map(\.text).joined(separator: " ")
                let reply = try await ai.call(prompt: longer ? NanoDubWords.lengthenPrompt(long, passage: whole, language: language)
                                                  : NanoDubWords.shortenPrompt(long, passage: whole, language: language),
                                              task: .translate, timeout: 120, maximumAttempts: 2, log: log)
                guard let texts = longer ? NanoDubWords.lengthened(reply.text, lines: long)
                    : NanoDubWords.shortened(reply.text, lines: long) else {
                    throw AIError.unusableResponse("the AI found no \(longer ? "fuller" : "shorter") way to say it")
                }
                guard let self, generation == self.profileGeneration else { return nil }
                // Words typed meanwhile are newer.
                let changes: [String: DubLineEdits.Edit?] = Dictionary(long.compactMap { line in
                    guard let text = texts[line.id], self.nano.lineEdits[line.id] == before[line.id] else { return nil }
                    return (line.id, DubLineEdits.Edit(text: text, base: DubTakeCutter.normalized(line.base),
                                                      shortened: longer ? nil : true, lengthened: longer ? true : nil,
                                                      translated: line.translated))
                }, uniquingKeysWith: { first, _ in first })
                self.nanoSaveLineEdits(changes)
                log("\(longer ? "Lengthened" : "Shortened") \(changes.count) line\(changes.count == 1 ? "" : "s")")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let self, generation == self.profileGeneration, self.nano.videoID == video.id {
                    self.nano.shortenProblems[problem] = "Could not \(longer ? "lengthen" : "shorten"): \(error.userMessage)"
                }
                throw error
            }
            return nil
        }
    }
}
