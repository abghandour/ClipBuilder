import AppKit
import Foundation

/// Sends scheduled posts at their time. App-level, not an `AppJobs` job:
/// jobs end when the user switches profiles, and a post must not
/// (docs/Scheduled-Posting-Plan.md).
@MainActor @Observable
final class PublishScheduler {
    struct Activity: Equatable {
        var postID: String
        var profileName: String
        var title: String
        var line: String
    }

    private(set) var posts: [ScheduledPost] = []
    private(set) var activity: Activity?
    /// Another running copy of the app is the one that posts.
    private(set) var postsElsewhere = false
    private(set) var problem: String?
    /// The queue was read at least once: `posts` can be relied on.
    private(set) var isLoaded = false

    @ObservationIgnored weak var store: AppStore?
    @ObservationIgnored private var queue: PublishQueue?
    @ObservationIgnored private var lock: PublishQueueLock?
    @ObservationIgnored private var recovered = false
    /// Posted ones already in the library's list, this launch.
    @ObservationIgnored private var linked: Set<String> = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Bool, any Error>?
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    /// Keeps App Nap from delaying the clock while a post waits.
    @ObservationIgnored private var waitingActivity: (any NSObjectProtocol)?
    @ObservationIgnored private let notifier = PublishNotifier()

    static let keepAwakeKey = "publishing.keepAwake"
    /// The longest nap between checks: a clock change or another copy's
    /// edits show within this.
    private static let longestPause: TimeInterval = 30

    var open: [ScheduledPost] { posts.filter(\.isOpen) }
    var needingAttention: [ScheduledPost] { posts.filter { $0.state == .attention } }

    /// The waiting posts of an export in the open profile, for its card.
    func waitingPosts(for videoID: Int64, profile: String) -> [ScheduledPost] {
        posts.filter { $0.generatedVideoID == videoID && $0.profileName == profile && $0.isOpen }
    }

    /// Why this profile cannot be deleted yet, or nil: its posts would still
    /// go out, with no sign-in left to cancel them.
    func deletionProblem(profile: String) -> String? {
        guard isLoaded || problem != nil || loop == nil else { return "The posting schedule is still opening. Try again in a moment." }
        let count = open.count { $0.profileName == profile }
        return count == 0 ? nil : "\(profile) still has \(count) scheduled post\(count == 1 ? "" : "s"). Cancel \(count == 1 ? "it" : "them") in Schedule first."
    }

    func start(store: AppStore) {
        guard loop == nil else { return }
        self.store = store
        notifier.activate()
        notifier.onOpen = { [weak store] platform in
            NSApp.activate()
            store?.openSchedule(platform)
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pause?.cancel() }
            }
        let url = PublishQueue.databaseURL(in: SettingsStore.dataDirectory)
        loop = Task { [weak self] in
            do {
                let queue = try await Task.detached {
                    try PublishQueue(url: url, home: "\(Self.machineID()) \(url.standardizedFileURL.path)")
                }.value
                self?.queue = queue
            } catch {
                self?.report("Could not open the posting schedule", error)
                return
            }
            while !Task.isCancelled {
                guard let wait = await self?.step(url: url) else { return }
                let nap = Task { _ = try? await Task.sleep(for: .seconds(wait)) }
                self?.pause = nap
                await nap.value
            }
        }
    }

    /// One pass; returns how long to wait before the next.
    private func step(url: URL) async -> TimeInterval {
        if lock == nil { lock = PublishQueueLock(queue: url) }
        postsElsewhere = lock == nil
        await reload()
        if lock != nil, let runner = makeRunner() {
            do {
                if !recovered {
                    try await runner.recover()
                    recovered = true
                }
                var more = true
                while more, !Task.isCancelled {
                    let pass = Task { try await runner.runNext() }
                    running = pass
                    more = try await pass.value
                }
                problem = nil
            } catch {
                // Whatever was cut short is settled again before the next post.
                recovered = false
                report("The posting schedule stopped", error)
            }
            running = nil
            activity = nil
            await reload()
            await recordPosted()
        }
        updateWaitingActivity()
        let now = Date()
        let next = posts.compactMap { post -> Date? in
            guard post.state == .scheduled else { return nil }
            if case .wait(let date) = PublishRules.timing(post, now: now) { return date }
            // Became due while this pass was ending.
            return lock != nil && problem == nil ? now : nil
        }.min()
        return min(Self.longestPause, max(0.2, next?.timeIntervalSince(now) ?? Self.longestPause))
    }

    private func makeRunner() -> PublishRunner? {
        guard let queue, let store else { return nil }
        let instagram = InstagramPublishTarget { [weak store] username in
            guard let (service, settings) = await Self.connection(store) else { return nil }
            return await service.refreshTokenIfNeeded(account: username, settings: settings, log: { _ in })
        }
        let youTube = YouTubePublishTarget(auth: store.youTube.auth)
        return PublishRunner(queue: queue, target: { $0 == .youtube ? youTube as any PublishTarget : instagram },
                             log: { [weak self] line in Task { @MainActor in self?.receive(line) } },
                             report: { [weak self] event in await self?.handle(event) })
    }

    private static func connection(_ store: AppStore?) -> (InstagramService, InstagramSettings)? {
        store.map { ($0.instagram, $0.settings.instagram) }
    }

    private func receive(_ line: String) {
        activity?.line = line
        // Upload percentages are for the status bar, not the log.
        if !line.hasSuffix("%") { store?.recordUnifiedLog(channel: "publishing", text: line) }
    }

    private func handle(_ event: PublishRunner.Event) async {
        await reload()
        switch event {
        case .started(let post):
            activity = Activity(postID: post.id, profileName: post.profileName, title: post.title, line: "Starting…")
            if UserDefaults.standard.object(forKey: Self.keepAwakeKey) as? Bool ?? true { holdAwake() }
            store?.logEvent("publishing", "\(post.platform.name) post started: \(post.title) to \(post.accountLabel)")
        case .handed(let post):
            store?.logEvent("publishing", "\(post.title) is on YouTube and goes public \(post.dueAt.formatted(date: .abbreviated, time: .shortened))")
        case .posted(let post):
            store?.logEvent("publishing", "\(post.platform.name) post published: \(post.title) to \(post.accountLabel)")
            notifier.post(post, title: "Posted to \(post.accountLabel)", body: post.title)
        case .attention(let post):
            // It may be the sign-in that stopped it.
            if post.platform == .youtube { await store?.youTube.refresh(profile: post.profileName) }
            store?.logEvent("publishing", "Scheduled post needs attention: \(post.title): \(post.message ?? "")")
            notifier.post(post, title: "A scheduled post needs you",
                          body: "\(post.title): \(post.message ?? "")")
        }
    }

    // MARK: - The user's actions

    func schedule(_ post: ScheduledPost, video: URL) async throws {
        guard let queue else { throw InstagramError.fetchFailed(problem ?? "The schedule is still opening; try again.") }
        notifier.requestPermission()
        try await queue.add(post, video: video)
        await changed()
    }

    func reschedule(_ post: ScheduledPost) async throws {
        guard let queue else { throw InstagramError.fetchFailed(problem ?? "The schedule is still opening; try again.") }
        try await queue.reschedule(post)
        await changed()
    }

    func postNow(_ post: ScheduledPost) { perform { try await $0.postNow(post.id, now: Date()) } }
    /// A video already on YouTube is told to stay private first: only then
    /// is the post cancelled.
    func cancel(_ post: ScheduledPost) {
        perform { [weak self] _ in
            guard let self, let runner = makeRunner() else { return }
            if try await !runner.cancel(post.id, begun: { [weak self] in await self?.reload() }) {
                store?.presentNotice("Already on YouTube", "\(post.headline) is already public, so it was not cancelled. You can delete it on YouTube.")
            }
        }
    }
    func markPosted(_ post: ScheduledPost) { perform { try await $0.markPosted(post.id, now: Date()) } }
    func remove(_ post: ScheduledPost) { perform { try await $0.remove(post.id) } }

    /// Stops an upload. Once Instagram has been told to publish, the post
    /// finishes: stopping then would only hide the answer.
    func stopCurrent() { running?.cancel() }

    func videoURL(_ post: ScheduledPost) async -> URL? { await queue?.videoURL(post.id) }

    private func perform(_ action: @escaping (PublishQueue) async throws -> Void) {
        guard let queue else { return }
        Task {
            do { try await action(queue) } catch { store?.presentError("Could not change the scheduled post", error) }
            await changed()
        }
    }

    private func changed() async {
        await reload()
        pause?.cancel()
    }

    private func reload() async {
        guard let queue else { return }
        do {
            let fresh = try await queue.posts()
            if fresh != posts { posts = fresh }
            if !isLoaded { isLoaded = true }
        } catch {
            report("Could not read the posting schedule", error)
        }
    }

    /// Marks the library row as published once its profile is the open one.
    private func recordPosted() async {
        guard let store, let queue else { return }
        // Also the ones from before the library kept every post.
        for post in posts where post.state == .posted && post.profileName == store.activeProfile.profileName
            && !linked.contains(post.id) {
            if await store.recordPostedReel(post) { linked.insert(post.id) }
        }
        // The profile is compared each time round: it can change in between.
        for post in posts where post.state == .posted && !post.recorded
            && post.profileName == store.activeProfile.profileName {
            guard post.platform == .instagram, let videoID = post.generatedVideoID, let mediaID = post.mediaID else {
                try? await queue.markRecorded(post.id)
                continue
            }
            if await store.recordScheduledPost(videoID: videoID, mediaID: mediaID, account: post.accountName,
                                               profile: post.profileName) {
                try? await queue.markRecorded(post.id)
            }
        }
        await reload()
    }

    // MARK: - Power

    private func updateWaitingActivity() {
        if let held = waitingActivity {
            ProcessInfo.processInfo.endActivity(held)
            waitingActivity = nil
        }
        guard lock != nil, posts.contains(where: { $0.state == .scheduled }) else { return }
        waitingActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Posts are scheduled")
    }

    /// Until the next `updateWaitingActivity`, after the queue is worked off.
    private func holdAwake() {
        if let held = waitingActivity { ProcessInfo.processInfo.endActivity(held) }
        waitingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Publishing a scheduled post")
    }

    /// One alert per distinct problem; the loop keeps trying.
    private func report(_ context: String, _ error: any Error) {
        let text = "\(context): \(error.userMessage)"
        guard problem != text else { return }
        problem = text
        store?.presentError(context, error)
    }

    private nonisolated static func machineID() -> String {
        var id = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&id, &wait) == 0 else { return "unknown" }
        return id.map { String(format: "%02x", $0) }.joined()
    }
}
