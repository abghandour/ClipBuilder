import Foundation

/// Nano's saved passages by mood. Local to this Mac (not in Team Sync).
extension Database {
    func nanoPicks(videoID: Int64) throws -> [NanoSavedPicks] {
        try connection.query("SELECT * FROM nano_passage_picks WHERE video_id = ? ORDER BY id", [.integer(videoID)]).compactMap { row in
            guard let mood = (row["mood"]?.stringValue).flatMap(NanoMood.init),
                  let data = row["passages"]?.stringValue?.data(using: .utf8),
                  let passages = try? JSONDecoder().decode([NanoSavedPicks.Passage].self, from: data) else { return nil }
            return NanoSavedPicks(mood: mood, target: row["target"]?.doubleValue ?? 0,
                                  transcript: row["transcript"]?.stringValue ?? "", passages: passages)
        }
    }

    /// Adds to what is saved for the same mood and about the same length.
    /// Picks from an earlier transcription of the video are dropped.
    /// `added`: how many passages were new.
    @discardableResult
    func addNanoPicks(videoID: Int64, transcript: String, _ new: [NanoSavedPicks]) throws -> (picks: [NanoSavedPicks], added: Int) {
        try connection.transaction {
            var added = 0
            try connection.execute("DELETE FROM nano_passage_picks WHERE video_id = ? AND transcript <> ?",
                                   [.integer(videoID), .text(transcript)])
            for picks in new where picks.transcript == transcript {
                let old = NanoPickRules.saved(try nanoPicks(videoID: videoID), mood: picks.mood, transcript: transcript, target: picks.target)
                // Merged into nothing the first time too: one answer can repeat a passage.
                let base = old ?? NanoSavedPicks(mood: picks.mood, target: picks.target, transcript: transcript, passages: [])
                let saved = NanoPickRules.merged(base, with: picks.passages)
                added += saved.passages.count - base.passages.count
                let json = String(decoding: try JSONEncoder().encode(saved.passages), as: UTF8.self)
                try connection.execute("""
                    INSERT INTO nano_passage_picks (video_id, mood, target, transcript, passages) VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(video_id, mood, target) DO UPDATE SET transcript = excluded.transcript, passages = excluded.passages
                    """, [.integer(videoID), .text(saved.mood.rawValue), .real(saved.target), .text(transcript), .text(json)])
            }
            return (try nanoPicks(videoID: videoID), added)
        }
    }
}
