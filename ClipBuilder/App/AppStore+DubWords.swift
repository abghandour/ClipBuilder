import Foundation

/// The profile's Dub Words and Nano's Translate Again (docs/Better-Dubs-Plan.md, part 2).
extension AppStore {
    /// The languages the Dub Words window has a column for: those the project
    /// dubs into, the open reel's and those already in the list.
    func dubWordLanguages(_ words: [DubWord]) -> [String] {
        var codes = projectLanguages.dub
        if let video = nano.video { codes += nanoLanguageTabs(video).compactMap { $0 } }
        codes += words.flatMap { $0.says.keys }.sorted()
        // One column per language, whatever its region.
        var known: Set<String> = []
        let found = codes.map { ProjectLanguageResolver.languageCode($0) }.filter { !$0.isEmpty && known.insert($0).inserted }
        return found.isEmpty ? ["en"] : found
    }

    /// The Dub Words a passage says, for its card.
    func dubWordsUsed(_ lines: [NanoDubWords.Line], language: String, video: VideoRecord) -> [String] {
        guard let words = activeProfile.dubWords, !words.isEmpty else { return [] }
        let original = lines.map(\.original).joined(separator: "\n"), said = DubWord.plain(lines.map(\.text).joined(separator: "\n"))
        return DubWord.used(words, in: original, spoken: runSpokenLanguages(videos: [video]).first, language: language)
            .compactMap { $0.said(in: language) }.filter { said.contains(DubWord.plain($0).trimmingCharacters(in: .whitespaces)) }
    }

    func saveDubWords(_ words: [DubWord]) {
        let words = DubWord.cleaned(words)
        // An emptied list is an edit the team gets; nil is a list never made.
        activeProfile.dubWords = words.isEmpty && activeProfile.teamID == nil ? nil : words
        saveActiveProfile()
    }

    /// Asks the AI which words of a video a translator would get wrong. A
    /// background job; its review adds the ones the user keeps.
    func suggestDubWords(_ video: VideoRecord, languages: [String]) {
        guard let database, !languages.isEmpty else { return }
        let known = activeProfile.dubWords ?? [], ai = ai
        jobs.start(.dubWords, title: "Dub Words — \(video.filename)", project: activeProject, profileGeneration: profileGeneration,
                   subjectID: "dub-words-\(video.id)") { log in
            let rows = try await database.fetchTranscripts(videoID: video.id).filter { !$0.isTranslation }.sorted { $0.startTime < $1.startTime }
            // A long recording repeats its terms: enough of it is read.
            let text = String(rows.map(\.text).joined(separator: "\n").prefix(40_000)), spoken = rows.first?.language
            let targets = languages.filter { ProjectLanguageResolver.languageCode($0) != spoken.map(ProjectLanguageResolver.languageCode) }
            guard !text.isEmpty else { throw AppJobEmptyResult(message: "\(video.filename) has no transcript to read") }
            guard !targets.isEmpty else { throw AppJobEmptyResult(message: "\(video.filename) is already spoken in that language") }
            let reply = try await ai.call(prompt: DubWord.suggestPrompt(text, spoken: spoken, languages: targets, known: known),
                                          task: .translate, timeout: 180, maximumAttempts: 2, log: log)
            guard let found = DubWord.suggestions(reply.text, transcript: text, spoken: spoken, languages: targets, known: known) else {
                throw AIError.unusableResponse("the reply held no list of words")
            }
            guard !found.isEmpty else { throw AppJobEmptyResult(message: "No new words found in \(video.filename)") }
            return .dubWords(found)
        }
    }

    // MARK: Translate Again

    /// Translates the open dub's passages again, asking first when some of
    /// their words were already paid for. `passage`: only that one.
    func nanoAskTranslateAgain(passage: UUID? = nil) {
        guard let video = nano.video, let language = nano.language, let database, nanoSaveWords(), !nanoIsChecking(language) else { return }
        let clips = nano.reading(language).clips.filter { passage == nil || $0.id == passage }, edits = nano.lineEdits, generation = profileGeneration
        let settings = settings.ai.elevenLabs ?? ElevenLabsSettings(), engine = dubEngine
        Task {
            let read = try? await NanoPassageCheck.passages(clips, video: video, language: language, edits: edits, database: database)
            guard generation == profileGeneration, nano.videoID == video.id, nano.language == language else { return }
            let lines = (read ?? []).flatMap(\.lines).filter { DubPassages.wants($0, again: true) }
            let paid = lines.filter(\.paid)
            guard !paid.isEmpty else { nanoCheckPassages(translateAgain: true, passage: passage); return }
            let characters = paid.reduce(0) { $0 + $1.now.count }
            nano.translateAgain = NanoTranslateAgain(language: language, passage: passage, lines: lines.count, paid: paid.count,
                credits: engine == .elevenLabs ? Int((Double(characters) * ElevenLabsDubUsage.likelyCreditsPerCharacter(settings.model)).rounded(.up)) : nil)
        }
    }
}

/// What Translate Again would cost, before it runs.
nonisolated struct NanoTranslateAgain: Equatable, Sendable {
    var language: String
    /// The only passage asked about; nil for all of them.
    var passage: UUID?
    var lines: Int
    var paid: Int
    /// For new voices, as long as today's; nil when the voices are free.
    var credits: Int?

    var message: String {
        let what = paid == lines ? (paid == 1 ? "This line is" : "These \(paid) lines are") : "\(paid) of these \(lines) lines \(paid == 1 ? "is" : "are")"
        let cost = credits.map { "new voices (about \($0.formatted()) credits) and new lip sync" } ?? "new lip sync"
        return "\(what) already paid for. Lines whose words change need \(cost) when you generate. "
            + "Words you typed stay, and the voices you have are kept in case you go back."
    }
}
