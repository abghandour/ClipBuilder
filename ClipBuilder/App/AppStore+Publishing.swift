import Foundation

/// Scheduling reels for later; `PublishScheduler` sends them
/// (docs/Scheduled-Posting-Plan.md).
extension AppStore {
    /// Why this reel cannot be scheduled as set, or nil. Files are checked
    /// in `scheduleReel`.
    func scheduleProblem(video: GeneratedVideoRecord, caption: String, account: IGAccountRecord?,
                         dueAt: Date, now: Date = Date()) -> String? {
        guard let account, let connection = settings.instagram.connection(for: account.username) else {
            return "Connect an Instagram account first."
        }
        if video.qualityReport?.verdict == .blocked {
            return "This reel's file can't be posted. Make it again."
        }
        if dueAt <= now { return "Choose a time in the future." }
        return PublishRules.captionProblem(caption) ?? PublishRules.tokenProblem(connection, dueAt: dueAt)
    }

    /// The next reel in this language starts on the same account.
    func rememberPublishAccount(_ username: String, language: String?) {
        guard let language, activeProfile.instagramAccountByLanguage?[language] != username else { return }
        activeProfile.instagramAccountByLanguage = (activeProfile.instagramAccountByLanguage ?? [:]).merging([language: username]) { $1 }
        saveActiveProfile()
    }

    func scheduleReel(video: GeneratedVideoRecord, caption: String, shareToFeed: Bool,
                      account: IGAccountRecord, dueAt: Date) async throws {
        if let problem = scheduleProblem(video: video, caption: caption, account: account, dueAt: dueAt) {
            throw InstagramError.fetchFailed(problem)
        }
        guard let connection = settings.instagram.connection(for: account.username) else { return }
        try await addPost(ScheduledPost(
            id: UUID().uuidString, platform: .instagram, accountName: account.username,
            accountID: connection.igUserID, profileName: activeProfile.profileName, generatedVideoID: video.id,
            title: video.filename, caption: caption,
            coverTime: video.coverTime.map { min($0, max(0, video.duration - 0.1)) },
            shareToFeed: shareToFeed, duration: video.duration, dueAt: dueAt), video: video) { size in
                PublishRules.fileProblem(duration: video.duration, size: size)
            }
    }

    func youTubeProblem(video: GeneratedVideoRecord, title: String, description: String,
                        dueAt: Date?, now: Date = Date()) -> String? {
        if youTube.channel(profile: activeProfile.profileName) == nil { return "Connect YouTube first." }
        if video.qualityReport?.verdict == .blocked {
            return "This reel's file can't be posted. Make it again."
        }
        if let dueAt, dueAt <= now { return "Choose a time in the future." }
        return PublishRules.youTubeProblem(title: title, description: description)
    }

    /// Uploads to YouTube right away; it goes public at `dueAt`, or at once.
    func postToYouTube(video: GeneratedVideoRecord, title: String, description: String, madeForKids: Bool,
                       altered: Bool, dueAt: Date?) async throws {
        if let problem = youTubeProblem(video: video, title: title, description: description, dueAt: dueAt) {
            throw YouTubeError.api(problem)
        }
        let profile = activeProfile.profileName
        guard let channel = youTube.channel(profile: profile) else { throw YouTubeError.reconnect }
        try await addPost(ScheduledPost(
            id: UUID().uuidString, platform: .youtube, accountName: channel.title, accountID: channel.id,
            profileName: profile, generatedVideoID: video.id, title: video.filename, caption: description,
            shareToFeed: true, duration: video.duration, dueAt: dueAt ?? Date(), lateApproved: dueAt == nil,
            headline: title.trimmingCharacters(in: .whitespacesAndNewlines),
            madeForKids: madeForKids, altered: altered), video: video) { size in
                size > 0 ? nil : "The video file is missing or empty."
            }
    }

    private func addPost(_ post: ScheduledPost, video: GeneratedVideoRecord,
                         problem: (Int64) -> String?) async throws {
        // An export that lives on Drive is brought to this Mac first.
        let lease = try await DriveMediaResolver.shared.acquire(video.url)
        defer { withExtendedLifetime(lease) {} }
        // Closing the sheet during a download calls the post off.
        try Task.checkCancellation()
        let attributes = try? FileManager.default.attributesOfItem(atPath: video.url.path)
        if let problem = problem((attributes?[.size] as? NSNumber)?.int64Value ?? 0) {
            throw InstagramError.fetchFailed(problem)
        }
        try await publishing.schedule(post, video: video.url)
        logEvent("publishing", "\(post.platform.name): \(video.filename) for \(post.dueAt.formatted(date: .abbreviated, time: .shortened)) to \(post.accountLabel)")
    }

    /// The library's side of a post that went out: the Published mark and
    /// the edit traits its numbers are learned from. False to try again.
    func recordPostedReel(_ post: ScheduledPost) async -> Bool {
        guard activeProfile.profileName == post.profileName, let database else { return false }
        guard let videoID = post.generatedVideoID, let mediaID = post.mediaID ?? post.containerID.flatMap({ post.platform == .youtube ? $0 : nil })
        else { return true }
        do {
            try await database.recordPostedReel(videoID: videoID, platform: post.platform, mediaID: mediaID,
                                                accountName: post.accountName, postedAt: post.postedAt)
            return true
        } catch {
            return false
        }
    }

    func recordScheduledPost(videoID: Int64, mediaID: String, account: String, profile: String) async -> Bool {
        guard activeProfile.profileName == profile, let database else { return false }
        let generation = profileGeneration
        let projectID = activeProjectID
        do {
            try await database.markGeneratedVideoPublished(id: videoID, instagramMediaID: mediaID)
            try? await saveMissingTraits(videoID: videoID, database: database)
            let refreshed = try await database.fetchGeneratedVideos(projectID: projectID)
            if generation == profileGeneration, projectID == activeProjectID { generatedVideos = refreshed }
        } catch {
            return false
        }
        if generation == profileGeneration, igAccounts.contains(where: { $0.username == account }) {
            refreshInstagram(username: account)
        }
        return true
    }

    private func saveMissingTraits(videoID: Int64, database: Database) async throws {
        guard try await database.fetchGeneratedTraits()[videoID] == nil,
              let video = try await database.fetchGeneratedVideos().first(where: { $0.id == videoID }),
              let data = video.timelineJSON.data(using: .utf8),
              let document = try? JSONDecoder().decode(TimelineDocument.self, from: data) else { return }
        let scenes = try await database.fetchScenes(ids: Set(document.videoTrack.compactMap(\.sceneID)))
        try await database.saveGeneratedTraits(videoID: videoID, traits: .derive(document: document, scenes: scenes))
    }
}
