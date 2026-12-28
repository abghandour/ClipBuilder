import Foundation

/// One export that went out to one platform.
nonisolated struct PostedReel: Sendable, Hashable {
    var videoID: Int64
    var platform: ScheduledPost.Platform
    var mediaID: String
    var accountName: String?
    var postedAt: Date?
    var title: String
}

/// Which exports were posted where (docs/Social-Menu-Plan.md). Local: like
/// `generated_videos`, it is not synced.
extension Database {
    nonisolated static let postedReelsSchema = """
    CREATE TABLE IF NOT EXISTS generated_video_posts (
        platform TEXT NOT NULL,
        media_id TEXT NOT NULL,
        generated_video_id INTEGER NOT NULL REFERENCES generated_videos(id) ON DELETE CASCADE,
        account_name TEXT,
        posted_at REAL,
        PRIMARY KEY (platform, media_id)
    );
    """

    /// Posts from before the table, which kept only the latest Instagram one.
    nonisolated static let postedReelsBackfill = """
        INSERT OR IGNORE INTO generated_video_posts (platform, media_id, generated_video_id)
        SELECT 'instagram', instagram_media_id, id FROM generated_videos WHERE instagram_media_id IS NOT NULL
        """

    func recordPostedReel(videoID: Int64, platform: ScheduledPost.Platform, mediaID: String,
                          accountName: String?, postedAt: Date?) throws {
        try connection.execute("""
            INSERT INTO generated_video_posts (platform, media_id, generated_video_id, account_name, posted_at)
            SELECT ?1, ?2, id, ?4, ?5 FROM generated_videos WHERE id = ?3
            ON CONFLICT(platform, media_id) DO UPDATE SET
                account_name = COALESCE(excluded.account_name, account_name), posted_at = COALESCE(excluded.posted_at, posted_at)
            """, [.text(platform.rawValue), .text(mediaID), .integer(videoID), accountName.map(SQLValue.text) ?? .null,
                  postedAt.map { .real($0.timeIntervalSince1970) } ?? .null])
    }

    /// Newest first; a deleted export keeps its posts.
    func fetchPostedReels() throws -> [PostedReel] {
        try connection.query("""
            SELECT p.*, g.path FROM generated_video_posts p JOIN generated_videos g ON g.id = p.generated_video_id
            ORDER BY COALESCE(p.posted_at, 0) DESC, p.generated_video_id DESC
            """).compactMap { row in
            guard let platform = row["platform"]?.stringValue.flatMap(ScheduledPost.Platform.init),
                  let mediaID = row["media_id"]?.stringValue, let videoID = row["generated_video_id"]?.intValue else { return nil }
            return PostedReel(videoID: videoID, platform: platform, mediaID: mediaID,
                              accountName: row["account_name"]?.stringValue,
                              postedAt: row["posted_at"]?.doubleValue.map(Date.init(timeIntervalSince1970:)),
                              title: ((row["path"]?.stringValue ?? "") as NSString).lastPathComponent)
        }
    }
}
