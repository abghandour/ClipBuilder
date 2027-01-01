import Foundation

/// The words a paid voice was bought for, kept with that voice. A team's Macs
/// share the voice; without its words the other Mac would have them
/// translated or toned again, differently, and pay for a second voice.
/// Inside the take's alignment, which syncs already: no column of its own.
nonisolated struct DubSharedWords: Codable, Sendable, Equatable {
    /// `DubLineEdits.key` without the video, whose number differs per Mac.
    var key: String
    var at: Date
    /// What the line says instead of the transcript's translation; nil when it says that.
    var edit: DubLineEdits.Edit?
    /// The words heard of a cut sentence, under `DubClipPhrases.key`.
    var phraseKey: String?
    var phrase: String?
    /// The words with their acting tags (`DubDelivery.spoken`).
    var spoken: String?

    /// "language|video|rest" to "language|rest", and back.
    static func withoutVideo(_ key: String) -> String? {
        let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        return parts.count == 3 ? parts[0] + "|" + parts[2] : nil
    }

    static func withVideo(_ key: String, _ videoID: Int64) -> String? {
        let parts = key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        return parts.count == 2 ? "\(parts[0])|\(videoID)|\(parts[1])" : nil
    }

    /// For a line about to be bought, from what this Mac remembers.
    static func of(_ line: DubLine, database: URL, now: Date = Date()) -> DubSharedWords? {
        guard let key = DubLineEdits.key(line), let bare = withoutVideo(key), let source = line.takeSource else { return nil }
        var words = DubSharedWords(key: bare, at: now, edit: DubLineEdits.load(DubLineEdits.file(database: database))[key])
        if words.edit == nil, let cut = line.cut, cut.isCut {
            let phraseKey = DubClipPhrases.key(cut, language: source.language)
            words.phrase = DubClipPhrases.load(DubClipPhrases.file(database: database))[phraseKey]
            words.phraseKey = words.phrase == nil ? nil : phraseKey
        }
        if line.delivery?.expressive == true, !DubDelivery.isPending(line) { words.spoken = line.delivery?.spoken }
        return words
    }

    /// Takes in what came with the voices of these videos. Words typed on
    /// this Mac always stay. Called before anything is translated or bought.
    @concurrent
    static func bringIn(videoIDs: Set<Int64>, database: Database) async {
        do {
            let path = database.path
            var edits: [String: DubLineEdits.Received] = [:], phrases: [String: String] = [:], spoken: DubDelivery.Stored = [:]
            for videoID in videoIDs.sorted() {
                for take in try await database.fetchDubTakes(videoID: videoID) {
                    guard let words = take.alignment?.words, let key = withVideo(words.key, videoID) else { continue }
                    if edits[key].map({ $0.at < words.at }) ?? true { edits[key] = .init(edit: words.edit, at: words.at) }
                    if let phraseKey = words.phraseKey, let phrase = words.phrase { phrases[phraseKey] = phrase }
                    if let said = words.spoken { spoken[DubDelivery.key(take.text, language: take.source.language)] = said }
                }
            }
            if !edits.isEmpty { try DubLineEdits.receive(edits, file: DubLineEdits.file(database: path)) }
            let phraseFile = DubClipPhrases.file(database: path), known = DubClipPhrases.load(phraseFile)
            let newPhrases = phrases.filter { known[$0.key] == nil }
            if !newPhrases.isEmpty { try DubClipPhrases.remember(newPhrases, file: phraseFile) }
            let spokenFile = DubDelivery.file(database: path), chosen = DubDelivery.load(spokenFile)
            let newSpoken = spoken.filter { chosen[$0.key] == nil }
            if !newSpoken.isEmpty { _ = try DubDelivery.save(newSpoken, file: spokenFile) }
        } catch {
            ErrorLog.record("Dub", "Could not read the team's dub words: \(error.localizedDescription)")
        }
    }
}
