import Foundation

/// Faces seen in each source video (`SourceFaces`), cached on this Mac.
extension Database {
    func sourceFaceTrack(videoID: Int64, fingerprint: String) throws -> SourceFaceTrack? {
        guard let row = try connection.query(
            "SELECT track_json FROM source_faces WHERE video_id = ? AND fingerprint = ? AND version = ?",
            [.integer(videoID), .text(fingerprint), .integer(Int64(SourceFaceTrack.version))]).first,
              let json = row["track_json"]?.stringValue else { return nil }
        return try? JSONDecoder().decode(SourceFaceTrack.self, from: Data(json.utf8))
    }

    /// `pieces` added to the track saved now (a fresh one when the saved one
    /// is for another file or version), saved and returned; read and written
    /// in one actor turn, so concurrent measurements of one video all stay.
    func mergeSourceFaceTrack(_ pieces: [SourceFaceTrack.Piece], videoID: Int64, fingerprint: String) throws -> SourceFaceTrack {
        var track = try sourceFaceTrack(videoID: videoID, fingerprint: fingerprint) ?? SourceFaceTrack()
        for piece in pieces { track = track.adding(piece.samples, over: piece.range) }
        try saveSourceFaceTrack(track, videoID: videoID, fingerprint: fingerprint)
        return track
    }

    func saveSourceFaceTrack(_ track: SourceFaceTrack, videoID: Int64, fingerprint: String) throws {
        let json = String(decoding: try JSONEncoder().encode(track), as: UTF8.self)
        try connection.execute("""
            INSERT INTO source_faces(video_id, fingerprint, version, track_json, updated_at)
            VALUES (?, ?, ?, ?, datetime('now'))
            ON CONFLICT(video_id) DO UPDATE SET fingerprint = excluded.fingerprint, version = excluded.version,
                track_json = excluded.track_json, updated_at = excluded.updated_at
            """, [.integer(videoID), .text(fingerprint), .integer(Int64(SourceFaceTrack.version)), .text(json)])
    }
}
