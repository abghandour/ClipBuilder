import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

nonisolated private final class FakeInstagram: PublishTarget {
    struct State {
        var prepareErrors: [any Error] = []
        var publishError: (any Error)?
        var found: PublishedPost?
        var prepared: [String] = []
        var published: [String] = []
        var waitsInPrepare = false
        var waitsInPublish = false
    }
    let state = Mutex(State())

    func prepare(_ post: ScheduledPost, video: URL, log: @escaping @Sendable (String) -> Void) async throws -> String {
        let (error, waits) = state.withLock { state -> ((any Error)?, Bool) in
            state.prepared.append(post.id)
            return (state.prepareErrors.isEmpty ? nil : state.prepareErrors.removeFirst(), state.waitsInPrepare)
        }
        if waits { try await Task.sleep(for: .seconds(60)) }
        if let error { throw error }
        #expect(FileManager.default.fileExists(atPath: video.path))
        return "container"
    }

    func publish(_ post: ScheduledPost, containerID: String,
                 log: @escaping @Sendable (String) -> Void) async throws -> PublishedPost {
        let error = state.withLock { state -> (any Error)? in
            state.published.append(post.id)
            return state.publishError
        }
        if state.withLock({ $0.waitsInPublish }) { try await Task.sleep(for: .milliseconds(100)) }
        if let error { throw error }
        return PublishedPost(mediaID: "media", permalink: "https://www.instagram.com/reel/x/")
    }

    var publishIsRepeatable: Bool { false }
    func find(_ post: ScheduledPost, containerID: String) async throws -> PublishedPost? {
        try Task.checkCancellation()
        return state.withLock { $0.found }
    }
    func withdraw(_ post: ScheduledPost, containerID: String) async throws -> Bool { true }
}

@Suite("Scheduled posting")
struct PublishRunnerTests {
    private static let noon = Date(timeIntervalSince1970: 1_800_000_000)

    private final class Bench: Sendable {
        let folder: TempDirectory
        let queue: PublishQueue
        let instagram = FakeInstagram()
        let clock = Mutex(PublishRunnerTests.noon)
        var url: URL { PublishQueue.databaseURL(in: folder.url, channel: .stable) }

        init() throws {
            folder = try TempDirectory()
            queue = try PublishQueue(url: PublishQueue.databaseURL(in: folder.url, channel: .stable), home: "here")
        }

        func runner(_ queue: PublishQueue? = nil) -> PublishRunner {
            PublishRunner(queue: queue ?? self.queue, target: { [instagram] _ in instagram }, now: { [self] in clock.withLock { $0 } })
        }
        func advance(_ seconds: TimeInterval) { clock.withLock { $0 += seconds } }

        @discardableResult
        func add(_ id: String = "a", dueIn seconds: TimeInterval = 0) async throws -> URL {
            let video = folder.url.appendingPathComponent("source-\(id).mp4")
            try Data([1, 2, 3]).write(to: video)
            try await queue.add(ScheduledPost(
                id: id, platform: .instagram, accountName: "brand", accountID: "ig-1", profileName: "P",
                generatedVideoID: 7, title: "Reel \(id)", caption: "Hello", coverTime: 1.5, shareToFeed: false,
                duration: 20, dueAt: PublishRunnerTests.noon.addingTimeInterval(seconds)), video: video)
            return video
        }
        func post(_ id: String = "a") async throws -> ScheduledPost { try #require(try await queue.post(id)) }
        func runAll() async throws { while try await runner().runNext() {} }
    }

    @Test("A post waits for its time, goes out once and lets its video go")
    func postsWhenDue() async throws {
        let bench = try Bench()
        let source = try await bench.add(dueIn: 600)
        try FileManager.default.removeItem(at: source)
        try await bench.runAll()
        #expect(bench.instagram.state.withLock { $0.prepared.isEmpty })
        bench.advance(601)
        try await bench.runAll()
        try await bench.runAll()
        let post = try await bench.post()
        #expect(post.state == .posted && post.mediaID == "media" && post.coverTime == 1.5 && !post.shareToFeed)
        #expect(bench.instagram.state.withLock { $0.published } == ["a"])
        #expect(!FileManager.default.fileExists(atPath: await bench.queue.videoURL("a").path))
    }

    @Test("Up to two hours late posts by itself; later asks, and Post Now then sends it")
    func lateness() async throws {
        let bench = try Bench()
        try await bench.add("soon", dueIn: 0)
        try await bench.add("old", dueIn: -10)
        bench.advance(2 * 3600)
        try await bench.runAll()
        #expect(try await bench.post("soon").state == .posted)
        #expect(try await bench.post("old").attention == .missed)
        #expect(bench.instagram.state.withLock { $0.published } == ["soon"])
        try await bench.queue.postNow("old", now: PublishRunnerTests.noon.addingTimeInterval(2 * 3600))
        try await bench.runAll()
        #expect(try await bench.post("old").state == .posted)
    }

    @Test("A failed upload is tried three times, spaced out, then asks")
    func uploadRetries() async throws {
        let bench = try Bench()
        try await bench.add()
        bench.instagram.state.withLock { $0.prepareErrors = Array(repeating: URLError(.notConnectedToInternet), count: 3) }
        try await bench.runAll()
        #expect(try await bench.post().state == .scheduled)
        #expect(bench.instagram.state.withLock { $0.prepared.count } == 1, "no retry before its delay")
        bench.advance(61); try await bench.runAll()
        bench.advance(301); try await bench.runAll()
        let post = try await bench.post()
        #expect(post.state == .attention && post.attention == .failed && post.attempts == 3)
        bench.advance(3600); try await bench.runAll()
        #expect(bench.instagram.state.withLock { $0.prepared.count } == 3)
        #expect(bench.instagram.state.withLock { $0.published.isEmpty })
    }

    @Test("An unclear publish answer is never repeated by itself")
    func unclearAnswer() async throws {
        let bench = try Bench()
        try await bench.add()
        bench.instagram.state.withLock { $0.publishError = URLError(.networkConnectionLost) }
        try await bench.runAll()
        bench.advance(600); try await bench.runAll()
        #expect(try await bench.post().attention == .unclear)
        #expect(bench.instagram.state.withLock { $0.published } == ["a"])
        try await bench.queue.markPosted("a", now: PublishRunnerTests.noon)
        #expect(try await bench.post().state == .posted)
    }

    @Test("An unclear answer counts as posted when Instagram shows the reel")
    func unclearButFound() async throws {
        let bench = try Bench()
        try await bench.add()
        bench.instagram.state.withLock {
            $0.publishError = URLError(.timedOut)
            $0.found = PublishedPost(mediaID: "found", permalink: nil)
        }
        try await bench.runAll()
        let post = try await bench.post()
        #expect(post.state == .posted && post.mediaID == "found")
    }

    @Test("A quit during the upload starts over; one during publishing never publishes again")
    func restarts() async throws {
        let bench = try Bench()
        try await bench.add("upload")
        try await bench.add("publish")
        #expect(try await bench.queue.claim(bench.post("upload")))
        #expect(try await bench.queue.claim(bench.post("publish")))
        #expect(try await bench.queue.beginPublishing("publish", containerID: "c", now: PublishRunnerTests.noon))
        let reopened = try PublishQueue(url: bench.url, home: "here")
        let runner = bench.runner(reopened)
        try await runner.recover()
        while try await runner.runNext() {}
        #expect(try await reopened.post("upload")?.state == .posted)
        #expect(try await reopened.post("publish")?.attention == .unclear)
        #expect(bench.instagram.state.withLock { $0.published } == ["upload"])
    }

    @Test("Stop during the upload holds the post")
    func stop() async throws {
        let bench = try Bench()
        try await bench.add()
        bench.instagram.state.withLock { $0.waitsInPrepare = true }
        let runner = bench.runner()
        let running = Task { try await runner.runNext() }
        while bench.instagram.state.withLock({ $0.prepared.isEmpty }) { try await Task.sleep(for: .milliseconds(5)) }
        await #expect(throws: PublishQueueError.self) { _ = try await bench.runner().cancel("a") }
        running.cancel()
        _ = try await running.value
        #expect(try await bench.post().attention == .stopped)
        #expect(bench.instagram.state.withLock { $0.published.isEmpty })
    }

    @Test("Stop after the publish call still finds the reel")
    func stopWhilePublishing() async throws {
        let bench = try Bench()
        try await bench.add()
        bench.instagram.state.withLock {
            $0.waitsInPublish = true
            $0.publishError = URLError(.networkConnectionLost)
            $0.found = PublishedPost(mediaID: "found", permalink: nil)
        }
        let runner = bench.runner()
        let running = Task { try await runner.runNext() }
        while bench.instagram.state.withLock({ $0.published.isEmpty }) { try await Task.sleep(for: .milliseconds(5)) }
        running.cancel()
        _ = try await running.value
        #expect(try await bench.post().state == .posted)
    }

    @Test("A post given a later time is not sent on what was read before")
    func staleClaim() async throws {
        let bench = try Bench()
        try await bench.add()
        let read = try await bench.post()
        var moved = read
        moved.dueAt = PublishRunnerTests.noon.addingTimeInterval(86400)
        try await bench.queue.reschedule(moved)
        #expect(try await bench.queue.claim(read) == false)
        #expect(try await bench.queue.hold(read, from: .scheduled, .missed, message: "") == false)
        #expect(try await bench.queue.finish("a", PublishedPost(mediaID: "m"), now: PublishRunnerTests.noon) == false)
        #expect(try await bench.post().state == .scheduled)
    }

    @Test("A post being cancelled takes no other change, and a cancel cut short asks again")
    func cancelling() async throws {
        let bench = try Bench()
        try await bench.add()
        _ = try await bench.queue.beginCancel("a")
        await #expect(throws: PublishQueueError.self) { try await bench.queue.postNow("a", now: PublishRunnerTests.noon) }
        await #expect(throws: PublishQueueError.self) { _ = try await bench.queue.beginCancel("a") }
        #expect(PublishQueueError.notEditable.userMessage.hasPrefix("This post"))
        try await bench.runner().recover()
        #expect(try await bench.post().state == .cancelling, "still under way in this process")
        let reopened = try PublishQueue(url: bench.url, home: "here")
        try await bench.runner(reopened).recover()
        #expect(try await bench.post().attention == .stopped)
        try await bench.queue.finishCancel("a")
        #expect(try await bench.post().state == .cancelled)
    }

    @Test("A copied queue holds its posts; the original keeps them")
    func copiedQueue() async throws {
        let bench = try Bench()
        try await bench.add()
        #expect(try await PublishQueue(url: bench.url, home: "here").post("a")?.state == .scheduled)
        let copy = try PublishQueue(url: bench.url, home: "another Mac")
        #expect(try await copy.post("a")?.attention == .moved)
        while try await bench.runner(copy).runNext() {}
        #expect(bench.instagram.state.withLock { $0.published.isEmpty })
    }

    @Test("Only one app at a time may post from a queue")
    func lock() throws {
        let bench = try Bench()
        var first = PublishQueueLock(queue: bench.url)
        #expect(first != nil)
        #expect(PublishQueueLock(queue: bench.url) == nil)
        first = nil
        #expect(PublishQueueLock(queue: bench.url) != nil)
    }

    @Test("Cancelled and edited posts follow the user's last word")
    func edits() async throws {
        let bench = try Bench()
        try await bench.add("cancelled")
        try await bench.add("moved")
        #expect(try await bench.runner().cancel("cancelled"))
        var moved = try await bench.post("moved")
        moved.caption = "New"
        moved.dueAt = PublishRunnerTests.noon.addingTimeInterval(900)
        try await bench.queue.reschedule(moved)
        try await bench.runAll()
        #expect(bench.instagram.state.withLock { $0.prepared.isEmpty })
        bench.advance(900); try await bench.runAll()
        #expect(try await bench.post("moved").caption == "New")
        #expect(bench.instagram.state.withLock { $0.published } == ["moved"])
    }

    @Test("Instagram: another account under the same handle is refused, and a published container is recognised")
    func instagramTarget() async throws {
        let transport = InstagramTestTransport([
            "container": .json(#"{"status_code":"PUBLISHED"}"#),
            "ig-123/media": .json(#"{"data":[{"id":"m1","caption":"Hello","permalink":"https://www.instagram.com/reel/m1/","timestamp":"2027-01-15T08:00:30+0000"}]}"#),
        ])
        let graph = transport.provider()
        defer { transport.finish(graph) }
        let target = InstagramPublishTarget { _ in graph }
        var post = ScheduledPost(id: "a", platform: .instagram, accountName: "brand", accountID: "ig-123", profileName: "P",
                                 title: "Reel", caption: "Hello", shareToFeed: true, duration: 20, dueAt: Self.noon)
        post.publishStartedAt = Self.noon
        #expect(try await target.find(post, containerID: "container")
                == PublishedPost(mediaID: "m1", permalink: "https://www.instagram.com/reel/m1/"))
        let requests = transport.requests.count
        post.accountID = "ig-999"
        await #expect(throws: InstagramError.self) {
            _ = try await target.publish(post, containerID: "container", log: { _ in })
        }
        #expect(transport.requests.count == requests)
    }

    @Test("Best-time slots keep their local hour across a clock change")
    func slots() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        // Saturday March 13, 2027; clocks move forward early on Sunday.
        let saturday = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 13, hour: 19)))
        let slot = AccountBenchmarks.PostingSlot(weekday: 7, hour: 18, avgReach: 1, posts: 1)
        let date = try #require(PublishRules.nextDate(for: slot, after: saturday, calendar: calendar))
        #expect(calendar.dateComponents([.day, .hour, .weekday], from: date) == DateComponents(day: 14, hour: 18, weekday: 1))
        #expect(date.timeIntervalSince(saturday) == 22 * 3600)
        #expect(ScheduleWeek.days(from: ScheduleWeek.start(of: saturday, calendar: calendar), calendar: calendar).count == 7)
    }

    @Test("Limits are refused before anything is saved")
    func limits() {
        #expect(PublishRules.captionProblem("Hi #one @two") == nil)
        #expect(PublishRules.captionProblem(String(repeating: "#a ", count: 31)) != nil)
        #expect(PublishRules.captionProblem(String(repeating: "a", count: 2201)) != nil)
        #expect(PublishRules.fileProblem(duration: 2, size: 10) != nil)
        #expect(PublishRules.fileProblem(duration: 20, size: 0) != nil)
        #expect(PublishRules.fileProblem(duration: 20, size: 10) == nil)
        var connection = InstagramConnection(username: "brand", igUserID: "1", tokenFlavor: "facebook", tokenExpiresAt: Self.noon)
        #expect(PublishRules.tokenProblem(connection, dueAt: Self.noon.addingTimeInterval(1)) != nil)
        connection.tokenFlavor = "instagram"
        #expect(PublishRules.tokenProblem(connection, dueAt: Self.noon.addingTimeInterval(1)) == nil)
    }
}
