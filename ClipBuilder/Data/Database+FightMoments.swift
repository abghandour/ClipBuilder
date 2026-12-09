import Foundation

/// Fight Moments: the highlight moments found in a fight video. Local to
/// this Mac (not in Team Sync); a new search replaces the video's list.
extension Database {
    func fetchFightMoments(videoID: Int64) throws -> [FightMoment] {
        try connection.query("SELECT * FROM fight_moments WHERE video_id = ? ORDER BY rank, id",
                             [.integer(videoID)]).map(Self.fightMoment)
    }

    /// Replaces the video's moments with `drafts`, ranked in the order given.
    @discardableResult
    func replaceFightMoments(videoID: Int64, drafts: [FightMoments.Draft], provider: String?, model: String?,
                             actionsKey: String? = nil) throws -> [FightMoment] {
        try connection.transaction {
            try connection.execute("DELETE FROM fight_moments WHERE video_id = ?", [.integer(videoID)])
            for (index, draft) in drafts.enumerated() {
                let ids = String(data: try JSONEncoder().encode(draft.eventIDs), encoding: .utf8) ?? "[]"
                try connection.execute("""
                    INSERT INTO fight_moments (video_id, rank, start_time, end_time, score, kind, title, reason,
                        action_signal, crowd_signal, commentary_signal, event_ids, judged, provider, model, actions_key)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .integer(Int64(index + 1)), .real(draft.start), .real(draft.end),
                          .real(draft.score), .text(draft.kind), .text(draft.title), .text(draft.reason),
                          .real(draft.action), .real(draft.crowd), .real(draft.commentary), .text(ids),
                          .integer(draft.judged ? 1 : 0),
                          draft.judged ? provider.map(SQLValue.text) ?? .null : .null,
                          draft.judged ? model.map(SQLValue.text) ?? .null : .null,
                          actionsKey.map(SQLValue.text) ?? .null])
            }
            return try fetchFightMoments(videoID: videoID)
        }
    }

    private nonisolated static func fightMoment(_ row: [String: SQLValue]) -> FightMoment {
        let ids = (row["event_ids"]?.stringValue).flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([Int64].self, from: $0) } ?? []
        return FightMoment(id: row["id"]?.intValue ?? 0,
                           videoID: row["video_id"]?.intValue ?? 0,
                           rank: Int(row["rank"]?.intValue ?? 0),
                           start: row["start_time"]?.doubleValue ?? 0,
                           end: row["end_time"]?.doubleValue ?? 0,
                           score: row["score"]?.doubleValue ?? 0,
                           kind: row["kind"]?.stringValue ?? "other",
                           title: row["title"]?.stringValue ?? "",
                           reason: row["reason"]?.stringValue ?? "",
                           action: row["action_signal"]?.doubleValue ?? 0,
                           crowd: row["crowd_signal"]?.doubleValue ?? 0,
                           commentary: row["commentary_signal"]?.doubleValue ?? 0,
                           eventIDs: ids,
                           judged: (row["judged"]?.intValue ?? 0) != 0,
                           provider: row["provider"]?.stringValue,
                           model: row["model"]?.stringValue,
                           actionsKey: row["actions_key"]?.stringValue)
    }
}
