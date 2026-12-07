import CoreGraphics
import Foundation

/// A user's fix to who is who in fight footage. Shared with the team
/// (`SyncTable` "fighter_bindings").
nonisolated struct FighterBindingRecord: Identifiable, Equatable, Sendable {
    var id: Int64 = 0
    var videoID: Int64
    var key: String
    var time: Double
    /// 0…1 of the frame, top-left origin.
    var point: CGPoint
    var personKey: String
    var createdAt: Double

    var fix: FighterTracks.Fix { FighterTracks.Fix(time: time, point: point, key: personKey) }
}

extension Database {
    /// Oldest first: applied in this order, the newest fix wins.
    func fetchFighterBindings(videoID: Int64) throws -> [FighterBindingRecord] {
        try connection.query("SELECT * FROM fighter_bindings WHERE video_id = ? ORDER BY created_at, id",
                             [.integer(videoID)]).map { row in
            FighterBindingRecord(id: row["id"]?.intValue ?? 0, videoID: row["video_id"]?.intValue ?? 0,
                                 key: row["binding_key"]?.stringValue ?? "", time: row["at_time"]?.doubleValue ?? 0,
                                 point: CGPoint(x: row["x"]?.doubleValue ?? 0, y: row["y"]?.doubleValue ?? 0),
                                 personKey: row["person_key"]?.stringValue ?? "",
                                 createdAt: row["created_at"]?.doubleValue ?? 0)
        }
    }

    /// Adds fixes for one video at one moment, in one transaction.
    func saveFighterBindings(videoID: Int64, fixes: [FighterTracks.Fix]) throws {
        let now = Date().timeIntervalSince1970
        try connection.transaction { [connection] in
            for fix in fixes {
                try connection.execute("""
                    INSERT INTO fighter_bindings(video_id, binding_key, at_time, x, y, person_key, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, [.integer(videoID), .text(UUID().uuidString.lowercased()), .real(fix.time),
                          .real(Double(fix.point.x)), .real(Double(fix.point.y)), .text(fix.key), .real(now)])
            }
        }
    }

    /// Removes every fix of a video, for the whole team.
    func deleteFighterBindings(videoID: Int64) throws {
        try connection.execute("DELETE FROM fighter_bindings WHERE video_id = ?", [.integer(videoID)])
    }
}
