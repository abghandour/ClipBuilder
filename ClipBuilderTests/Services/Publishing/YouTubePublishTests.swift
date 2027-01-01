import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

/// A small YouTube: one channel, its videos and resumable uploads.
nonisolated private final class FakeYouTube: DriveTransport {
    struct State {
        var videos: [String: [String: Any]] = [:]
        var received: [String: Int] = [:]
        var uploads = 0
        /// Requests that fail as if the line dropped, by URL fragment. True
        /// loses the answer only: the server did its part.
        var drops: [(fragment: String, afterwards: Bool)] = []
        var offline = false
        /// Google no longer accepts the sign-in.
        var refused = false
        /// Reads keep showing videos as they were before the last change.
        var stale = false
        /// Upload pieces are answered but not kept.
        var keepsNothing = false
        /// Reads leave out the altered-content answer.
        var hidesAltered = false
        var before: [String: [String: Any]] = [:]
    }
    let state = Mutex(State())

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!.absoluteString
        let body = request.httpBody ?? Data()
        let method = request.httpMethod ?? "GET"
        let range = request.value(forHTTPHeaderField: "Content-Range") ?? ""
        let answer: (Any, Int, [String: String]) = try state.withLock { state in
            if state.offline { throw GoogleDriveError.offline }
            var drop: Bool?
            if let index = state.drops.firstIndex(where: { (method + " " + url).contains($0.fragment) }) {
                drop = state.drops.remove(at: index).afterwards
            }
            if drop == false { throw GoogleDriveError.offline }
            let answer = Self.handle(&state, method, url, body, range)
            if drop == true { throw GoogleDriveError.offline }
            return answer
        }
        return (try JSONSerialization.data(withJSONObject: answer.0),
                HTTPURLResponse(url: request.url!, statusCode: answer.1, httpVersion: nil, headerFields: answer.2)!)
    }

    private static func handle(_ state: inout State, _ method: String, _ url: String, _ body: Data,
                               _ range: String) -> (Any, Int, [String: String]) {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if url.contains("oauth2.googleapis.com"), state.refused { return (["error": "invalid_grant"], 400, [:]) }
        if url.contains("oauth2.googleapis.com") { return (["access_token": "t", "expires_in": 3600], 200, [:]) }
        if url.contains("/channels") {
            return (["items": [["id": "UC1", "snippet": ["title": "Brand"]]]], 200, [:])
        }
        if url.contains("/upload/") {
            state.uploads += 1
            let id = "v\(state.uploads)"
            state.videos["pending-" + id] = json
            return ([:], 200, ["Location": "https://upload.googleapis.com/session/\(id)"])
        }
        if url.contains("/session/") {
            let id = String(url.split(separator: "/").last!)
            let total = Int(range.split(separator: "/").last!)!
            if !range.hasPrefix("bytes */"), !state.keepsNothing { state.received[id, default: 0] += body.count }
            let have = state.received[id, default: 0]
            guard have >= total else { return ([:], 308, have > 0 ? ["Range": "bytes=0-\(have - 1)"] : [:]) }
            if let pending = state.videos.removeValue(forKey: "pending-" + id) { state.videos[id] = pending }
            return (["id": id], 201, [:])
        }
        if method == "PUT", let json, let id = json["id"] as? String {
            state.before[id] = state.videos[id]
            // Like YouTube, only the named parts change.
            state.videos[id] = (state.videos[id] ?? [:]).merging(json) { $1 }
            return (json, 200, [:])
        }
        let id = URLComponents(string: url)!.queryItems!.first { $0.name == "id" }!.value!
        var video = (state.stale ? state.before[id] : nil) ?? state.videos[id]
        if state.hidesAltered, var status = video?["status"] as? [String: Any] {
            status["containsSyntheticMedia"] = nil
            video?["status"] = status
        }
        return (["items": video.map { [$0] } ?? []], 200, [:])
    }

    func status(_ id: String) -> [String: Any] {
        nonisolated(unsafe) let value = state.withLock { state in
            nonisolated(unsafe) let status = state.videos[id]?["status"] as? [String: Any] ?? [:]
            return status
        }
        return value
    }
}

@Suite("YouTube posting")
struct YouTubePublishTests {
    private static let noon = Date(timeIntervalSince1970: 1_800_000_000)

    private final class Bench: Sendable {
        let folder: TempDirectory
        let queue: PublishQueue
        let youTube = FakeYouTube()
        let auth: GoogleDriveAuth
        let credentials = FakeDriveCredentials()
        let clock = Mutex(YouTubePublishTests.noon)

        init() throws {
            folder = try TempDirectory()
            queue = try PublishQueue(url: PublishQueue.databaseURL(in: folder.url, channel: .stable), home: "here")
            try credentials.write(JSONEncoder().encode(DriveCredential(
                refreshToken: "r", issuedAt: YouTubePublishTests.noon, email: "test@example.com",
                channel: YouTubeChannel(id: "UC1", title: "Brand"))), profile: "P")
            auth = GoogleDriveAuth(configuration: .init(clientID: "c", clientSecret: "s"), transport: youTube,
                                   credentials: credentials, grant: .youTube)
        }

        var target: YouTubePublishTarget {
            YouTubePublishTarget(auth: auth, transport: youTube, now: { [self] in clock.withLock { $0 } })
        }
        func runAll() async throws {
            let runner = PublishRunner(queue: queue, target: { [target] _ in target }, now: { [self] in clock.withLock { $0 } })
            while try await runner.runNext() {}
        }
        func advance(_ seconds: TimeInterval) { clock.withLock { $0 += seconds } }
        func add(dueIn seconds: TimeInterval, account: String = "UC1") async throws {
            let video = folder.url.appendingPathComponent("source.mp4")
            try Data(repeating: 7, count: 1000).write(to: video)
            try await queue.add(ScheduledPost(
                id: "a", platform: .youtube, accountName: "Brand", accountID: account, profileName: "P", title: "reel.mp4",
                caption: "About", shareToFeed: true, duration: 20,
                dueAt: YouTubePublishTests.noon.addingTimeInterval(seconds), lateApproved: seconds == 0,
                headline: "Title", madeForKids: false, altered: true), video: video)
        }
        func post() async throws -> ScheduledPost { try #require(try await queue.post("a")) }
    }

    @Test("Uploads private at once, YouTube keeps the time, and it ends as posted")
    func scheduled() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 86400)
        try await bench.runAll()
        var post = try await bench.post()
        #expect(post.state == .handed && post.containerID == "v1" && post.dueAt == Self.noon.addingTimeInterval(86400))
        let status = bench.youTube.status("v1")
        #expect(status["privacyStatus"] as? String == "private")
        #expect(status["publishAt"] as? String == Self.noon.addingTimeInterval(86400).ISO8601Format())
        #expect(status["containsSyntheticMedia"] as? Bool == true)
        #expect(status["selfDeclaredMadeForKids"] as? Bool == false)
        bench.youTube.state.withLock { $0.videos["v1"]?["status"] = ["privacyStatus": "public"] }
        bench.advance(86400 + 61)
        try await bench.runAll()
        post = try await bench.post()
        #expect(post.state == .posted && post.permalink == "https://www.youtube.com/watch?v=v1")
        #expect(!FileManager.default.fileExists(atPath: await bench.queue.videoURL("a").path))
    }

    @Test("Post now makes the uploaded video public")
    func now() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 0)
        try await bench.runAll()
        #expect(try await bench.post().state == .posted)
        #expect(bench.youTube.status("v1")["privacyStatus"] as? String == "public")
    }

    @Test("A lost answer while publishing is retried on the same video")
    func lostAnswer() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 86400)
        bench.youTube.state.withLock { $0.drops = [("PUT https://www.googleapis.com/youtube", true)] }
        try await bench.runAll()
        #expect(try await bench.post().state == .scheduled)
        bench.advance(61)
        try await bench.runAll()
        #expect(try await bench.post().state == .handed)
        #expect(bench.youTube.state.withLock { $0.uploads } == 1)
    }

    @Test("Reads that lag behind a change neither cost a retry nor undo an edit")
    func staleReads() async throws {
        let bench = try Bench()
        bench.youTube.state.withLock { $0.stale = true }
        try await bench.add(dueIn: 86400)
        try await bench.runAll()
        var post = try await bench.post()
        #expect(post.state == .handed && post.attempts == 1)
        post.headline = "New"
        post.dueAt = Self.noon.addingTimeInterval(7200)
        try await bench.queue.reschedule(post)
        try await bench.runAll()
        #expect(try await bench.post().state == .handed)
        #expect(bench.youTube.status("v1")["publishAt"] as? String == post.dueAt.ISO8601Format())
        bench.youTube.state.withLock {
            #expect(($0.videos["v1"]?["snippet"] as? [String: Any])?["title"] as? String == "New")
        }
        #expect(try await bench.target.withdraw(try await bench.post(), containerID: "v1"))
        bench.youTube.state.withLock {
            #expect(($0.videos["v1"]?["snippet"] as? [String: Any])?["title"] as? String == "New")
        }
    }

    @Test("An upload that never gets further gives up", .timeLimit(.minutes(3)))
    func stuckUpload() async throws {
        let bench = try Bench()
        let file = bench.folder.url.appendingPathComponent("v.mp4")
        try Data(repeating: 1, count: 1000).write(to: file)
        bench.youTube.state.withLock { $0.keepsNothing = true }
        let client = YouTubeClient(auth: bench.auth, profile: "P", transport: bench.youTube, chunkSize: 400, retryPause: .zero)
        await #expect(throws: YouTubeError.offline) {
            _ = try await client.upload(file, details: .init(title: "T", description: "", madeForKids: false, altered: false),
                                        progress: { _ in })
        }
    }

    @Test("Cancelling works from the saved post, holds when YouTube cannot be told, and leaves a public one posted")
    func cancel() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 86400)
        try await bench.runAll()
        let runner = PublishRunner(queue: bench.queue, target: { [target = bench.target] _ in target })
        bench.youTube.state.withLock { $0.offline = true }
        await #expect(throws: YouTubeError.offline) { _ = try await runner.cancel("a") }
        #expect(try await bench.post().attention == .stopped)
        bench.youTube.state.withLock { $0.offline = false }
        #expect(try await runner.cancel("a"))
        #expect(try await bench.post().state == .cancelled)
        #expect(bench.youTube.status("v1")["publishAt"] == nil)

        let other = try Bench()
        try await other.add(dueIn: 86400)
        try await other.runAll()
        other.youTube.state.withLock { $0.videos["v1"]?["status"] = ["privacyStatus": "public"] }
        let second = PublishRunner(queue: other.queue, target: { [target = other.target] _ in target })
        #expect(try await second.cancel("a") == false)
        #expect(try await other.post().state == .posted)
        #expect(try await other.post().permalink == YouTubePublishTarget.link("v1"))
    }

    @Test("When the last try's answer is lost, YouTube is asked before calling it failed")
    func lastAnswerLost() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 86400)
        bench.youTube.state.withLock {
            $0.drops = Array(repeating: ("PUT https://www.googleapis.com/youtube", true), count: 3)
        }
        for _ in 0..<3 {
            try await bench.runAll()
            bench.advance(301)
        }
        let post = try await bench.post()
        #expect(post.state == .handed && post.attempts == 3)
    }

    @Test("A refused Post Now is not taken for the time set before")
    func refusedPostNow() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 3600)
        try await bench.runAll()
        bench.advance(3600)
        try await bench.queue.postNow("a", now: Self.noon.addingTimeInterval(3600))
        bench.youTube.state.withLock {
            $0.drops = Array(repeating: ("PUT https://www.googleapis.com/youtube", false), count: 3)
        }
        for _ in 0..<3 {
            try await bench.runAll()
            bench.advance(301)
        }
        #expect(try await bench.post().attention == .failed)
    }

    @Test("An edit YouTube never took is not shown as saved", arguments: [false, true])
    func refusedEdit(labelOnly: Bool) async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 86400)
        try await bench.runAll()
        var post = try await bench.post()
        if labelOnly {
            // The label is on for this post, and YouTube does not say so.
            bench.youTube.state.withLock { $0.hidesAltered = true }
        } else {
            post.headline = "New"
        }
        try await bench.queue.reschedule(post)
        bench.youTube.state.withLock {
            $0.drops = Array(repeating: ("PUT https://www.googleapis.com/youtube", false), count: 3)
        }
        for _ in 0..<3 {
            try await bench.runAll()
            bench.advance(301)
        }
        #expect(try await bench.post().attention == .failed)
        #expect(try await bench.post().message?.contains("earlier settings") == true)
    }

    @Test("A sign-in saved without its channel looks it up")
    func missingChannel() async throws {
        let bench = try Bench()
        try bench.credentials.write(JSONEncoder().encode(DriveCredential(
            refreshToken: "r", issuedAt: Self.noon, email: "test@example.com")), profile: "P")
        try await bench.add(dueIn: 86400)
        try await bench.runAll()
        #expect(try await bench.post().state == .handed)
        #expect(try await bench.auth.credential(profile: "P")?.channel?.id == "UC1")
    }

    @Test("A dropped upload goes on where it stopped, also when only the last answer is lost",
          arguments: [false, true])
    func resumes(afterwards: Bool) async throws {
        let bench = try Bench()
        let file = bench.folder.url.appendingPathComponent("v.mp4")
        try Data(repeating: 1, count: 1000).write(to: file)
        bench.youTube.state.withLock { $0.drops = [("/session/", false), ("/session/", afterwards)] }
        let client = YouTubeClient(auth: bench.auth, profile: "P", transport: bench.youTube,
                                   chunkSize: afterwards ? 1000 : 400, retryPause: .zero)
        let id = try await client.upload(file, details: .init(title: "T", description: "", madeForKids: false, altered: false),
                                         progress: { _ in })
        #expect(id == "v1")
        #expect(bench.youTube.state.withLock { $0.received["v1"] } == 1000)
        #expect(bench.youTube.state.withLock { $0.uploads } == 1)
    }

    @Test("A new time and title change the same video and keep its other settings")
    func edit() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 86400)
        try await bench.runAll()
        bench.youTube.state.withLock { state in
            var snippet = state.videos["v1"]?["snippet"] as? [String: Any] ?? [:]
            snippet["tags"] = ["kept"]
            state.videos["v1"]?["snippet"] = snippet
        }
        var post = try await bench.post()
        post.headline = "New"
        post.dueAt = Self.noon.addingTimeInterval(7200)
        try await bench.queue.reschedule(post)
        try await bench.runAll()
        #expect(try await bench.post().state == .handed)
        #expect(bench.youTube.status("v1")["publishAt"] as? String == Self.noon.addingTimeInterval(7200).ISO8601Format())
        bench.youTube.state.withLock { state in
            let snippet = state.videos["v1"]?["snippet"] as? [String: Any]
            #expect(snippet?["title"] as? String == "New" && snippet?["tags"] as? [String] == ["kept"])
            #expect(state.uploads == 1)
        }
    }

    @Test("Withdrawing clears the time; a public video is never hidden")
    func withdraw() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 86400)
        try await bench.runAll()
        let post = try await bench.post()
        #expect(try await bench.target.withdraw(post, containerID: "v1"))
        #expect(bench.youTube.status("v1")["publishAt"] == nil)
        #expect(bench.youTube.status("v1")["privacyStatus"] as? String == "private")
        bench.youTube.state.withLock { $0.videos["v1"]?["status"] = ["privacyStatus": "public"] }
        #expect(try await bench.target.withdraw(post, containerID: "v1") == false)
        #expect(bench.youTube.status("v1")["privacyStatus"] as? String == "public")
    }

    @Test("Past its time: offline waits, a video still private asks, a time moved on YouTube is followed")
    func checks() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 3600)
        try await bench.runAll()
        let moved = Self.noon.addingTimeInterval(10_000)
        bench.advance(3700)
        bench.youTube.state.withLock { $0.offline = true }
        try await bench.runAll()
        #expect(try await bench.post().state == .handed)
        bench.youTube.state.withLock {
            $0.offline = false
            $0.videos["v1"]?["status"] = ["privacyStatus": "private", "publishAt": moved.ISO8601Format()]
        }
        bench.advance(301)
        try await bench.runAll()
        #expect(try await bench.post().dueAt == moved)
        bench.advance(6300 + PublishRunner.handedGrace)
        try await bench.runAll()
        #expect(try await bench.post().attention == .failed)
    }

    @Test("Signed out before its time, a post asks what happened instead of checking forever")
    func signedOutWhileHanded() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 3600)
        try await bench.runAll()
        try await bench.auth.disconnect(profile: "P")
        bench.advance(3700)
        try await bench.runAll()
        #expect(try await bench.post().state == .handed, "a quick reconnect still gets the answer")
        bench.advance(PublishRunner.handedGrace)
        try await bench.runAll()
        #expect(try await bench.post().attention == .unclear)
        try await bench.queue.markPosted("a", now: Self.noon)
        #expect(try await bench.post().state == .posted)
    }

    @Test("A refused sign-in is still refused after a restart, and a new one clears it")
    func refusalIsRemembered() async throws {
        let bench = try Bench()
        bench.youTube.state.withLock { $0.refused = true }
        await #expect(throws: GoogleDriveError.reconnect) { try await bench.auth.accessToken(profile: "P") }
        func restarted() -> GoogleDriveAuth {
            GoogleDriveAuth(configuration: .init(clientID: "c", clientSecret: "s"), transport: bench.youTube,
                            credentials: bench.credentials, grant: .youTube)
        }
        #expect(await restarted().state(profile: "P") == .reconnect(email: "test@example.com"))
        try bench.credentials.write(JSONEncoder().encode(DriveCredential(
            refreshToken: "new", issuedAt: Self.noon, email: "test@example.com")), profile: "P")
        #expect(await restarted().state(profile: "P") == .connected(email: "test@example.com"))
    }

    @Test("A profile now on another channel uploads nothing")
    func otherChannel() async throws {
        let bench = try Bench()
        try await bench.add(dueIn: 86400, account: "UC-other")
        try await bench.runAll()
        #expect(try await bench.post().message == YouTubeError.otherChannel.errorDescription)
        #expect(bench.youTube.state.withLock { $0.uploads } == 0)
    }

    @Test("Titles and limits")
    func rules() {
        #expect(PublishRules.youTubeTitle(from: "#mma\nA <great> finish #ko\nMore", fallback: "x") == "A great finish")
        #expect(PublishRules.youTubeTitle(from: "#mma", fallback: "reel") == "reel")
        #expect(PublishRules.youTubeProblem(title: " ", description: "") != nil)
        #expect(PublishRules.youTubeProblem(title: String(repeating: "a", count: 101), description: "") != nil)
        #expect(PublishRules.youTubeProblem(title: "ok", description: "a < b") != nil)
        #expect(PublishRules.youTubeProblem(title: "ok", description: "fine") == nil)
        #expect(GoogleGrant.youTube.isGranted("openid https://www.googleapis.com/auth/youtube"))
        #expect(!GoogleGrant.youTube.isGranted("openid https://www.googleapis.com/auth/youtube.readonly"))
    }
}
