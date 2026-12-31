import Foundation

/// Per-language transcript reviews (docs/Talking-Head-Plan.md, phase 1).
/// A row says one language of one transcript set was marked reviewed while
/// its text hashed to `content_hash` (TranscriptReview.hash). Shared with
/// the team; the natural key is the primary key. A NULL transcript set
/// (rows from before sets existed) is stored as ''. The table is in the
/// schema script of Database.swift.
extension Database {
    /// The set the reviews are about: `key` nil means the active set.
    private func reviewedSetKey(videoID: Int64, key: String?) throws -> String? {
        try key ?? activeTranscription(videoID: videoID).key
    }

    func transcriptReviewStamps(videoID: Int64, transcriptionKey: String?) throws -> [TranscriptReview.Stamp] {
        let key = try reviewedSetKey(videoID: videoID, key: transcriptionKey)
        return try connection.query("""
            SELECT language, is_translation, content_hash, reviewed_at, reviewed_by FROM transcript_reviews
            WHERE video_id = ? AND transcription_key = ?
            """, [.integer(videoID), .text(key ?? "")]).map {
            TranscriptReview.Stamp(
                language: .init(code: $0["language"]?.stringValue ?? "", isTranslation: ($0["is_translation"]?.intValue ?? 0) != 0),
                contentHash: $0["content_hash"]?.stringValue ?? "",
                reviewedAt: $0["reviewed_at"]?.doubleValue ?? 0,
                reviewedBy: $0["reviewed_by"]?.stringValue)
        }
    }

    /// Every language of one set (nil: the active set) with its review
    /// state, plus `languages` that resolve to none (`.missing`).
    func transcriptReviewStates(videoID: Int64, transcriptionKey: String? = nil,
                                languages: [String] = []) throws -> [TranscriptReview.Language: TranscriptReview.State] {
        let key = try reviewedSetKey(videoID: videoID, key: transcriptionKey)
        let rows = try fetchTranscripts(videoID: videoID, transcriptionKey: key)
        let stamps = try transcriptReviewStamps(videoID: videoID, transcriptionKey: key)
        return TranscriptReview.states(rows: rows, stamps: stamps, requested: languages)
    }

    /// The active set of each video. Hashing runs here, off the main actor.
    func transcriptReviewStates(videoIDs: [Int64], languages: [String] = [])
        throws -> [Int64: [TranscriptReview.Language: TranscriptReview.State]] {
        var result: [Int64: [TranscriptReview.Language: TranscriptReview.State]] = [:]
        for id in Set(videoIDs) {
            result[id] = try transcriptReviewStates(videoID: id, languages: languages)
        }
        return result
    }

    /// Stamps `language` reviewed with its current text. False when the
    /// set has no rows in that language.
    @discardableResult
    func markTranscriptReviewed(videoID: Int64, transcriptionKey: String?, language: TranscriptReview.Language,
                                reviewedBy: String?) throws -> Bool {
        let key = try reviewedSetKey(videoID: videoID, key: transcriptionKey)
        let rows = try fetchTranscripts(videoID: videoID, transcriptionKey: key)
        let groups = TranscriptReview.groups(rows)
        let present = groups.keys.first {
                    language.isTranslation ? $0.isTranslation && LanguageFamily.same($0.code, language.code) : !$0.isTranslation
                }
        guard let present, let languageRows = groups[present] else { return false }
        try connection.transaction {
            // The spoken language is keyed by is_translation = 0 alone: an
            // older stamp under another code goes.
            if !present.isTranslation {
                try connection.execute("""
                    DELETE FROM transcript_reviews WHERE video_id = ? AND transcription_key = ? AND is_translation = 0 AND language != ?
                    """, [.integer(videoID), .text(key ?? ""), .text(present.code)])
            }
            try connection.execute("""
                INSERT INTO transcript_reviews (video_id, transcription_key, language, is_translation, content_hash, reviewed_at, reviewed_by)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(video_id, transcription_key, language, is_translation)
                DO UPDATE SET content_hash = excluded.content_hash, reviewed_at = excluded.reviewed_at, reviewed_by = excluded.reviewed_by
                """, [.integer(videoID), .text(key ?? ""), .text(present.code), .integer(present.isTranslation ? 1 : 0),
                      .text(TranscriptReview.hash(rows: languageRows)), .real(Date().timeIntervalSince1970),
                      reviewedBy.map(SQLValue.text) ?? .null])
        }
        return true
    }

    func unmarkTranscriptReview(videoID: Int64, transcriptionKey: String?, language: TranscriptReview.Language) throws {
        let key = try reviewedSetKey(videoID: videoID, key: transcriptionKey)
        if language.isTranslation {
            try connection.execute("""
                DELETE FROM transcript_reviews WHERE video_id = ? AND transcription_key = ? AND is_translation = 1 AND \(Self.sameLanguagePredicate)
                """, [.integer(videoID), .text(key ?? ""), .text(LanguageFamily.base(language.code))])
        } else {
            try connection.execute("DELETE FROM transcript_reviews WHERE video_id = ? AND transcription_key = ? AND is_translation = 0",
                                   [.integer(videoID), .text(key ?? "")])
        }
    }

    /// The languages of a set whose review still matches their text: read
    /// before a user edit, so only those are re-stamped after it.
    func reviewedTranscriptLanguages(videoID: Int64, transcriptionKey: String?) throws -> Set<TranscriptReview.Language> {
        Set(try transcriptReviewStates(videoID: videoID, transcriptionKey: transcriptionKey).filter { $0.value == .reviewed }.keys)
    }

    /// After the user's own edit: the stamps of `languages` take the new
    /// text's hash. A language with no stamp stays unreviewed.
    func restampTranscriptReviews(videoID: Int64, transcriptionKey: String?, languages: Set<TranscriptReview.Language>,
                                  reviewedBy: String?) throws {
        guard !languages.isEmpty else { return }
        let key = try reviewedSetKey(videoID: videoID, key: transcriptionKey)
        let groups = TranscriptReview.groups(try fetchTranscripts(videoID: videoID, transcriptionKey: key))
        try connection.transaction {
            for language in languages {
                let present = groups.keys.first {
                    language.isTranslation ? $0.isTranslation && LanguageFamily.same($0.code, language.code) : !$0.isTranslation
                }
                guard let present, let rows = groups[present] else { continue }
                let match = present.isTranslation ? "is_translation = 1 AND \(Self.sameLanguagePredicate)" : "is_translation = 0"
                try connection.execute("""
                    UPDATE transcript_reviews SET content_hash = ?, reviewed_at = ?, reviewed_by = COALESCE(?, reviewed_by)
                    WHERE video_id = ? AND transcription_key = ? AND \(match)
                    """, [.text(TranscriptReview.hash(rows: rows)), .real(Date().timeIntervalSince1970),
                          reviewedBy.map(SQLValue.text) ?? .null, .integer(videoID), .text(key ?? "")]
                        + (present.isTranslation ? [.text(LanguageFamily.base(present.code))] : []))
            }
        }
    }
}
