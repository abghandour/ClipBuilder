import Foundation

nonisolated enum PublishQueueError: LocalizedError {
    case notEditable
    var errorDescription: String? {
        switch self {
        case .notEditable: "This post has already started or finished, so it can no longer be changed."
        }
    }
}

/// The posts waiting to go out, in a database of its own beside the profile
/// libraries: posts leave whichever profile is open. Each channel keeps its
/// own (`publish_queue.db`, `publish_queue.beta.db`). The videos are copies
/// under `publish_queue/<id>/`; on APFS a copy takes no extra space.
///
/// Every change of state names the states it may leave from, so a click and
/// the scheduler can never both win.
actor PublishQueue {
    private let connection: SQLiteConnection
    let mediaFolder: URL
    /// Cancels this process is still waiting on.
    private var cancelling: Set<String> = []

    static func databaseURL(in folder: URL, channel: AppChannel = .current) -> URL {
        folder.appendingPathComponent(channel == .beta ? "publish_queue.beta.db" : "publish_queue.db")
    }

    /// `home` names this Mac and folder. A queue that last lived somewhere
    /// else is a copy: its posts may also be waiting there, so all of them
    /// wait for the user instead of going out twice.
    init(url: URL, home: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        mediaFolder = url.deletingPathExtension()
        connection = try SQLiteConnection(path: url.path)
        try connection.execute("PRAGMA busy_timeout=5000")
        try connection.executeScript("""
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS posts (
            id TEXT PRIMARY KEY,
            platform TEXT NOT NULL,
            account_name TEXT NOT NULL,
            account_id TEXT NOT NULL,
            profile_name TEXT NOT NULL,
            generated_video_id INTEGER,
            title TEXT NOT NULL,
            caption TEXT NOT NULL,
            cover_time REAL,
            share_to_feed INTEGER NOT NULL,
            duration REAL NOT NULL,
            due_at REAL NOT NULL,
            state TEXT NOT NULL,
            attention TEXT,
            message TEXT,
            attempts INTEGER NOT NULL DEFAULT 0,
            next_attempt_at REAL,
            late_approved INTEGER NOT NULL DEFAULT 0,
            container_id TEXT,
            publish_started_at REAL,
            media_id TEXT,
            permalink TEXT,
            posted_at REAL,
            recorded INTEGER NOT NULL DEFAULT 0
        );
        """)
        let columns = try connection.columnNames(of: "posts")
        for (name, type) in [("headline", "TEXT NOT NULL DEFAULT ''"), ("made_for_kids", "INTEGER NOT NULL DEFAULT 0"),
                             ("altered", "INTEGER NOT NULL DEFAULT 0")] where !columns.contains(name) {
            try connection.execute("ALTER TABLE posts ADD COLUMN \(name) \(type)")
        }
        try connection.transaction { [connection] in
            let saved = try connection.query("SELECT value FROM meta WHERE key = 'home'").first?["value"]?.stringValue
            if let saved, saved != home {
                try connection.execute("""
                    UPDATE posts SET state = 'attention', attention = 'moved',
                        message = 'This schedule was copied from another folder or Mac. Check that the post is not also waiting there.'
                    WHERE state IN ('scheduled', 'uploading', 'handed', 'cancelling')
                    """)
            }
            try connection.execute("INSERT OR REPLACE INTO meta (key, value) VALUES ('home', ?)", [.text(home)])
        }
    }

    func videoURL(_ id: String) -> URL {
        mediaFolder.appendingPathComponent(id, isDirectory: true).appendingPathComponent("video.mp4")
    }

    // MARK: - Reading

    func posts() throws -> [ScheduledPost] {
        try connection.query("SELECT * FROM posts ORDER BY due_at, id").compactMap(Self.post)
    }

    func post(_ id: String) throws -> ScheduledPost? {
        try connection.query("SELECT * FROM posts WHERE id = ?", [.text(id)]).first.flatMap(Self.post)
    }

    // MARK: - The user's changes

    /// Copies the video first: a row always has its file.
    func add(_ post: ScheduledPost, video: URL) throws {
        let destination = videoURL(post.id)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try FileManager.default.copyItem(at: video, to: destination)
            try connection.execute("""
                INSERT INTO posts (id, platform, account_name, account_id, profile_name, generated_video_id, title,
                                   caption, cover_time, share_to_feed, duration, due_at, state, late_approved,
                                   headline, made_for_kids, altered)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'scheduled', ?, ?, ?, ?)
                """, [.text(post.id), .text(post.platform.rawValue), .text(post.accountName), .text(post.accountID),
                      .text(post.profileName), post.generatedVideoID.map(SQLValue.integer) ?? .null, .text(post.title),
                      .text(post.caption), post.coverTime.map(SQLValue.real) ?? .null,
                      .integer(post.shareToFeed ? 1 : 0), .real(post.duration), .real(post.dueAt.timeIntervalSince1970),
                      .integer(post.lateApproved ? 1 : 0), .text(post.headline),
                      .integer(post.madeForKids ? 1 : 0), .integer(post.altered ? 1 : 0)])
        } catch {
            deleteVideo(post.id)
            throw error
        }
    }

    /// A new time or caption is a fresh approval: attempts start over. A
    /// video already on YouTube keeps its id, and is changed there.
    func reschedule(_ post: ScheduledPost) throws {
        try changeOrThrow("""
            UPDATE posts SET caption = ?, headline = ?, made_for_kids = ?, altered = ?, due_at = ?, state = 'scheduled', attention = NULL, message = NULL,
                attempts = 0, next_attempt_at = NULL, late_approved = 0, container_id = CASE platform WHEN 'youtube' THEN container_id END,
                publish_started_at = NULL
            WHERE id = ? AND state IN ('scheduled', 'attention', 'handed')
            """, [.text(post.caption), .text(post.headline), .integer(post.madeForKids ? 1 : 0),
                  .integer(post.altered ? 1 : 0), .real(post.dueAt.timeIntervalSince1970), .text(post.id)])
    }

    func postNow(_ id: String, now: Date) throws {
        try changeOrThrow("""
            UPDATE posts SET due_at = MIN(due_at, ?), state = 'scheduled', attention = NULL, message = NULL,
                attempts = 0, next_attempt_at = NULL, late_approved = 1, container_id = CASE platform WHEN 'youtube' THEN container_id END,
                publish_started_at = NULL
            WHERE id = ? AND state IN ('scheduled', 'attention', 'handed')
            """, [.real(now.timeIntervalSince1970), .text(id)])
    }

    /// Nothing else may touch the post until `finishCancel` or `hold`.
    /// Returns it as saved: the list on screen may be behind.
    func beginCancel(_ id: String) throws -> ScheduledPost {
        try changeOrThrow("""
            UPDATE posts SET state = 'cancelling', attention = NULL, message = NULL
            WHERE id = ? AND state IN ('scheduled', 'attention', 'handed')
            """, [.text(id)])
        guard let post = try post(id) else { throw PublishQueueError.notEditable }
        cancelling.insert(id)
        return post
    }

    /// Another copy of the app may have taken the cancel for a cut-off one.
    func finishCancel(_ id: String) throws {
        cancelling.remove(id)
        try changeOrThrow("""
            UPDATE posts SET state = 'cancelled', attention = NULL, message = NULL
            WHERE id = ? AND (state = 'cancelling' OR (state = 'attention' AND message = ?))
            """, [.text(id), .text(PublishRunner.notCancelled)])
        deleteVideo(id)
    }

    /// After an unclear answer, the user found the post on the account.
    func markPosted(_ id: String, now: Date) throws {
        try changeOrThrow("""
            UPDATE posts SET state = 'posted', attention = NULL, message = NULL,
                posted_at = COALESCE(publish_started_at, ?)
            WHERE id = ? AND state = 'attention'
            """, [.real(now.timeIntervalSince1970), .text(id)])
        deleteVideo(id)
    }

    /// Takes a finished post, or one waiting for the user, off the list;
    /// nothing changes on the platform.
    func remove(_ id: String) throws {
        try changeOrThrow("DELETE FROM posts WHERE id = ? AND state IN ('posted', 'cancelled', 'attention')", [.text(id)])
        deleteVideo(id)
    }

    // MARK: - The scheduler's changes

    /// Uploads cut off by a quit or crash go back in line. Nothing of them
    /// was public. A cancel cut off the same way asks again.
    func returnInterrupted() throws {
        for post in try posts() where post.state == .cancelling && !cancelling.contains(post.id) {
            _ = try hold(post, from: .cancelling, .stopped, message: PublishRunner.notCancelled)
        }
        try connection.execute("""
            UPDATE posts SET state = 'scheduled', next_attempt_at = NULL,
                container_id = CASE platform WHEN 'youtube' THEN container_id END
            WHERE state = 'uploading'
            """)
    }

    /// False when the post has been given another time since it was read.
    func claim(_ post: ScheduledPost) throws -> Bool {
        try change("""
            UPDATE posts SET state = 'uploading', attempts = attempts + 1, next_attempt_at = NULL, message = NULL
            WHERE id = ? AND state = 'scheduled' AND ABS(due_at - ?) < 0.5
            """, [.text(post.id), .real(post.dueAt.timeIntervalSince1970)])
    }

    /// What the upload produced, so that a stop does not lose track of it.
    func saveContainer(_ id: String, containerID: String) throws {
        _ = try change("UPDATE posts SET container_id = ? WHERE id = ? AND state = 'uploading'",
                       [.text(containerID), .text(id)])
    }

    /// Saved before the publish call: a post found in this state later may
    /// already be public.
    func beginPublishing(_ id: String, containerID: String, now: Date) throws -> Bool {
        try change("""
            UPDATE posts SET state = 'publishing', container_id = ?, publish_started_at = ?
            WHERE id = ? AND state = 'uploading'
            """, [.text(containerID), .real(now.timeIntervalSince1970), .text(id)])
    }

    /// With a `publishAt`, the platform holds the post until then. The copy
    /// stays until it is public: it may have to be uploaded again. False when
    /// the user changed or cancelled the post meanwhile.
    @discardableResult
    func finish(_ id: String, _ result: PublishedPost, now: Date) throws -> Bool {
        if let date = result.publishAt {
            return try change("""
                UPDATE posts SET state = 'handed', attention = NULL, message = NULL, media_id = ?, permalink = ?,
                    due_at = ?, next_attempt_at = NULL
                WHERE id = ? AND state IN ('publishing', 'handed')
                """, [result.mediaID.map(SQLValue.text) ?? .null, result.permalink.map(SQLValue.text) ?? .null,
                      .real(date.timeIntervalSince1970), .text(id)])
        }
        let changed = try change("""
            UPDATE posts SET state = 'posted', attention = NULL, message = NULL, media_id = ?, permalink = ?, posted_at = ?
            WHERE id = ? AND (state IN ('publishing', 'handed', 'cancelling') OR (state = 'attention' AND message = ?))
            """, [result.mediaID.map(SQLValue.text) ?? .null, result.permalink.map(SQLValue.text) ?? .null,
                  .real(now.timeIntervalSince1970), .text(id), .text(PublishRunner.notCancelled)])
        cancelling.remove(id)
        if changed { deleteVideo(id) }
        return changed
    }

    /// Looks at a handed post again later.
    func recheck(_ id: String, at date: Date) throws {
        _ = try change("UPDATE posts SET next_attempt_at = ? WHERE id = ? AND state = 'handed'",
                       [.real(date.timeIntervalSince1970), .text(id)])
    }

    func retry(_ id: String, at date: Date, message: String) throws {
        _ = try change("""
            UPDATE posts SET state = 'scheduled', next_attempt_at = ?, message = ?,
                container_id = CASE platform WHEN 'youtube' THEN container_id END
            WHERE id = ? AND state IN ('uploading', 'publishing')
            """, [.real(date.timeIntervalSince1970), .text(message), .text(id)])
    }

    /// False when the post is no longer as it was read: the user got there first.
    func hold(_ post: ScheduledPost, from state: ScheduledPost.State, _ reason: ScheduledPost.Attention,
              message: String) throws -> Bool {
        if state == .cancelling { cancelling.remove(post.id) }
        return try change("""
            UPDATE posts SET state = 'attention', attention = ?, message = ?
            WHERE id = ? AND state = ? AND ABS(due_at - ?) < 0.5 AND late_approved = ?
            """, [.text(reason.rawValue), .text(message), .text(post.id), .text(state.rawValue),
                  .real(post.dueAt.timeIntervalSince1970), .integer(post.lateApproved ? 1 : 0)])
    }

    func markRecorded(_ id: String) throws {
        try connection.execute("UPDATE posts SET recorded = 1 WHERE id = ?", [.text(id)])
    }

    // MARK: - Helpers

    private func change(_ sql: String, _ values: [SQLValue]) throws -> Bool {
        try connection.execute(sql, values)
        return (try connection.query("SELECT changes() AS n").first?["n"]?.intValue ?? 0) > 0
    }

    private func changeOrThrow(_ sql: String, _ values: [SQLValue]) throws {
        guard try change(sql, values) else { throw PublishQueueError.notEditable }
    }

    private func deleteVideo(_ id: String) {
        try? FileManager.default.removeItem(at: mediaFolder.appendingPathComponent(id, isDirectory: true))
    }

    private static func post(_ row: SQLRow) -> ScheduledPost? {
        func date(_ key: String) -> Date? { row[key]?.doubleValue.map(Date.init(timeIntervalSince1970:)) }
        guard let id = row["id"]?.stringValue,
              let platform = row["platform"]?.stringValue.flatMap(ScheduledPost.Platform.init),
              let state = row["state"]?.stringValue.flatMap(ScheduledPost.State.init),
              let dueAt = date("due_at") else { return nil }
        return ScheduledPost(
            id: id, platform: platform,
            accountName: row["account_name"]?.stringValue ?? "", accountID: row["account_id"]?.stringValue ?? "",
            profileName: row["profile_name"]?.stringValue ?? "", generatedVideoID: row["generated_video_id"]?.intValue,
            title: row["title"]?.stringValue ?? "", caption: row["caption"]?.stringValue ?? "",
            coverTime: row["cover_time"]?.doubleValue, shareToFeed: row["share_to_feed"]?.boolValue ?? true,
            duration: row["duration"]?.doubleValue ?? 0, dueAt: dueAt, state: state,
            attention: row["attention"]?.stringValue.flatMap(ScheduledPost.Attention.init),
            message: row["message"]?.stringValue, attempts: Int(row["attempts"]?.intValue ?? 0),
            nextAttemptAt: date("next_attempt_at"), lateApproved: row["late_approved"]?.boolValue ?? false,
            containerID: row["container_id"]?.stringValue, publishStartedAt: date("publish_started_at"),
            mediaID: row["media_id"]?.stringValue, permalink: row["permalink"]?.stringValue,
            postedAt: date("posted_at"), recorded: row["recorded"]?.boolValue ?? false,
            headline: row["headline"]?.stringValue ?? "", madeForKids: row["made_for_kids"]?.boolValue ?? false,
            altered: row["altered"]?.boolValue ?? false)
    }
}

/// Held by the one process that may post from a queue. The system drops it
/// when that process ends, however it ends.
nonisolated final class PublishQueueLock: Sendable {
    private let descriptor: Int32

    init?(queue: URL) {
        let path = queue.deletingPathExtension().appendingPathExtension("lock").path
        descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
    }

    deinit { close(descriptor) }
}
