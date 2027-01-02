import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

/// Several clips of one reel made at once, as far as the plan allows.
@Suite("Lip sync clips side by side")
struct LipSyncSideBySideTests {
    /// Sync Labs with a plan limit: a clip takes a few looks to finish.
    private nonisolated final class Server: Sendable {
        struct State {
            var account = #"{"limits":{"concurrency":3}}"#
            /// How many run at once before a new one is refused.
            var allowed = 99
            var looks = 4
            /// Looks left per generation.
            var running: [String: Int] = [:]
            var started = 0
            var most = 0
            var refused = 0
            var picture: URL?
            /// The generations that fail, by number.
            var failing: Set<Int> = []
        }
        let state = Mutex(State())
        let folder: URL
        init(folder: URL) { self.folder = folder }

        func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
            let path = request.url?.path ?? ""
            let (status, body): (Int, String) = state.withLock { state in
                switch path {
                case "/v2/account": return (200, state.account)
                case "/v2/assets/upload": return (200, #"{"uploadUrl":"https://upload.sync.so/1","url":"https://assets.sync.so/1"}"#)
                case "/v2/assets": return (200, #"{"id":"asset"}"#)
                default: break
                }
                if request.httpMethod == "POST" {
                    guard state.running.count < state.allowed else {
                        state.refused += 1
                        return (429, #"{"message":"Concurrency limit reached"}"#)
                    }
                    state.started += 1
                    state.running["g\(state.started)"] = state.looks
                    state.most = max(state.most, state.running.count)
                    return (200, #"{"id":"g\#(state.started)","status":"PROCESSING"}"#)
                }
                let id = (path as NSString).lastPathComponent
                let left = (state.running[id] ?? 0) - 1
                guard left <= 0 else {
                    state.running[id] = left
                    return (200, #"{"id":"\#(id)","status":"PROCESSING"}"#)
                }
                state.running[id] = nil
                if state.failing.contains(Int(id.dropFirst()) ?? 0) { return (200, #"{"id":"\#(id)","status":"FAILED","error":"Lost"}"#) }
                return (200, #"{"id":"\#(id)","status":"COMPLETED","outputUrl":"https://cdn.sync.so/out.mp4"}"#)
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }

        nonisolated var client: SyncLabsClient {
            var client = SyncLabsClient(apiKey: "sk-test")
            client.transport = { self.answer($0) }
            client.uploader = { request, file in
                if file.pathExtension == "mp4" {
                    let kept = self.folder.appendingPathComponent("sent-\(UUID().uuidString).mp4")
                    try FileManager.default.copyItem(at: file, to: kept)
                    self.state.withLock { $0.picture = kept }
                }
                return HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            }
            client.downloader = { _, destination in
                try FileManager.default.copyItem(at: self.state.withLock { $0.picture }!, to: destination)
            }
            return client
        }
    }

    private struct Setup {
        let folder: URL, takes: URL, server: Server, service: LipSyncService, requests: [LipSyncTakes.Request]
        func run() async throws -> LipSyncService.Made {
            try await service.takes(for: requests, model: .sync3, scratch: folder, directory: takes, dubs: folder)
        }
    }

    private func setup(clips: Int = 5) async throws -> Setup {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lipsync-side-\(UUID().uuidString)")
        let takes = folder.appendingPathComponent("takes")
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("source.mp4")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=10:d=\(clips)", "-f", "lavfi", "-i", "sine=d=\(clips)",
                              "-c:v", "libx264", "-preset", "ultrafast", "-g", "1", "-pix_fmt", "yuv420p", "-c:a", "aac", source.path], purpose: "test")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "sine=d=0.5", folder.appendingPathComponent("line.wav").path], purpose: "test")
        let server = Server(folder: folder)
        var service = LipSyncService()
        service.key = { "sk-test" }
        service.client = { _ in server.client }
        service.fingerprint = { _ in "f" }
        service.pollSeconds = 0.05
        return Setup(folder: folder, takes: takes, server: server, service: service, requests: (0..<clips).map {
            .init(sourcePath: source.path, sourceStart: Double($0), sourceEnd: Double($0) + 1,
                  cues: [.init(audio: "line.wav", offset: 0.1, stretch: 1, seconds: 0.5)])
        })
    }

    @Test func thePlanSaysHowManyAtOnce() throws {
        func atOnce(_ json: String) throws -> Int { try JSONDecoder().decode(LipSync.Account.self, from: Data(json.utf8)).clipsAtOnce }
        #expect(try atOnce("{}") == 1)
        #expect(try atOnce(#"{"limits":{"maxOutputDurationSeconds":300}}"#) == 1)
        #expect(try atOnce(#"{"limits":{"concurrency":1}}"#) == 1)
        #expect(try atOnce(#"{"limits":{"concurrency":3}}"#) == 3)
        #expect(try atOnce(#"{"limits":{"concurrency":3},"activeJobs":{"generations":1}}"#) == 2)
        #expect(try atOnce(#"{"limits":{"concurrency":3},"activeJobs":{"generations":9}}"#) == 1)
        #expect(try atOnce(#"{"limits":{"concurrency":50}}"#) == LipSync.Account.mostAtOnce)
    }

    @Test(.timeLimit(.minutes(2))) func clipsRunTogetherAndComeBackInOrder() async throws {
        let setup = try await setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        // Long enough that the next clip is cut and sent before the first is done.
        setup.server.state.withLock { $0.looks = 60; $0.allowed = 3 }
        let made = try await setup.run()
        #expect(made.problem == nil)
        #expect(made.takes.map(\.sourceStart) == setup.requests.map(\.sourceStart))
        setup.server.state.withLock { #expect($0.most > 1 && $0.most <= 3 && $0.started == 5) }
    }

    @Test(.timeLimit(.minutes(2))) func aPlanThatSaysNothingGetsOneAtATime() async throws {
        let setup = try await setup(clips: 3)
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock { $0.account = "{}" }
        #expect(try await setup.run().takes.count == 3)
        setup.server.state.withLock { #expect($0.most == 1 && $0.refused == 0) }
    }

    @Test(.timeLimit(.minutes(2))) func aFullAccountIsWaitedForNotFailed() async throws {
        let setup = try await setup(clips: 3)
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        // The plan said three, but another Mac of the account uses the room.
        setup.server.state.withLock { $0.allowed = 1; $0.looks = 40 }
        let made = try await setup.run()
        #expect(made.problem == nil && made.takes.count == 3)
        setup.server.state.withLock { #expect($0.refused > 0 && $0.started == 3) }
    }

    @Test(.timeLimit(.minutes(2))) func aFailedClipLeavesTheOthers() async throws {
        let setup = try await setup(clips: 4)
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock { $0.failing = [2] }
        let made = try await setup.run()
        #expect(made.takes.count == 3 && made.problem != nil)
        #expect(made.takes.map(\.sourceStart) == made.takes.map(\.sourceStart).sorted())
    }

    @Test(.timeLimit(.minutes(2))) func theLimitCountsClipsStillBeingMade() async throws {
        let setup = try await setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock { $0.looks = 40 }
        let ledger = PaidLedger(url: setup.folder.appendingPathComponent("paid.jsonl"))
        let clip = LipSync.estimate(seconds: setup.requests[0].seconds, model: .sync3)
        // Room for two clips and a half.
        try await PaidLedger.$current.withValue(ledger) {
            try await PaidLimits.$saved.withValue({ PaidLimits(dollars: clip * 2.5) }) {
                try await PaidLimits.$ask.withValue({ _, _ in .stop }) {
                    await #expect(throws: PaidAgain.Declined.self) { _ = try await setup.run() }
                }
            }
        }
        // What was under way is finished and kept; nothing past the limit was bought.
        setup.server.state.withLock { #expect($0.started == 2 && $0.running.isEmpty) }
        #expect(ledger.all().count == 2)
        #expect(LipSyncTakes.all(in: setup.takes).count == 2)
    }

    @Test(.timeLimit(.minutes(2))) func stopEndsEveryClip() async throws {
        let setup = try await setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock { $0.looks = 1_000_000 }
        let job = Task { try await setup.run() }
        while setup.server.state.withLock({ $0.started }) < 2 { try await Task.sleep(for: .milliseconds(20)) }
        job.cancel()
        await #expect(throws: CancellationError.self) { _ = try await job.value }
        #expect(setup.server.state.withLock { $0.started } <= 3)
    }
}
