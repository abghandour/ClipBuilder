import Foundation

nonisolated struct PublishedPost: Sendable, Equatable {
    var mediaID: String?
    var permalink: String?
    /// Set while the platform still holds the post back until this time.
    var publishAt: Date? = nil
}

/// One platform's posting steps. `prepare` may be repeated freely;
/// `publish` makes the post public and, unless `publishIsRepeatable`, is
/// called once per approval.
nonisolated protocol PublishTarget: Sendable {
    /// Publishing twice leaves one post, so a lost answer is simply retried.
    var publishIsRepeatable: Bool { get }
    func prepare(_ post: ScheduledPost, video: URL, log: @escaping @Sendable (String) -> Void) async throws -> String
    func publish(_ post: ScheduledPost, containerID: String,
                 log: @escaping @Sendable (String) -> Void) async throws -> PublishedPost
    /// The post as the platform shows it: public, held back until a time, or
    /// nil when it is neither. Throws when the platform cannot be asked.
    func find(_ post: ScheduledPost, containerID: String) async throws -> PublishedPost?
    /// `find`, but only when what the platform shows is what `post` asks for.
    func confirm(_ post: ScheduledPost, containerID: String) async throws -> PublishedPost?
    /// Keeps an uploaded post from going public. False when it already is.
    func withdraw(_ post: ScheduledPost, containerID: String) async throws -> Bool
}

nonisolated extension PublishTarget {
    func confirm(_ post: ScheduledPost, containerID: String) async throws -> PublishedPost? {
        try await find(post, containerID: containerID)
    }
}

/// Moves posts through the queue. No clock or network of its own, so the
/// tests drive it. Reads files and waits on the network, so it runs off the
/// main actor whoever calls it.
nonisolated struct PublishRunner: Sendable {
    enum Event: Sendable, Equatable {
        case started(ScheduledPost)
        case handed(ScheduledPost)
        case posted(ScheduledPost)
        case attention(ScheduledPost)
    }

    /// A platform gets this long past the set time to make a post public.
    static let handedGrace: TimeInterval = 30 * 60
    static let notCancelled = "Not cancelled yet: it may still go public at its time. Choose Cancel Post again."

    let queue: PublishQueue
    let target: @Sendable (ScheduledPost.Platform) -> any PublishTarget
    var now: @Sendable () -> Date = { Date() }
    var log: @Sendable (String) -> Void = { _ in }
    var report: @Sendable (Event) async -> Void = { _ in }

    /// Once per launch, before the first `runNext`.
    @concurrent func recover() async throws {
        try await queue.returnInterrupted()
        for post in try await queue.posts() where post.state == .publishing {
            try await settle(post, containerID: post.containerID ?? "", error: nil)
        }
    }

    /// Holds missed posts, checks handed ones and runs the first due one.
    /// Returns whether there may be more to do now.
    @concurrent func runNext() async throws -> Bool {
        for listed in try await queue.posts() {
            if listed.state == .handed { try await checkHanded(listed) }
            // Checking the ones before it takes time, and the user may have
            // changed this one meanwhile.
            guard let post = try await queue.post(listed.id), post.state == .scheduled else { continue }
            switch PublishRules.timing(post, now: now()) {
            case .wait: continue
            case .missed:
                try await hold(post, from: .scheduled, .missed, "Its time passed while the Mac was asleep or the app was closed.")
            case .due:
                guard try await queue.claim(post) else { continue }
                try await run(post.id)
                return true
            }
        }
        return false
    }

    /// Tells the platform first when it would publish by itself. False when
    /// the post is already public; it then counts as posted.
    @concurrent func cancel(_ id: String, begun: @Sendable () async -> Void = {}) async throws -> Bool {
        let post = try await queue.beginCancel(id)
        await begun()
        if post.platform.publishesByItself, let containerID = post.containerID {
            do {
                let target = target(post.platform)
                guard try await target.withdraw(post, containerID: containerID) else {
                    let shown = try? await target.find(post, containerID: containerID)
                    try await queue.finish(id, PublishedPost(mediaID: containerID, permalink: post.permalink ?? shown?.permalink),
                                           now: now())
                    return false
                }
            } catch {
                _ = try await queue.hold(post, from: .cancelling, .stopped, message: Self.notCancelled)
                throw error
            }
        }
        try await queue.finishCancel(id)
        return true
    }

    private func run(_ id: String) async throws {
        guard let post = try await queue.post(id) else { return }
        let target = target(post.platform)
        await report(.started(post))
        let containerID: String
        do {
            containerID = try await target.prepare(post, video: await queue.videoURL(id), log: log)
            try await queue.saveContainer(id, containerID: containerID)
            try Task.checkCancellation()
        } catch {
            if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled {
                try await hold(post, from: .uploading, .stopped, "You stopped it before it was posted.")
            } else {
                try await tryAgain(post, from: .uploading, error)
            }
            return
        }
        guard try await queue.beginPublishing(id, containerID: containerID, now: now()),
              let started = try await queue.post(id) else { return }
        // Stop must not cut this call short: its answer is the only proof.
        let publishing = Task.detached { [log] in
            try await target.publish(started, containerID: containerID, log: log)
        }
        do {
            try await finish(started, await { try await publishing.value }())
        } catch {
            try await settle(started, containerID: containerID, error: error)
        }
    }

    private func tryAgain(_ post: ScheduledPost, from state: ScheduledPost.State, _ error: any Error) async throws {
        guard post.attempts < PublishRules.maxAttempts else {
            try await hold(post, from: state, .failed, error.userMessage)
            return
        }
        log("\(post.platform.name) failed, trying again shortly: \(error.userMessage)")
        try await queue.retry(post.id, at: now().addingTimeInterval(PublishRules.retryDelay(attempts: post.attempts)),
                              message: error.userMessage)
    }

    /// The publish call gave no clear yes. Ask the platform; without proof
    /// the user decides, because posting again could post twice.
    private func settle(_ post: ScheduledPost, containerID: String, error: (any Error)?) async throws {
        let target = target(post.platform)
        if target.publishIsRepeatable, post.attempts < PublishRules.maxAttempts {
            try await tryAgain(post, from: .publishing, error ?? PublishInterrupted())
            return
        }
        // Detached: a Stop must not cut the question short either.
        if let found = try? await Task.detached(operation: { try await target.confirm(post, containerID: containerID) }).value {
            try await finish(post, found)
        } else if target.publishIsRepeatable {
            try await hold(post, from: .publishing, .failed,
                           "\((error ?? PublishInterrupted()).userMessage) \(post.platform.name) did not confirm the last change, so the video may still go public with its earlier settings. Reschedule or cancel it here.")
        } else {
            let detail = error.map { " (\($0.userMessage))" } ?? ""
            try await hold(post, from: .publishing, .unclear,
                           "\(post.platform.name) did not confirm this post\(detail). Check \(post.accountLabel) before posting it again.")
        }
    }

    /// Once its time has passed, asks the platform whether it went public.
    /// Offline, the question waits; it never holds up other posts.
    private func checkHanded(_ post: ScheduledPost) async throws {
        let now = now()
        guard now >= max(post.dueAt.addingTimeInterval(60), post.nextAttemptAt ?? .distantPast) else { return }
        let found: PublishedPost?
        do {
            found = try await target(post.platform).find(post, containerID: post.containerID ?? "")
        } catch {
            // Signed out for good, nobody will ever answer: the user looks.
            if [.reconnect, .otherChannel].contains(error as? YouTubeError), now.timeIntervalSince(post.dueAt) > Self.handedGrace {
                try await hold(post, from: .handed, .unclear,
                               "\(error.userMessage) Until then Clip Builder cannot see whether this went public. Check \(post.accountLabel) on \(post.platform.name), then choose It's Posted.")
            } else {
                try await queue.recheck(post.id, at: now.addingTimeInterval(300))
            }
            return
        }
        guard let found else {
            try await hold(post, from: .handed, .failed, "The video is on \(post.platform.name) without a publishing time, or was deleted there.")
            return
        }
        if let date = found.publishAt, date <= now {
            if now.timeIntervalSince(date) > Self.handedGrace {
                try await hold(post, from: .handed, .failed, "\(post.platform.name) kept the video private after its publishing time.")
            } else {
                try await queue.recheck(post.id, at: now.addingTimeInterval(300))
            }
        } else {
            try await finish(post, found)
        }
    }

    private func finish(_ post: ScheduledPost, _ result: PublishedPost) async throws {
        guard try await queue.finish(post.id, result, now: now()) else { return }
        if let saved = try await queue.post(post.id) {
            await report(saved.state == .handed ? .handed(saved) : .posted(saved))
        }
    }

    private func hold(_ post: ScheduledPost, from state: ScheduledPost.State, _ reason: ScheduledPost.Attention,
                      _ message: String) async throws {
        guard try await queue.hold(post, from: state, reason, message: message) else { return }
        if let saved = try await queue.post(post.id) { await report(.attention(saved)) }
    }
}

nonisolated struct PublishInterrupted: LocalizedError {
    var errorDescription: String? { "The app quit before the post was finished." }
}

/// Instagram: container, upload and processing, then `media_publish`.
nonisolated struct InstagramPublishTarget: PublishTarget {
    let provider: @Sendable (_ username: String) async -> GraphAPIProvider?
    var publishIsRepeatable: Bool { false }

    private func graph(_ post: ScheduledPost) async throws -> GraphAPIProvider {
        guard let graph = await provider(post.accountName) else {
            throw InstagramError.reconnectRequired("@\(post.accountName) is not connected")
        }
        // The handle may since have been connected to a different account.
        guard graph.igUserID == post.accountID else {
            throw InstagramError.reconnectRequired("@\(post.accountName) is now a different Instagram account")
        }
        return graph
    }

    func prepare(_ post: ScheduledPost, video: URL, log: @escaping @Sendable (String) -> Void) async throws -> String {
        try await graph(post).prepareReel(userID: post.accountID, file: video, caption: post.caption,
                                          shareToFeed: post.shareToFeed, coverTime: post.coverTime, log: log)
    }

    func publish(_ post: ScheduledPost, containerID: String,
                 log: @escaping @Sendable (String) -> Void) async throws -> PublishedPost {
        let reel = try await graph(post).publishContainer(userID: post.accountID, containerID: containerID, log: log)
        return PublishedPost(mediaID: reel.mediaID, permalink: reel.permalink)
    }

    func find(_ post: ScheduledPost, containerID: String) async throws -> PublishedPost? {
        let graph = try await graph(post)
        let published = (try? await graph.containerStatus(containerID)) == "PUBLISHED"
        let since = (post.publishStartedAt ?? post.dueAt).addingTimeInterval(-60)
        let caption = post.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let recent = (try? await graph.fetchAllMedia(userID: post.accountID, since: since, log: { _ in })) ?? []
        let match = recent.first {
            ($0.timestamp ?? .distantPast) >= since && !caption.isEmpty
                && $0.caption.trimmingCharacters(in: .whitespacesAndNewlines) == caption
        }
        guard published || match != nil else { return nil }
        return PublishedPost(mediaID: match?.id, permalink: match?.permalink)
    }

    /// An unpublished container is never public, and expires in a day.
    func withdraw(_ post: ScheduledPost, containerID: String) async throws -> Bool { true }
}
