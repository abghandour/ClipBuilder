import Foundation

/// The launch pass that deletes translations into a set's own spoken
/// language (SameLanguageTranslations), with their review stamps. Plain
/// DELETEs, as `deleteTranscriptionSets` does: the sync delete triggers
/// queue a tombstone per row on a team library, so a teammate's Mac drops
/// them too and does not push them back.
extension Database {
    /// One removed language of one transcript set.
    struct RemovedSameLanguageTranslation: Sendable, Equatable {
        var videoID: Int64
        var filename: String
        var transcriptionKey: String?
        var language: String
        var spoken: String
        var rows: Int
        var reviews: Int
    }

    /// Finds every (set, translation language) pair, and every review stamp
    /// of a translation, whose language is the set's spoken one, and deletes
    /// them in one transaction. The finding query is one cheap read when
    /// there is nothing to remove.
    @discardableResult
    func removeSameLanguageTranslations() throws -> [RemovedSameLanguageTranslation] {
        struct Pair: Hashable { var videoID: Int64; var key: String?; var language: String }
        // A set's spoken language is its first original row's, as
        // `spokenLanguage(videoID:transcriptionKey:)` and `fetchTranscripts` read it.
        let spokenSQL = """
            (SELECT o.language FROM transcripts o WHERE o.video_id = g.video_id AND o.transcription_key IS g.transcription_key
                AND o.is_translation = 0 ORDER BY o.start_time, o.id LIMIT 1)
            """
        var spokenByPair: [Pair: String] = [:]
        for row in try connection.query("""
            SELECT g.video_id, g.transcription_key, g.language, \(spokenSQL) AS spoken
            FROM (SELECT DISTINCT video_id, transcription_key, language FROM transcripts WHERE is_translation = 1) g
            UNION
            SELECT g.video_id, g.transcription_key, g.language, \(spokenSQL) AS spoken
            FROM (SELECT DISTINCT video_id, NULLIF(transcription_key, '') AS transcription_key, language
                  FROM transcript_reviews WHERE is_translation = 1) g
            """) {
            guard let videoID = row["video_id"]?.intValue, let language = row["language"]?.stringValue,
                  let spoken = row["spoken"]?.stringValue,
                  SameLanguageTranslations.isSame(language, spoken: spoken) else { continue }
            spokenByPair[Pair(videoID: videoID, key: row["transcription_key"]?.stringValue, language: language)] = spoken
        }
        guard !spokenByPair.isEmpty else { return [] }
        var removed: [RemovedSameLanguageTranslation] = []
        try connection.transaction {
            for (pair, spoken) in spokenByPair.sorted(by: { ($0.key.videoID, $0.key.language) < ($1.key.videoID, $1.key.language) }) {
                let key = pair.key.map(SQLValue.text) ?? .null
                let rows = try connection.query("""
                    SELECT COUNT(*) AS count FROM transcripts
                    WHERE video_id = ? AND transcription_key IS ? AND is_translation = 1 AND language = ?
                    """, [.integer(pair.videoID), key, .text(pair.language)]).first?["count"]?.intValue ?? 0
                try connection.execute("""
                    DELETE FROM transcripts WHERE video_id = ? AND transcription_key IS ? AND is_translation = 1 AND language = ?
                    """, [.integer(pair.videoID), key, .text(pair.language)])
                // Reviews store a NULL set as ''.
                let reviewKey = SQLValue.text(pair.key ?? "")
                let reviews = try connection.query("""
                    SELECT COUNT(*) AS count FROM transcript_reviews
                    WHERE video_id = ? AND transcription_key = ? AND is_translation = 1 AND language = ?
                    """, [.integer(pair.videoID), reviewKey, .text(pair.language)]).first?["count"]?.intValue ?? 0
                try connection.execute("""
                    DELETE FROM transcript_reviews WHERE video_id = ? AND transcription_key = ? AND is_translation = 1 AND language = ?
                    """, [.integer(pair.videoID), reviewKey, .text(pair.language)])
                let filename = try connection.query("SELECT filename FROM videos WHERE id = ?", [.integer(pair.videoID)])
                    .first?["filename"]?.stringValue ?? "video \(pair.videoID)"
                removed.append(.init(videoID: pair.videoID, filename: filename, transcriptionKey: pair.key,
                                     language: pair.language, spoken: spoken, rows: Int(rows), reviews: Int(reviews)))
            }
        }
        return removed
    }

    /// One video's dub takes recorded in its own spoken language.
    struct RemovedSameLanguageDubTakes: Sendable, Equatable {
        var videoID: Int64
        var filename: String
        var language: String
        var spoken: String
        /// Takes deleted (rows; their audio goes unless another row names it).
        var takes: Int
        /// Takes left because a saved timeline still plays them.
        var keptReferenced: Int
        var speakerOverrides: Int
        var filesRemoved: Int
    }

    /// Deletes dub takes, and the dub review's speaker overrides, whose
    /// language is the spoken language of the transcript set they were cut
    /// from (else the video's own language): a pt-BR take of a pt video.
    /// Plain DELETEs, so the sync triggers send tombstones and a teammate's
    /// Mac drops its copy and audio as it applies them.
    ///
    /// A take still named by a saved timeline (`timelines` or the Builder's
    /// before-run copy, by take id) or in `keepingTakeIDs` (the Builder's
    /// open and autosaved document) is left and counted: re-rendering that
    /// timeline would otherwise have to synthesize it again, which costs
    /// money. An audio file is removed only when no dub take row is left
    /// naming it, judged from the database here, never from app memory.
    @discardableResult
    func removeSameLanguageDubTakes(keepingTakeIDs: Set<String> = []) throws -> [RemovedSameLanguageDubTakes] {
        struct Pair: Hashable { var videoID: Int64; var key: String; var language: String }
        let spokenSQL = """
            COALESCE((SELECT o.language FROM transcripts o WHERE o.video_id = g.video_id AND o.transcription_key IS g.transcription_key
                          AND o.is_translation = 0 ORDER BY o.start_time, o.id LIMIT 1),
                     (SELECT v.language FROM videos v WHERE v.id = g.video_id))
            """
        var spokenByPair: [Pair: String] = [:]
        for row in try connection.query("""
            SELECT g.video_id, g.transcription_key, g.language, \(spokenSQL) AS spoken
            FROM (SELECT DISTINCT video_id, transcription_key, language FROM dub_takes
                  UNION SELECT DISTINCT video_id, transcription_key, language FROM dub_speaker_overrides) g
            """) {
            guard let videoID = row["video_id"]?.intValue, let key = row["transcription_key"]?.stringValue,
                  let language = row["language"]?.stringValue, let spoken = row["spoken"]?.stringValue,
                  SameLanguageTranslations.isSame(language, spoken: spoken) else { continue }
            spokenByPair[Pair(videoID: videoID, key: key, language: language)] = spoken
        }
        guard !spokenByPair.isEmpty else { return [] }
        // Every saved document that could still play a take, read once.
        let documents = try connection.query("SELECT document_json FROM timelines").compactMap { $0["document_json"]?.stringValue }
            + connection.query("SELECT document_json FROM timeline_wizard_before").compactMap { $0["document_json"]?.stringValue }
        func referenced(_ id: String) -> Bool {
            keepingTakeIDs.contains(id) || documents.contains { $0.contains("\"\(id)\"") }
        }
        struct Tally { var spoken = ""; var language = ""; var takes = 0; var kept = 0; var overrides = 0; var files: [String] = [] }
        var tallies: [Int64: [String: Tally]] = [:]
        var candidateFiles: Set<String> = []
        try connection.transaction {
            for (pair, spoken) in spokenByPair {
                var tally = tallies[pair.videoID]?[pair.language] ?? Tally(spoken: spoken, language: pair.language)
                let binds: [SQLValue] = [.integer(pair.videoID), .text(pair.key), .text(pair.language)]
                let keptBefore = tally.kept
                for take in try connection.query("""
                    SELECT id, audio_file FROM dub_takes WHERE video_id = ? AND transcription_key = ? AND language = ?
                    """, binds) {
                    guard let id = take["id"]?.stringValue else { continue }
                    if referenced(id) { tally.kept += 1; continue }
                    try connection.execute("DELETE FROM dub_takes WHERE id = ?", [.text(id)])
                    tally.takes += 1
                    if let file = take["audio_file"]?.stringValue, !file.isEmpty {
                        candidateFiles.insert(file)
                        tally.files.append(file)
                    }
                }
                // A kept take keeps the speaker its review chose.
                guard tally.kept == keptBefore else {
                    tallies[pair.videoID, default: [:]][pair.language] = tally
                    continue
                }
                tally.overrides += Int(try connection.query("""
                    SELECT COUNT(*) AS count FROM dub_speaker_overrides WHERE video_id = ? AND transcription_key = ? AND language = ?
                    """, binds).first?["count"]?.intValue ?? 0)
                try connection.execute("""
                    DELETE FROM dub_speaker_overrides WHERE video_id = ? AND transcription_key = ? AND language = ?
                    """, binds)
                tallies[pair.videoID, default: [:]][pair.language] = tally
            }
        }
        // Only files no row names any more (a shared leaf stays).
        let stillNamed = Set(try connection.query("SELECT DISTINCT audio_file FROM dub_takes").compactMap { $0["audio_file"]?.stringValue })
        let removable = candidateFiles.subtracting(stillNamed)
        try deleteDubTakeAudioFiles(Array(removable))
        var result: [RemovedSameLanguageDubTakes] = []
        for (videoID, languages) in tallies.sorted(by: { $0.key < $1.key }) {
            let filename = try connection.query("SELECT filename FROM videos WHERE id = ?", [.integer(videoID)])
                .first?["filename"]?.stringValue ?? "video \(videoID)"
            for (_, tally) in languages.sorted(by: { $0.key < $1.key })
                where tally.takes + tally.kept + tally.overrides > 0 {
                result.append(.init(videoID: videoID, filename: filename, language: tally.language, spoken: tally.spoken,
                                    takes: tally.takes, keptReferenced: tally.kept, speakerOverrides: tally.overrides,
                                    filesRemoved: Set(tally.files).intersection(removable).count))
            }
        }
        return result
    }
}
