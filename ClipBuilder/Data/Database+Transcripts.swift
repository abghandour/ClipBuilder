import Foundation

extension Database {
    // MARK: - Transcripts

    /// The SQL counterpart of ActiveLayers.resolveTranscription, shared by bulk readers.
    static func resolvedTranscriptionKeySQL(videoID: String) -> String {
        """
        COALESCE((SELECT v.active_transcription_key FROM videos v WHERE v.id = \(videoID)
            AND v.active_transcription_key IS NOT NULL
            AND EXISTS (SELECT 1 FROM transcripts pinned WHERE pinned.video_id = v.id
                AND pinned.transcription_key = v.active_transcription_key)),
            -- The newest row's key is the newest set's key (same order as grouping by
            -- MAX(created_at)); one seek on the `transcripts_set` index per row instead
            -- of regrouping the video's whole transcript for every row.
            (SELECT chosen.transcription_key FROM transcripts chosen WHERE chosen.video_id = \(videoID)
                ORDER BY chosen.transcription_created_at DESC, chosen.transcription_key DESC LIMIT 1))
        """
    }

    static let activeTranscriptPredicate = "transcription_key IS (\(resolvedTranscriptionKeySQL(videoID: "transcripts.video_id")))"

    /// Derived rows with no recorded set (older clients, legacy rows) have unknown
    /// provenance, not wrong provenance: they stay visible until recomputed.
    static func activeDerivedPredicate(table: String) -> String {
        "(\(table).transcription_key IS NULL OR \(table).transcription_key IS (\(resolvedTranscriptionKeySQL(videoID: "\(table).video_id"))))"
    }

    func fetchTranscriptCounts() throws -> [Int64: Int] {
        let rows = try connection.query("""
            SELECT video_id, COUNT(*) AS count FROM transcripts
            WHERE \(Self.activeTranscriptPredicate)
            GROUP BY video_id
            """)
        return Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            guard let videoID = row["video_id"]?.intValue, let count = row["count"]?.intValue else { return nil }
            return (videoID, Int(count))
        })
    }

    /// Language and spoken seconds of each video's active original rows.
    func fetchTranscriptFacts() throws -> [Int64: TranscriptFact] {
        let rows = try connection.query("""
            SELECT video_id, MIN(language) AS language, MIN(transcription_key) AS set_key,
                   SUM(MAX(0, end_time - start_time)) AS spoken FROM transcripts
            WHERE \(Self.activeTranscriptPredicate) AND is_translation = 0
            GROUP BY video_id
            """)
        return Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            guard let videoID = row["video_id"]?.intValue else { return nil }
            return (videoID, TranscriptFact(language: row["language"]?.stringValue ?? "",
                                            spokenSeconds: row["spoken"]?.doubleValue ?? 0,
                                            transcriptionKey: row["set_key"]?.stringValue ?? ""))
        })
    }

    func latestTranscription(videoID: Int64) throws -> (key: String?, createdAt: String?) {
        let row = try connection.query("""
            SELECT transcription_key, transcription_created_at FROM transcripts WHERE video_id = ?
            ORDER BY transcription_created_at DESC, transcription_key DESC LIMIT 1
            """, [.integer(videoID)]).first
        return (row?["transcription_key"]?.stringValue, row?["transcription_created_at"]?.stringValue)
    }

    func activeTranscription(videoID: Int64) throws -> ActiveLayers.TranscriptionResolution {
        let pin = try connection.query("SELECT active_transcription_key FROM videos WHERE id = ?", [.integer(videoID)])
            .first?["active_transcription_key"]?.stringValue
        return ActiveLayers.resolveTranscription(pinnedKey: pin, sets: try transcriptionSetRows(videoID: videoID))
    }

    /// Changing the set also changes which Express transcript picks show:
    /// picks nobody stamped stay with the set that was active until now.
    func setActiveTranscriptionKey(videoID: Int64, key: String?) throws {
        try connection.transaction {
            if let current = try activeTranscription(videoID: videoID).key { try claimTranscriptPicks(videoID: videoID, key: current) }
            try connection.execute("UPDATE videos SET active_transcription_key = ? WHERE id = ?",
                                   [key.map(SQLValue.text) ?? .null, .integer(videoID)])
        }
    }

    /// An analysis pass just built on set `key`: make it the active set, so a
    /// pin on an older set does not keep showing that transcript (and the
    /// podcast layout stored for `key` is not hidden as another set's). The
    /// pin is cleared when `key` is the newest set, else moved to `key`.
    func activateUsedTranscription(videoID: Int64, key: String) throws {
        guard try activeTranscription(videoID: videoID).key != key else { return }
        let newest = ActiveLayers.resolveTranscription(pinnedKey: nil, sets: try transcriptionSetRows(videoID: videoID)).key
        try setActiveTranscriptionKey(videoID: videoID, key: newest == key ? nil : key)
    }

    /// Express: use `key` for the video and bring what was chosen on it.
    /// The analysis batch built from that set (its Q&A sections and their
    /// kept marks) becomes the active one when there is one. Returns the
    /// key that was active before.
    func switchTranscriptionSet(videoID: Int64, key: String) throws -> String? {
        // Transactions do not nest: the pin (with its claim) commits first.
        let previous = try activeTranscription(videoID: videoID).key
        try setActiveTranscriptionKey(videoID: videoID, key: key)
        let runs = try fetchAnalysisRuns().filter { $0.videoID == videoID }
        if let runKey = TranscriptSetSwitch.runKey(for: key, runs: runs.map { ($0.id, $0.runKey, $0.requestJSON, $0.settingsJSON, $0.createdAt) },
                                                  activeRunID: try activeAnalysisRun(videoID: videoID).run?.id) {
            try setActiveRunKey(videoID: videoID, runKey: runKey)
        }
        return previous
    }

    /// Deletes one transcript set of a video, or every set with a nil
    /// `key` (which also takes rows from before sets existed), with what
    /// was derived from it: translations, speaker turns, the re-cut backup,
    /// topics, cut proposals, its reviews and the voices learned from it. A pin on a
    /// deleted set is cleared, so the newest remaining set becomes active.
    /// Picks, scenes and dub takes are left alone.
    func deleteTranscriptionSets(videoID: Int64, key: String?) throws {
        try connection.transaction {
            let filter = "video_id = ?" + (key == nil ? "" : " AND transcription_key = ?")
            let values: [SQLValue] = [.integer(videoID)] + (key.map { [.text($0)] } ?? [])
            try deleteVoiceProfiles(where: filter, values)
            for table in ["transcripts", "speaker_turns", "transcript_backups", "transcript_features",
                          "edit_proposals", "topic_ranges", "transcription_set_names", "transcript_reviews"] {
                try connection.execute("DELETE FROM \(table) WHERE \(filter)", values)
            }
            for column in ["active_transcription_key", "podcast_transcription_key"] {
                try connection.execute("UPDATE videos SET \(column) = NULL WHERE id = ? AND \(column) IS NOT NULL"
                                       + (key == nil ? "" : " AND \(column) = ?"), values)
            }
            // A language stamped from a transcript follows the sets that are
            // left: the now-active set's, else none (a deleted
            // wrong-language transcript must not stay the spoken language).
            // The user's choice and detection are left alone.
            let remaining = try originalTranscriptLanguage(videoID: videoID).flatMap { $0.isEmpty ? nil : $0 }
            try connection.execute("""
                UPDATE videos SET language = ?, language_source = ?
                WHERE id = ? AND language_source = 'transcript'
                """, [remaining.map { .text($0.replacingOccurrences(of: "_", with: "-")) } ?? .null,
                      remaining == nil ? .null : .text("transcript"), .integer(videoID)])
        }
    }

    private func transcriptionSetRows(videoID: Int64) throws -> [TranscriptionSet] {
        try connection.query("""
            SELECT transcription_key, MAX(transcription_created_at) AS created_at,
                MAX(CASE WHEN is_translation = 0 THEN model END) AS model,
                MAX(CASE WHEN is_translation = 0 THEN provider END) AS provider,
                MAX(CASE WHEN is_translation = 0 THEN language END) AS language,
                SUM(CASE WHEN is_translation = 0 THEN 1 ELSE 0 END) AS segment_count,
                MAX(is_translation) AS has_translations,
                (SELECT COUNT(*) FROM transcripts edited WHERE edited.video_id = transcripts.video_id
                    AND edited.transcription_key = transcripts.transcription_key
                    AND edited.is_translation = 0 AND edited.original_text IS NOT NULL) AS edited_count,
                (SELECT n.name FROM transcription_set_names n WHERE n.video_id = transcripts.video_id
                    AND n.transcription_key = transcripts.transcription_key) AS set_name
            FROM transcripts WHERE video_id = ? AND transcription_key IS NOT NULL
            GROUP BY transcription_key ORDER BY created_at DESC, transcription_key DESC
            """, [.integer(videoID)]).compactMap { row in
                guard let key = row["transcription_key"]?.stringValue else { return nil }
                return TranscriptionSet(id: key, createdAt: row["created_at"]?.stringValue ?? "",
                    model: row["model"]?.stringValue, provider: row["provider"]?.stringValue,
                    language: row["language"]?.stringValue, segmentCount: Int(row["segment_count"]?.intValue ?? 0),
                    hasTranslations: row["has_translations"]?.boolValue ?? false,
                    editedCount: Int(row["edited_count"]?.intValue ?? 0), name: row["set_name"]?.stringValue)
            }
    }

    /// A blank name removes it; the set then reads by date and model again.
    func setTranscriptionSetName(videoID: Int64, key: String, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try connection.execute("DELETE FROM transcription_set_names WHERE video_id = ? AND transcription_key = ?",
                                   [.integer(videoID), .text(key)])
        } else {
            try connection.execute("INSERT OR REPLACE INTO transcription_set_names (video_id, transcription_key, name) VALUES (?, ?, ?)",
                                   [.integer(videoID), .text(key), .text(trimmed)])
        }
    }

    func transcriptionSets(videoID: Int64) throws -> [TranscriptionSet] {
        let resolution = try activeTranscription(videoID: videoID)
        return try transcriptionSetRows(videoID: videoID).map { set in
            var set = set
            set.isActive = set.id == resolution.key
            set.isPinned = set.isActive && resolution.isPinned
            return set
        }
    }

    /// Availability only: return one ID per video without materializing
    /// transcript text, word timestamps, or translated rows.
    func videoIDsWithOriginalTranscripts() throws -> Set<Int64> {
        let rows = try connection.query("""
            SELECT v.id AS video_id FROM videos v
            WHERE EXISTS (
                SELECT 1 FROM transcripts
                WHERE video_id = v.id AND is_translation = 0 AND \(Self.activeTranscriptPredicate)
            )
            """)
        return Set(rows.compactMap { $0["video_id"]?.intValue })
    }

    /// Read the stored original language without loading transcript text or translations.
    func originalTranscriptLanguage(videoID: Int64) throws -> String? {
        try connection.query("""
            SELECT language FROM transcripts WHERE video_id = ? AND is_translation = 0 AND \(Self.activeTranscriptPredicate)
            ORDER BY start_time, id LIMIT 1
            """, [.integer(videoID)]).first?["language"]?.stringValue
    }

    /// `language` in any region: bind `LanguageFamily.base`.
    static let sameLanguagePredicate = """
        lower(substr(language, 1, instr(replace(language, '_', '-') || '-', '-') - 1)) = ?
        """

    /// The code a set's translation into `language` is stored under: the one
    /// it already has, so a language never gets a second version.
    func translationCode(videoID: Int64, transcriptionKey: String, language: String) throws -> String {
        let stored = try connection.query("""
            SELECT DISTINCT language FROM transcripts
            WHERE video_id = ? AND transcription_key IS ? AND is_translation = 1 AND \(Self.sameLanguagePredicate)
            """, [.integer(videoID), .text(transcriptionKey), .text(LanguageFamily.base(language))])
            .compactMap { $0["language"]?.stringValue }
        return stored.isEmpty ? language : LanguageFamily.preferred(stored)
    }

    /// Test translation availability without the caption query's original-language fallback.
    /// An optional interval also detects a missing section of a partial translation.
    func hasTranscriptTranslation(videoID: Int64, language: String,
                                  start: Double? = nil, end: Double? = nil) throws -> Bool {
        // A "translation" into the spoken language is not one (SameLanguageTranslations).
        if SameLanguageTranslations.isSame(language, spoken: try originalTranscriptLanguage(videoID: videoID)) { return false }
        var sql = "SELECT 1 FROM transcripts WHERE video_id = ? AND is_translation = 1 AND \(Self.sameLanguagePredicate) AND \(Self.activeTranscriptPredicate)"
        var values: [SQLValue] = [.integer(videoID), .text(LanguageFamily.base(language))]
        if let start, let end {
            sql += " AND end_time > ? AND start_time < ?"
            values += [.real(start), .real(end)]
        }
        return try !connection.query(sql + " LIMIT 1", values).isEmpty
    }

    /// `seconds` is how long the pass that produced these segments took; it
    /// is stamped on every row and, for the original language, on the video.
    @discardableResult
    func replaceTranscripts(videoID: Int64, transcriptionKey: String, language: String, isTranslation: Bool,
                            segments: [TranscriptSegment], provider: String?, model: String?, technique: String? = nil,
                            seconds: TimeInterval? = nil) throws -> String {
        // One transaction: long videos have thousands of segments, and the
        // delete + inserts must land atomically.
        // Never a translation into the set's own spoken language: it would
        // show as a second copy of the original (SameLanguageTranslations).
        if isTranslation, SameLanguageTranslations.isSame(language, spoken: try spokenLanguage(videoID: videoID, transcriptionKey: transcriptionKey)) {
            return transcriptionKey
        }
        let language = isTranslation
            ? try translationCode(videoID: videoID, transcriptionKey: transcriptionKey, language: language) : language
        // A translation replaces the language in every region it was saved under.
        let match = isTranslation ? Self.sameLanguagePredicate : "language = ?"
        let matched = SQLValue.text(isTranslation ? LanguageFamily.base(language) : language)
        try connection.transaction {
            let key = transcriptionKey
            // A brand-new set becomes the active one on an unpinned video.
            // Picks nobody stamped were made on the set in use until now and
            // must be claimed for it before this insert changes the answer.
            if !isTranslation,
               try connection.query("SELECT 1 FROM transcripts WHERE video_id = ? AND transcription_key = ? LIMIT 1",
                                    [.integer(videoID), .text(key)]).isEmpty,
               let current = try activeTranscription(videoID: videoID).key, current != key {
                try claimTranscriptPicks(videoID: videoID, key: current)
            }
            let createdAt = try connection.query("SELECT transcription_created_at FROM transcripts WHERE video_id = ? AND transcription_key = ? LIMIT 1",
                [.integer(videoID), .text(key)]).first?["transcription_created_at"]?.stringValue
                ?? Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
            if !isTranslation {
                if let seconds {
                    try connection.execute("UPDATE videos SET speech_seconds = ? WHERE id = ?",
                                           [.real(seconds), .integer(videoID)])
                }
                if !language.isEmpty {
                    try connection.execute("""
                        UPDATE videos SET language = ?, language_source = 'transcript'
                        WHERE id = ? AND (language_source IS NULL OR language_source != 'user')
                        """, [.text(language.replacingOccurrences(of: "_", with: "-")), .integer(videoID)])
                }
                // Only an overwrite of this set invalidates its re-cut backup.
                try connection.execute("DELETE FROM transcript_backups WHERE video_id = ? AND transcription_key = ?", [.integer(videoID), .text(key)])
            }
            // A translation line corrected by hand (it carries the machine's
            // text as its original) is kept; the new pass fills in the rest.
            let kept = isTranslation ? Set(try connection.query("""
                SELECT start_time, end_time FROM transcripts WHERE video_id = ? AND \(match) AND is_translation = 1
                    AND transcription_key IS ? AND original_text IS NOT NULL
                """, [.integer(videoID), matched, .text(key)]).map {
                    "\($0["start_time"]?.doubleValue ?? 0)|\($0["end_time"]?.doubleValue ?? 0)"
                }) : []
            try connection.execute("""
                DELETE FROM transcripts WHERE video_id = ? AND \(match) AND is_translation = ? AND transcription_key IS ?
                    AND (is_translation = 0 OR original_text IS NULL)
                """, [.integer(videoID), matched, .integer(isTranslation ? 1 : 0), .text(key)])
            let encoder = JSONEncoder()
            for segment in segments where !kept.contains("\(segment.start)|\(segment.end)") {
                let wordsJSON = segment.words.flatMap { try? encoder.encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
                try connection.execute("""
                    INSERT INTO transcripts (video_id, language, is_translation, start_time, end_time, text, words, provider, model, technique, seconds, transcription_key, transcription_created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .text(language), .integer(isTranslation ? 1 : 0),
                          .real(segment.start), .real(segment.end), .text(segment.text),
                          wordsJSON.map(SQLValue.text) ?? .null,
                          provider.map(SQLValue.text) ?? .null,
                          model.map(SQLValue.text) ?? .null, technique.map(SQLValue.text) ?? .null,
                          seconds.map(SQLValue.real) ?? .null, .text(key), .text(createdAt)])
            }
        }
        return transcriptionKey
    }

    func fetchTranscripts(videoID: Int64, transcriptionKey: String? = nil) throws -> [TranscriptRow] {
        let key = try transcriptionKey ?? activeTranscription(videoID: videoID).key
        // Translations into the set's own spoken language (left by older
        // runs) are not shown, counted or read anywhere (SameLanguageTranslations).
        // One version per language, whatever regions were saved (LanguageFamily).
        return LanguageFamily.merged(SameLanguageTranslations.filtered(try connection.query("SELECT * FROM transcripts WHERE video_id = ? AND transcription_key IS ? ORDER BY is_translation, start_time, id",
                             [.integer(videoID), key.map(SQLValue.text) ?? .null]).map {
            TranscriptRow(id: $0["id"]?.intValue ?? 0,
                          videoID: $0["video_id"]?.intValue ?? 0,
                          language: $0["language"]?.stringValue ?? "",
                          isTranslation: $0["is_translation"]?.boolValue ?? false,
                          startTime: $0["start_time"]?.doubleValue ?? 0,
                          endTime: $0["end_time"]?.doubleValue ?? 0,
                          text: $0["text"]?.stringValue ?? "",
                          originalText: $0["original_text"]?.stringValue,
                          wordsJSON: $0["words"]?.stringValue,
                          originalWordsJSON: $0["original_words"]?.stringValue,
                          provider: $0["provider"]?.stringValue,
                          model: $0["model"]?.stringValue, technique: $0["technique"]?.stringValue,
                          seconds: $0["seconds"]?.doubleValue,
                          speakerKey: $0["speaker_key"]?.stringValue,
                          transcriptionKey: $0["transcription_key"]?.stringValue,
                          transcriptionCreatedAt: $0["transcription_created_at"]?.stringValue)
        }))
    }

    /// The language a set is spoken in: its first original row's.
    func spokenLanguage(videoID: Int64, transcriptionKey: String?) throws -> String? {
        try connection.query("""
            SELECT language FROM transcripts WHERE video_id = ? AND transcription_key IS ? AND is_translation = 0
            ORDER BY start_time, id LIMIT 1
            """, [.integer(videoID), transcriptionKey.map(SQLValue.text) ?? .null]).first?["language"]?.stringValue
    }

    /// Replace a video's original-language rows with their per-speaker
    /// re-cut. The rows as they were are kept in `transcript_backups` (the
    /// first backup wins, so Undo always returns to the transcriber's cut);
    /// translations are untouched.
    func recutTranscript(videoID: Int64, transcriptionKey: String, pieces: [TranscriptSpeakerRecut.Piece]) throws {
        let current = try fetchTranscripts(videoID: videoID, transcriptionKey: transcriptionKey).filter { !$0.isTranslation }
        guard !current.isEmpty, !pieces.isEmpty else { return }
        let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        let encoder = JSONEncoder()
        let backup = String(decoding: try encoder.encode(current), as: UTF8.self)
        try connection.transaction {
            try connection.execute("INSERT OR IGNORE INTO transcript_backups (video_id, transcription_key, json) VALUES (?, ?, ?)",
                                   [.integer(videoID), .text(transcriptionKey), .text(backup)])
            try connection.execute("DELETE FROM transcripts WHERE video_id = ? AND is_translation = 0 AND transcription_key IS ?", [.integer(videoID), current.first?.transcriptionKey.map(SQLValue.text) ?? .null])
            for piece in pieces {
                let source = byID[piece.sourceRowID]
                let wordsJSON = piece.words.flatMap { try? encoder.encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
                // A row passed through whole keeps its edit history; a split
                // row never had one (edited rows are not split).
                let originalText = piece.split ? nil : source?.originalText
                try connection.execute("""
                    INSERT INTO transcripts (video_id, language, is_translation, start_time, end_time, text, original_text,
                                             words, original_words, provider, model, technique, seconds, speaker_key, transcription_key, transcription_created_at)
                    VALUES (?, ?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .text(source?.language ?? ""),
                          .real(piece.start), .real(piece.end), .text(piece.text),
                          originalText.map(SQLValue.text) ?? .null,
                          wordsJSON.map(SQLValue.text) ?? .null,
                          (piece.split ? nil : source?.originalWordsJSON).map(SQLValue.text) ?? .null,
                          source?.provider.map(SQLValue.text) ?? .null,
                          source?.model.map(SQLValue.text) ?? .null,
                          source?.technique.map(SQLValue.text) ?? .null,
                          source?.seconds.map(SQLValue.real) ?? .null,
                          piece.speakerKey.map(SQLValue.text) ?? .null,
                          current.first?.transcriptionKey.map(SQLValue.text) ?? .null,
                          current.first?.transcriptionCreatedAt.map(SQLValue.text) ?? .null])
            }
        }
    }

    func hasTranscriptBackup(videoID: Int64) throws -> Bool {
        try transcriptBackup(videoID: videoID) != nil
    }

    /// The transcriber's rows as a re-cut backed them up; nil without one.
    func transcriptBackup(videoID: Int64, transcriptionKey: String? = nil) throws -> [TranscriptRow]? {
        guard let key = try transcriptionKey ?? activeTranscription(videoID: videoID).key,
              let json = try connection.query("SELECT json FROM transcript_backups WHERE video_id = ? AND transcription_key = ?",
                                              [.integer(videoID), .text(key)]).first?["json"]?.stringValue else { return nil }
        var rows = try JSONDecoder().decode([TranscriptRow].self, from: Data(json.utf8))
        // Legacy backups predate portable keys in their JSON payload.
        let createdAt = try connection.query("SELECT transcription_created_at FROM transcripts WHERE video_id = ? AND transcription_key = ? LIMIT 1",
            [.integer(videoID), .text(key)]).first?["transcription_created_at"]?.stringValue ?? "1970-01-01T00:00:00Z"
        for index in rows.indices {
            rows[index].transcriptionKey = key
            if rows[index].transcriptionCreatedAt == nil { rows[index].transcriptionCreatedAt = createdAt }
            // Old JSON backups predate edited word clocks, just like pre-v35 rows.
            if rows[index].originalText != nil, rows[index].originalWordsJSON == nil {
                rows[index].originalWordsJSON = rows[index].wordsJSON
                let words = TranscriptWordAlignment.realign(text: rows[index].text, original: rows[index].words,
                    start: rows[index].startTime, end: rows[index].endTime)
                rows[index].wordsJSON = try words.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            }
        }
        return rows
    }

    /// The rows a re-cut should plan from. Cutting from the transcriber's
    /// own rows keeps a second re-cut (better turns, a fix) from compounding
    /// the first, so the backup is put back first — unless the user has
    /// corrected text or speakers since, which the backup would erase: then
    /// the current rows are the base and stay as they are.
    func transcriptRecutBase(videoID: Int64, transcriptionKey: String? = nil) throws -> [TranscriptRow] {
        let key = try transcriptionKey ?? activeTranscription(videoID: videoID).key
        let current = try fetchTranscripts(videoID: videoID, transcriptionKey: key)
        if let backup = try transcriptBackup(videoID: videoID, transcriptionKey: key),
           !TranscriptSpeakerRecut.hasEdits(current, beyond: backup) {
            _ = try restoreTranscriptBackup(videoID: videoID, transcriptionKey: key)
            return try fetchTranscripts(videoID: videoID, transcriptionKey: key)
        }
        return current
    }

    /// Put the transcriber's rows back and drop the backup. False when
    /// there is nothing to restore.
    func restoreTranscriptBackup(videoID: Int64, transcriptionKey: String? = nil) throws -> Bool {
        guard let rows = try transcriptBackup(videoID: videoID, transcriptionKey: transcriptionKey),
              let key = rows.first?.transcriptionKey else { return false }
        try connection.transaction {
            // What was marked right or suggested on the re-cut rows stays on
            // the same words of the rows coming back.
            let marked = TranscriptWordRules.recutMarks(try fetchTranscripts(videoID: videoID, transcriptionKey: key)
                .filter { !$0.isTranslation }.flatMap { $0.words ?? [] })
            try connection.execute("DELETE FROM transcripts WHERE video_id = ? AND is_translation = 0 AND transcription_key IS ?", [.integer(videoID), rows.first?.transcriptionKey.map(SQLValue.text) ?? .null])
            for var row in rows {
                if !marked.isEmpty, let words = row.words {
                    let carried = TranscriptWordRules.carryingMarks(from: marked, onto: words)
                    if carried != words { row.wordsJSON = String(decoding: try JSONEncoder().encode(carried), as: UTF8.self) }
                }
                try connection.execute("""
                    INSERT INTO transcripts (video_id, language, is_translation, start_time, end_time, text, original_text,
                                             words, original_words, provider, model, technique, seconds, speaker_key, transcription_key, transcription_created_at)
                    VALUES (?, ?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .text(row.language), .real(row.startTime), .real(row.endTime),
                          .text(row.text), row.originalText.map(SQLValue.text) ?? .null,
                          row.wordsJSON.map(SQLValue.text) ?? .null,
                          row.originalWordsJSON.map(SQLValue.text) ?? .null,
                          row.provider.map(SQLValue.text) ?? .null, row.model.map(SQLValue.text) ?? .null,
                          row.technique.map(SQLValue.text) ?? .null, row.seconds.map(SQLValue.real) ?? .null,
                          row.speakerKey.map(SQLValue.text) ?? .null,
                          row.transcriptionKey.map(SQLValue.text) ?? .null,
                          row.transcriptionCreatedAt.map(SQLValue.text) ?? .null])
            }
            try connection.execute("DELETE FROM transcript_backups WHERE video_id = ? AND transcription_key = ?", [.integer(videoID), .text(key)])
        }
        return true
    }

    /// Strict dub preparation only replaces answered spans, preserving the
    /// rest of the translation track and carrying source speaker attribution.
    func storeDubTranslations(videoID: Int64, transcriptionKey: String, originals: [TranscriptRow],
                              target: String, answered: [Int64: String], provider: String?, model: String?) throws {
        try connection.transaction {
            // The set was deleted while its translation was on the way:
            // writing now would bring it back as translations alone.
            guard try !connection.query("""
                SELECT 1 FROM transcripts WHERE video_id = ? AND transcription_key = ? AND is_translation = 0 LIMIT 1
                """, [.integer(videoID), .text(transcriptionKey)]).isEmpty else { return }
            // Never a dub "translation" into the set's own spoken language.
            guard try !SameLanguageTranslations.isSame(target, spoken: spokenLanguage(videoID: videoID, transcriptionKey: transcriptionKey))
            else { return }
            let target = try translationCode(videoID: videoID, transcriptionKey: transcriptionKey, language: target)
            for row in originals {
                guard let text = answered[row.id] else { continue }
                let values: [SQLValue] = [.integer(videoID), .text(transcriptionKey), .text(target),
                                         .real(row.startTime), .real(row.endTime)]
                let existing = try connection.query("""
                    SELECT id, original_text FROM transcripts WHERE video_id = ? AND transcription_key = ?
                        AND \(Self.sameLanguagePredicate) AND is_translation = 1 AND start_time = ? AND end_time = ?
                    ORDER BY language = ? DESC, id
                    """, [values[0], values[1], .text(LanguageFamily.base(target)), values[3], values[4], .text(target)])
                // Corrected by hand in the transcript editor: never overwritten.
                if existing.contains(where: { $0["original_text"]?.stringValue != nil }) { continue }
                if let id = existing.first?["id"]?.intValue {
                    // In place: the row keeps its id (an edit being typed in
                    // the transcript editor is held by it) and its speaker.
                    try connection.execute("""
                        UPDATE transcripts SET text = ?, words = NULL, provider = ?, model = ?,
                            technique = 'numbered-translation-batch' WHERE id = ?
                        """, [.text(text), provider.map(SQLValue.text) ?? .null, model.map(SQLValue.text) ?? .null, .integer(id)])
                    for extra in existing.dropFirst() {
                        if let extraID = extra["id"]?.intValue {
                            try connection.execute("DELETE FROM transcripts WHERE id = ?", [.integer(extraID)])
                        }
                    }
                    continue
                }
                try connection.execute("""
                    INSERT INTO transcripts (video_id, transcription_key, language, is_translation,
                        start_time, end_time, text, speaker_key, provider, model, technique, transcription_created_at)
                    VALUES (?, ?, ?, 1, ?, ?, ?, ?, ?, ?, 'numbered-translation-batch', ?)
                    """, values + [.text(text), row.speakerKey.map(SQLValue.text) ?? .null,
                                   provider.map(SQLValue.text) ?? .null, model.map(SQLValue.text) ?? .null,
                                   row.transcriptionCreatedAt.map(SQLValue.text) ?? .null])
            }
        }
    }

    /// Set who says these lines (nil restores the automatic attribution).
    func setTranscriptSpeaker(ids: [Int64], speaker: TranscriptRow.SpeakerAttribution) throws {
        guard !ids.isEmpty else { return }
        try connection.transaction {
            for id in ids {
                try connection.execute("UPDATE transcripts SET speaker_key = ? WHERE id = ?",
                                       [speaker.stored.map(SQLValue.text) ?? .null, .integer(id)])
            }
        }
    }

    /// Transcript segments overlapping [start, end] for one video — used for
    /// caption burn-in of a clip.
    func transcriptSegments(videoID: Int64, start: Double, end: Double,
                            language: String? = nil) throws -> [TranscriptSegment] {
        let rows: [SQLRow]
        if let language, !language.isEmpty,
           try !SameLanguageTranslations.isSame(language, spoken: originalTranscriptLanguage(videoID: videoID)) {
            let translated = try fetchTranscripts(videoID: videoID).translations(into: language)
                .filter { $0.endTime > start && $0.startTime < end }
            if translated.isEmpty {
                return try transcriptSegments(videoID: videoID, start: start, end: end, language: nil)
            }
            return translated.map { TranscriptSegment(start: $0.startTime, end: $0.endTime, text: $0.text, words: nil) }
        } else {
            rows = try connection.query("""
                SELECT start_time, end_time, text, words FROM transcripts
                WHERE video_id = ? AND is_translation = 0 AND \(Self.activeTranscriptPredicate) AND end_time > ? AND start_time < ?
                ORDER BY start_time
                """, [.integer(videoID), .real(start), .real(end)])
        }
        return rows.map {
            TranscriptSegment(start: $0["start_time"]?.doubleValue ?? 0,
                              end: $0["end_time"]?.doubleValue ?? 0,
                              text: $0["text"]?.stringValue ?? "",
                              words: $0["words"]?.stringValue?.data(using: .utf8)
                                .flatMap { try? JSONDecoder().decode([TranscriptWord].self, from: $0) })
        }
    }

    /// Edit transcript text in place, preserving the pristine original once.
    /// Typing the original back is a revert, so the line stops counting as edited.
    /// `fixes` says the edit is this list of word fixes (old word position
    /// to its new token), so the marks follow the exact words kept.
    func updateTranscriptText(id: Int64, text: String, fixes: [Int: String]? = nil) throws {
        guard let row = try connection.query("SELECT * FROM transcripts WHERE id = ?", [.integer(id)]).first,
              row["text"]?.stringValue != text else { return }
        if row["original_text"]?.stringValue == text {
            try revertTranscriptText(id: id)
            return
        }
        let original = (row["original_words"]?.stringValue ?? row["words"]?.stringValue)
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([TranscriptWord].self, from: $0) }
        let start = row["start_time"]?.doubleValue ?? 0
        let end = row["end_time"]?.doubleValue ?? 0
        // The originals know nothing of what was marked right or suggested
        // since: words this edit leaves alone keep those marks.
        let current = row["words"]?.stringValue.flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([TranscriptWord].self, from: $0) }
        var keeping: [Int: Int]?
        if let fixes, let before = row["text"]?.stringValue, let current, !current.isEmpty {
            let old = TranscriptWordRules.tokens(before)
            if TranscriptWordRules.tokens(TranscriptWordRules.replacing(text: before, fixes: fixes))
                == TranscriptWordRules.tokens(text), current.count == old.count {
                keeping = TranscriptWordRules.keptPositions(tokenCount: old.count, fixes: fixes)
            }
        }
        // A list of word fixes names the exact words kept, so each keeps its
        // own clock (a repeated word is not given its twin's); any other
        // edit is matched by text against the transcriber's words.
        let realigned = keeping != nil
            ? TranscriptWordAlignment.realign(text: text, original: current, start: start, end: end, known: keeping)
            : TranscriptWordAlignment.realign(text: text, original: original, start: start, end: end)
        let words = TranscriptWordRules.carryingMarks(from: current, onto: realigned, keeping: keeping)
        let json = try words.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try connection.execute("""
            UPDATE transcripts SET original_text = COALESCE(original_text, text),
                original_words = COALESCE(original_words, words), text = ?, words = ? WHERE id = ?
            """, [.text(text), json.map(SQLValue.text) ?? .null, .integer(id)])
    }

    /// Apply several edited segment texts in one transaction (the
    /// whole-transcript editor's Save).
    /// `confirming` marks words right first (line id, word position, the
    /// word expected there), so a line that is also edited keeps the mark
    /// on the words the edit leaves alone.
    /// `fixes` names the lines whose change is a list of word fixes.
    func updateTranscriptTexts(_ changes: [(id: Int64, text: String)],
                               confirming: [Int64: [Int: String]] = [:],
                               fixes: [Int64: [Int: String]] = [:],
                               emphasis: [Int64: TranscriptEmphasisRules.Edit] = [:]) throws {
        try connection.transaction {
            try confirmTranscriptWords(confirming)
            try markTranscriptEmphasis(emphasis)
            for change in changes {
                try updateTranscriptText(id: change.id, text: change.text, fixes: fixes[change.id])
            }
        }
    }

    func revertTranscriptText(id: Int64) throws {
        for row in try connection.query("SELECT * FROM transcripts WHERE id = ? AND original_text IS NOT NULL", [.integer(id)]) {
            try revertTranscriptRow(row)
        }
    }

    /// The transcriber's text and words back on one row. A row without its
    /// original words (pulled by Team Sync, which does not carry them) gets
    /// the original text aligned onto the words it has.
    private func revertTranscriptRow(_ row: SQLRow) throws {
        guard let id = row["id"]?.intValue, let original = row["original_text"]?.stringValue else { return }
        var words = row["original_words"]?.stringValue
        let current = row["words"]?.stringValue.flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([TranscriptWord].self, from: $0) }
        if let stored = words, let current,
           let pristine = stored.data(using: .utf8).flatMap({ try? JSONDecoder().decode([TranscriptWord].self, from: $0) }) {
            // What was marked right or suggested since the edit stays on
            // the words the edit never touched: same word, same time.
            let carried = TranscriptWordRules.carryingMarks(fromRecut: current, onto: pristine)
            if carried != pristine { words = String(decoding: try JSONEncoder().encode(carried), as: UTF8.self) }
        } else if words == nil, let current {
            let aligned = TranscriptWordAlignment.realign(text: original, original: current,
                start: row["start_time"]?.doubleValue ?? 0, end: row["end_time"]?.doubleValue ?? 0)
            words = try aligned.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        }
        try connection.execute("""
            UPDATE transcripts SET text = ?, words = COALESCE(?, words), original_text = NULL, original_words = NULL WHERE id = ?
            """, [.text(original), words.map(SQLValue.text) ?? .null, .integer(id)])
    }

    func editedTranscriptCount(videoID: Int64, transcriptionKey: String? = nil) throws -> Int {
        let key = try transcriptionKey ?? activeTranscription(videoID: videoID).key
        return Int(try connection.query("""
            SELECT COUNT(*) AS count FROM transcripts WHERE video_id = ? AND transcription_key IS ?
                AND is_translation = 0 AND original_text IS NOT NULL
            """, [.integer(videoID), key.map(SQLValue.text) ?? .null]).first?["count"]?.intValue ?? 0)
    }

    @discardableResult
    func revertTranscriptTexts(videoID: Int64, transcriptionKey: String? = nil) throws -> Int {
        let key = try transcriptionKey ?? activeTranscription(videoID: videoID).key
        return try connection.transaction {
            let rows = try connection.query("""
                SELECT * FROM transcripts WHERE video_id = ? AND transcription_key IS ? AND is_translation = 0 AND original_text IS NOT NULL
                """, [.integer(videoID), key.map(SQLValue.text) ?? .null])
            for row in rows { try revertTranscriptRow(row) }
            return rows.count
        }
    }

    /// Rewrite a video's transcript features and cleanup proposals. A
    /// proposal the user already accepted or rejected keeps its decision
    /// when the fresh analysis proposes the same range again (within 0.25 s
    /// at either end); only still-pending rows are replaced outright.
    func replaceTranscriptFeatures(videoID: Int64, transcriptionKey: String?, features: [TranscriptFeatureSegment],
                                   proposals: [EditProposal]) throws {
        try connection.transaction {
            let decided = try connection.query("""
                SELECT kind, start_time, end_time, decision FROM edit_proposals
                WHERE video_id = ? AND transcription_key IS ? AND decision != 'pending'
                  AND kind IN ('silence', 'filler', 'falseStart', 'noise', 'repeatWord', 'retake')
                """, [.integer(videoID), transcriptionKey.map(SQLValue.text) ?? .null]).compactMap { row -> (kind: String, start: Double, end: Double, decision: String)? in
                guard let kind = row["kind"]?.stringValue, let start = row["start_time"]?.doubleValue,
                      let end = row["end_time"]?.doubleValue, let decision = row["decision"]?.stringValue
                else { return nil }
                return (kind, start, end, decision)
            }
            try connection.execute("DELETE FROM transcript_features WHERE video_id = ? AND transcription_key IS ?", [.integer(videoID), transcriptionKey.map(SQLValue.text) ?? .null])
            try connection.execute("DELETE FROM edit_proposals WHERE video_id = ? AND transcription_key IS ? AND kind IN ('silence', 'filler', 'falseStart', 'noise', 'repeatWord', 'retake')",
                                   [.integer(videoID), transcriptionKey.map(SQLValue.text) ?? .null])
            for feature in features {
                try connection.execute("""
                    INSERT INTO transcript_features
                        (video_id, start_time, end_time, text, speaker_key, energy, kind, transcription_key)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .real(feature.startTime), .real(feature.endTime),
                          .text(feature.text), feature.speakerKey.map(SQLValue.text) ?? .null,
                          .real(feature.energy), .text(feature.kind.rawValue), transcriptionKey.map(SQLValue.text) ?? .null])
            }
            for proposal in proposals {
                let kept = decided.first {
                    $0.kind == proposal.kind.rawValue
                        && abs($0.start - proposal.startTime) <= 0.25
                        && abs($0.end - proposal.endTime) <= 0.25
                }
                try connection.execute("""
                    INSERT INTO edit_proposals
                        (video_id, kind, start_time, end_time, reason, decision, transcription_key)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .text(proposal.kind.rawValue),
                          .real(proposal.startTime), .real(proposal.endTime),
                          .text(proposal.reason), .text(kept?.decision ?? proposal.decision.rawValue), transcriptionKey.map(SQLValue.text) ?? .null])
            }
        }
    }

    func fetchTranscriptFeatures(videoID: Int64) throws -> [TranscriptFeatureSegment] {
        try connection.query("SELECT * FROM transcript_features WHERE video_id = ? AND \(Self.activeDerivedPredicate(table: "transcript_features")) ORDER BY start_time", [.integer(videoID)]).compactMap { row in
            guard let kind = TranscriptFeatureSegment.Kind(rawValue: row["kind"]?.stringValue ?? "") else { return nil }
            return TranscriptFeatureSegment(id: row["id"]?.intValue ?? 0, videoID: videoID,
                                            startTime: row["start_time"]?.doubleValue ?? 0,
                                            endTime: row["end_time"]?.doubleValue ?? 0,
                                            text: row["text"]?.stringValue ?? "",
                                            speakerKey: row["speaker_key"]?.stringValue,
                                            energy: row["energy"]?.doubleValue ?? 0, kind: kind)
        }
    }

    func fetchEditProposals(videoID: Int64) throws -> [EditProposal] {
        try connection.query("SELECT * FROM edit_proposals WHERE video_id = ? AND \(Self.activeDerivedPredicate(table: "edit_proposals")) ORDER BY start_time", [.integer(videoID)]).compactMap { row in
            guard let kind = EditProposal.Kind(rawValue: row["kind"]?.stringValue ?? ""),
                  let decision = EditProposal.Decision(rawValue: row["decision"]?.stringValue ?? "") else { return nil }
            return EditProposal(id: row["id"]?.intValue ?? 0, videoID: videoID, kind: kind,
                                startTime: row["start_time"]?.doubleValue ?? 0,
                                endTime: row["end_time"]?.doubleValue ?? 0,
                                reason: row["reason"]?.stringValue ?? "", decision: decision)
        }
    }

    func updateEditProposal(_ proposal: EditProposal) throws {
        try connection.execute("UPDATE edit_proposals SET start_time = ?, end_time = ?, decision = ? WHERE id = ?",
                               [.real(proposal.startTime), .real(proposal.endTime),
                                .text(proposal.decision.rawValue), .integer(proposal.id)])
    }

    /// One decision for several cuts, all or none.
    func setEditProposalDecisions(ids: Set<Int64>, decision: EditProposal.Decision) throws {
        guard !ids.isEmpty else { return }
        try connection.transaction {
            for id in ids {
                try connection.execute("UPDATE edit_proposals SET decision = ? WHERE id = ?",
                                       [.text(decision.rawValue), .integer(id)])
            }
        }
    }

    func replaceTopicRanges(videoID: Int64, transcriptionKey: String?, topics: [TopicRange]) throws {
        let old = try connection.query("SELECT * FROM topic_ranges WHERE video_id = ? AND transcription_key IS ?",
                                       [.integer(videoID), transcriptionKey.map(SQLValue.text) ?? .null]).map { topicRange($0, videoID: videoID) }
        let topics = TopicNaming.keepingNames(topics, from: old)
        try connection.transaction {
            try connection.execute("DELETE FROM topic_ranges WHERE video_id = ? AND transcription_key IS ?", [.integer(videoID), transcriptionKey.map(SQLValue.text) ?? .null])
            for topic in topics {
                let speakersData = try JSONEncoder().encode(topic.speakerKeys)
                let speakers = String(data: speakersData, encoding: .utf8) ?? "[]"
                try connection.execute("""
                    INSERT INTO topic_ranges
                        (video_id, title, start_time, end_time, summary, speaker_keys_json, transcription_key)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .text(topic.title), .real(topic.startTime),
                          .real(topic.endTime), .text(topic.summary), .text(speakers), transcriptionKey.map(SQLValue.text) ?? .null])
            }
        }
    }

    func fetchTopicRanges(videoID: Int64) throws -> [TopicRange] {
        try connection.query("SELECT * FROM topic_ranges WHERE video_id = ? AND \(Self.activeDerivedPredicate(table: "topic_ranges")) ORDER BY start_time", [.integer(videoID)]).map { topicRange($0, videoID: videoID) }
    }

    private func topicRange(_ row: [String: SQLValue], videoID: Int64) -> TopicRange {
        let speakers = row["speaker_keys_json"]?.stringValue
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        return TopicRange(id: row["id"]?.intValue ?? 0, videoID: videoID,
                          title: row["title"]?.stringValue ?? "Topic",
                          startTime: row["start_time"]?.doubleValue ?? 0,
                          endTime: row["end_time"]?.doubleValue ?? 0,
                          summary: row["summary"]?.stringValue ?? "", speakerKeys: speakers)
    }

    /// Saves names for topics as they were read; one found again or named
    /// meanwhile is left alone. Returns how many were named.
    func nameTopics(_ names: [(topic: TopicRange, title: String)]) throws -> Int {
        var count = 0
        try connection.transaction {
            for (topic, title) in names {
                let key: [SQLValue] = [.integer(topic.id), .text(topic.title), .real(topic.startTime)]
                guard try !connection.query("SELECT id FROM topic_ranges WHERE id = ? AND title = ? AND start_time = ?", key).isEmpty else { continue }
                try connection.execute("UPDATE topic_ranges SET title = ? WHERE id = ?", [.text(title), .integer(topic.id)])
                count += 1
            }
        }
        return count
    }

    func upsertAssetMetadata(_ metadata: LibraryAssetMetadata) throws {
        let assetID = TeamSyncAsset.identity(path: metadata.path, kind: metadata.kind)
        // Resolve a placeholder received before this Mac downloaded the asset.
        try connection.execute("UPDATE library_asset_metadata SET path = ? WHERE asset_id = ? AND path LIKE 'team-asset:%'",
                               [.text(metadata.path), .text(assetID)])
        let subjectsData = try JSONEncoder().encode(metadata.subjects)
        let tagsData = try JSONEncoder().encode(metadata.tags)
        try connection.execute("""
            INSERT INTO library_asset_metadata
                (path, kind, is_broll, subjects_json, tags_json, provider, model, display_name, placements_json, technique, asset_id, analyzed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, datetime('now'))
            ON CONFLICT(path) DO UPDATE SET kind=excluded.kind, is_broll=excluded.is_broll,
                subjects_json=excluded.subjects_json, tags_json=excluded.tags_json,
                display_name=excluded.display_name, placements_json=excluded.placements_json,
                provider=excluded.provider, model=excluded.model, technique=excluded.technique, analyzed_at=datetime('now')
            """, [.text(metadata.path), .text(metadata.kind), .integer(metadata.isBRoll ? 1 : 0),
                  .text(String(data: subjectsData, encoding: .utf8) ?? "[]"),
                  .text(String(data: tagsData, encoding: .utf8) ?? "[]"),
                  metadata.provider.map(SQLValue.text) ?? .null,
                  metadata.model.map(SQLValue.text) ?? .null,
                  metadata.displayName.map(SQLValue.text) ?? .null,
                  try metadata.placements.map { SQLValue.text(String(decoding: try JSONEncoder().encode($0), as: UTF8.self)) } ?? .null,
                  metadata.technique.map(SQLValue.text) ?? .null, .text(assetID)])
    }

    func fetchAssetMetadata(kind: String? = nil) throws -> [LibraryAssetMetadata] {
        let rows = if let kind {
            try connection.query("SELECT * FROM library_asset_metadata WHERE kind = ? ORDER BY path", [.text(kind)])
        } else {
            try connection.query("SELECT * FROM library_asset_metadata ORDER BY path")
        }
        return rows.map { row in
            func strings(_ column: String) -> [String] {
                row[column]?.stringValue.flatMap { $0.data(using: .utf8) }
                    .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
            }
            return LibraryAssetMetadata(path: row["path"]?.stringValue ?? "",
                                        kind: row["kind"]?.stringValue ?? "",
                                        isBRoll: row["is_broll"]?.boolValue ?? false,
                                        subjects: strings("subjects_json"), tags: strings("tags_json"),
                                        provider: row["provider"]?.stringValue,
                                        model: row["model"]?.stringValue,
                                        technique: row["technique"]?.stringValue, displayName: row["display_name"]?.stringValue,
                                        placements: row["placements_json"]?.stringValue == nil ? nil : strings("placements_json"))
        }
    }

    func bumpers() async throws -> [BumperAsset] {
        let metadata = Dictionary(uniqueKeysWithValues: try fetchAssetMetadata(kind: AssetKind.bumpers.rawValue).map { ($0.path, $0) })
        var result: [BumperAsset] = []
        for file in AssetStore.allFiles(of: .bumpers) {
            let info = metadata[file.url.path]
            let name = info?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(BumperAsset(path: file.url.path,
                displayName: name.flatMap { $0.isEmpty ? nil : $0 } ?? file.url.deletingPathExtension().lastPathComponent,
                placements: Set((info?.placements ?? BumperPlacement.allCases.map(\.rawValue)).compactMap(BumperPlacement.init(rawValue:))),
                duration: await BumperDurationCache.shared.duration(of: file.url)))
        }
        return result.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    func moveBumperMetadata(from source: URL, to destination: URL) throws {
        try moveAssetMetadata(kind: .bumpers, from: source, to: destination)
    }

    /// Re-key library metadata (B-roll flag, subjects, tags, bumper names)
    /// after a file or folder in a library moves or is renamed. A folder move
    /// carries every row under its subtree.
    func moveAssetMetadata(kind: AssetKind, from source: URL, to destination: URL) throws {
        guard source != destination else { return }
        let old = source.path
        for var row in try fetchAssetMetadata(kind: kind.rawValue)
        where row.path == old || row.path.hasPrefix(old + "/") {
            let previous = row.path
            row.path = destination.path + String(previous.dropFirst(old.count))
            try upsertAssetMetadata(row)
            try connection.execute("DELETE FROM library_asset_metadata WHERE path = ?", [.text(previous)])
        }
        AssetCatalogChanges.publish()
    }

    func saveBumper(path: String, displayName: String, placements: Set<BumperPlacement>) throws {
        var metadata = try fetchAssetMetadata(kind: AssetKind.bumpers.rawValue).first { $0.path == path }
            ?? LibraryAssetMetadata(path: path, kind: AssetKind.bumpers.rawValue, isBRoll: false,
                                    subjects: [], tags: [], provider: nil, model: nil)
        metadata.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        metadata.placements = placements.map(\.rawValue).sorted()
        try upsertAssetMetadata(metadata)
        AssetCatalogChanges.publish()
    }
}
