import Foundation

/// One saved technique analysis. Shared with the team (`SyncTable`
/// "technique_analyses"), as are the drawings a user adds from it.
nonisolated struct TechniqueAnalysisRecord: Identifiable, Equatable, Sendable {
    var id: Int64 = 0
    var videoID: Int64
    /// Random; with the video it names the row on every Mac.
    var key: String
    /// The analysed segment; nil for the whole video.
    var range: ClosedRange<Double>?
    var depth: TechniqueAnalysis.Depth
    var focusKey: String?
    var stored: TechniqueReview.Stored
    var provider: String?
    var model: String?
    var createdAt: Double
    var updatedAt: Double

    /// The review as its sheet shows it, on this Mac's copy of the video.
    func review(video: VideoRecord) -> TechniqueReview {
        let at = Date(timeIntervalSince1970: createdAt)
        return TechniqueReview(video: video, aspect: CGFloat(stored.aspect), range: range, depth: depth,
                               items: stored.items,
                               provenance: AIProvenance(provider: provider, model: model, task: AITask.technique.rawValue, at: at),
                               failedWindows: stored.failedWindows ?? 0, windows: stored.windows ?? 0,
                               recordID: id, focusKey: focusKey, createdAt: at)
    }
}

extension Database {
    /// Stores a finished analysis. A run over the same footage with the same
    /// length and fighter replaces the earlier one in place, so the team
    /// sees one row change, not a second analysis.
    @discardableResult
    func saveTechniqueAnalysis(_ review: TechniqueReview) throws -> TechniqueAnalysisRecord {
        let now = Date().timeIntervalSince1970
        let json = String(decoding: try JSONEncoder().encode(review.stored), as: UTF8.self)
        let same = try fetchTechniqueAnalyses(videoID: review.video.id).first { record in
            guard record.depth == review.depth, record.focusKey == review.focusKey else { return false }
            switch (record.range, review.range) {
            case (nil, nil): return true
            case (let old?, let new?):
                return abs(old.lowerBound - new.lowerBound) <= TechniqueReview.sameRange
                    && abs(old.upperBound - new.upperBound) <= TechniqueReview.sameRange
            default: return false
            }
        }
        var record = TechniqueAnalysisRecord(id: same?.id ?? 0, videoID: review.video.id,
                                             key: same?.key ?? UUID().uuidString.lowercased(),
                                             range: review.range, depth: review.depth, focusKey: review.focusKey,
                                             stored: review.stored, provider: review.provenance?.provider,
                                             model: review.provenance?.model, createdAt: now, updatedAt: now)
        let values: [SQLValue] = [
            review.range.map { .real($0.lowerBound) } ?? .null, review.range.map { .real($0.upperBound) } ?? .null,
            .text(review.depth.rawValue), review.focusKey.map(SQLValue.text) ?? .null, .text(json),
            record.provider.map(SQLValue.text) ?? .null, record.model.map(SQLValue.text) ?? .null, .real(now), .real(now)
        ]
        if let same {
            try connection.execute("""
                UPDATE technique_analyses SET range_start = ?, range_end = ?, depth = ?, focus_key = ?, review_json = ?,
                    provider = ?, model = ?, created_at = ?, updated_at = ? WHERE id = ?
                """, values + [.integer(same.id)])
        } else {
            try connection.execute("""
                INSERT INTO technique_analyses(video_id, analysis_key, range_start, range_end, depth, focus_key,
                    review_json, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.integer(record.videoID), .text(record.key)] + values)
            record.id = connection.lastInsertRowID
        }
        return record
    }

    /// The user's edits in the review sheet. False when the row is gone
    /// (deleted here or by a teammate).
    @discardableResult
    func updateTechniqueAnalysis(id: Int64, items: [TechniqueReview.Item]) throws -> Bool {
        guard var stored = try fetchTechniqueAnalysis(id: id)?.stored else { return false }
        guard stored.items != items else { return true }
        stored.items = items
        let json = String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
        try connection.execute("UPDATE technique_analyses SET review_json = ?, updated_at = ? WHERE id = ?",
                               [.text(json), .real(Date().timeIntervalSince1970), .integer(id)])
        return true
    }

    /// Newest first.
    func fetchTechniqueAnalyses(videoID: Int64) throws -> [TechniqueAnalysisRecord] {
        try connection.query("SELECT * FROM technique_analyses WHERE video_id = ? ORDER BY created_at DESC, id DESC",
                             [.integer(videoID)]).compactMap(Self.techniqueAnalysisRecord)
    }

    func fetchTechniqueAnalysis(id: Int64) throws -> TechniqueAnalysisRecord? {
        try connection.query("SELECT * FROM technique_analyses WHERE id = ?", [.integer(id)])
            .first.flatMap(Self.techniqueAnalysisRecord)
    }

    func deleteTechniqueAnalysis(id: Int64) throws {
        try connection.execute("DELETE FROM technique_analyses WHERE id = ?", [.integer(id)])
    }

    /// Nil for a row this build cannot read (a newer app's shape, or a
    /// damaged pull); it is logged and left alone.
    private nonisolated static func techniqueAnalysisRecord(_ row: [String: SQLValue]) -> TechniqueAnalysisRecord? {
        let id = row["id"]?.intValue ?? 0
        guard let depth = TechniqueAnalysis.Depth(rawValue: row["depth"]?.stringValue ?? ""),
              let stored = try? JSONDecoder().decode(TechniqueReview.Stored.self,
                                                     from: Data((row["review_json"]?.stringValue ?? "").utf8)) else {
            ErrorLog.record("Technique analysis", "Skipped unreadable saved analysis \(id)")
            return nil
        }
        var range: ClosedRange<Double>?
        if let start = row["range_start"]?.doubleValue, let end = row["range_end"]?.doubleValue, end >= start {
            range = start...end
        }
        return TechniqueAnalysisRecord(id: id, videoID: row["video_id"]?.intValue ?? 0,
                                       key: row["analysis_key"]?.stringValue ?? "", range: range, depth: depth,
                                       focusKey: row["focus_key"]?.stringValue, stored: stored,
                                       provider: row["provider"]?.stringValue, model: row["model"]?.stringValue,
                                       createdAt: row["created_at"]?.doubleValue ?? 0,
                                       updatedAt: row["updated_at"]?.doubleValue ?? 0)
    }
}
