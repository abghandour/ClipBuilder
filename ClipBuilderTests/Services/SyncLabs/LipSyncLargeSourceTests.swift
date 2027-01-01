import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

/// Recordings larger than Sync Labs takes, and trying a clip again.
@Suite("Lip sync large sources and retries")
struct LipSyncLargeSourceTests {
    /// Sync Labs' side: hands back the picture it was sent and records what it was asked.
    private nonisolated final class Server: Sendable {
        struct State {
            var keys: [String] = []
            var bodies: [Data] = []
            var uploads = 0
            var picture: URL?
            /// Answers to the generate and poll calls, in order; then COMPLETED.
            var script: [(status: Int, body: String)] = []
            var downloadFails = false
            var uploadsRefused = false
        }
        let state = Mutex(State())
        let folder: URL
        init(folder: URL) { self.folder = folder }

        func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
            let path = request.url?.path ?? ""
            let (status, body): (Int, String) = state.withLock { state in
                switch path {
                case "/v2/account": return (200, #"{"limits":{"maxOutputDurationSeconds":300}}"#)
                case "/v2/assets/upload" where state.uploadsRefused: return (401, "{}")
                case "/v2/assets/upload": return (200, #"{"uploadUrl":"https://upload.sync.so/1","url":"https://assets.sync.so/1"}"#)
                case "/v2/assets": return (200, #"{"id":"asset\#(state.uploads)"}"#)
                default:
                    if request.httpMethod == "POST" {
                        state.keys.append(request.value(forHTTPHeaderField: "Idempotency-Key") ?? "")
                        state.bodies.append(request.httpBody ?? Data())
                    }
                    return state.script.isEmpty
                        ? (200, #"{"id":"g1","status":"COMPLETED","outputUrl":"https://cdn.sync.so/out.mp4"}"#)
                        : state.script.removeFirst()
                }
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }

        nonisolated var client: SyncLabsClient {
            var client = SyncLabsClient(apiKey: "sk-test")
            client.transport = { self.answer($0) }
            client.uploader = { request, file in
                let kept = self.folder.appendingPathComponent("sent-\(UUID().uuidString).mp4")
                try FileManager.default.copyItem(at: file, to: kept)
                self.state.withLock {
                    $0.uploads += 1
                    if file.pathExtension == "mp4" { $0.picture = kept }
                }
                return HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            }
            client.downloader = { _, destination in
                let (picture, fails) = self.state.withLock { ($0.picture, $0.downloadFails) }
                if fails { throw URLError(.networkConnectionLost) }
                try FileManager.default.copyItem(at: picture!, to: destination)
            }
            return client
        }
    }

    private struct Setup {
        let folder: URL, takes: URL, server: Server, service: LipSyncService, request: LipSyncTakes.Request
        func run() async throws -> LipSyncService.Made {
            try await service.takes(for: [request], model: .sync3, scratch: folder, directory: takes, dubs: folder)
        }
    }

    private func setup(size: String, seconds: Double = 1, pixels: String = "yuv420p") async throws -> Setup {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lipsync-large-\(UUID().uuidString)")
        let takes = folder.appendingPathComponent("takes")
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("source.mp4")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "testsrc2=s=\(size):r=10:d=\(seconds)", "-f", "lavfi", "-i", "sine=d=\(seconds)",
                              "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", pixels, "-c:a", "aac", source.path], purpose: "test")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "sine=d=0.5", folder.appendingPathComponent("line.wav").path], purpose: "test")
        let server = Server(folder: folder)
        var service = LipSyncService()
        service.key = { "sk-test" }
        service.client = { _ in server.client }
        service.fingerprint = { _ in "f" }
        service.pollSeconds = 0.01
        return Setup(folder: folder, takes: takes, server: server, service: service,
                     request: .init(sourcePath: source.path, sourceStart: 0, sourceEnd: seconds,
                                    cues: [.init(audio: "line.wav", offset: 0.1, stretch: 1, seconds: 0.5)]))
    }

    @Test func onlyAFrameOverTheLimitIsSentSmaller() {
        #expect(LipSyncTakes.sentSize(width: 3840, height: 2160) == nil)
        #expect(LipSyncTakes.sentSize(width: 4096, height: 2160) == nil)
        #expect(LipSyncTakes.sentSize(width: 0, height: 0) == nil)
        #expect(LipSyncTakes.sentSize(width: 7680, height: 4320) == .init(width: 3840, height: 2160))
        #expect(LipSyncTakes.sentSize(width: 4320, height: 7680) == .init(width: 2160, height: 3840))
        for (width, height) in [(5312, 4648), (5120, 2880), (4096, 2162), (6144, 3456), (12288, 6480)] {
            let sent = LipSyncTakes.sentSize(width: width, height: height)!
            #expect(sent.width % 2 == 0 && sent.height % 2 == 0)
            #expect(sent.width * sent.height <= LipSyncTakes.maximumPixels)
            #expect(abs(Double(sent.width) / Double(sent.height) - Double(width) / Double(height)) < 0.005)
        }
    }

    @Test(.timeLimit(.minutes(3))) func an8KClipIsSentAt4KAndComesBackAt8K() async throws {
        let setup = try await setup(size: "7680x4320", seconds: 0.6)
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let made = try await setup.run()
        #expect(made.problem == nil)
        let take = try #require(made.takes.first)
        let sent = try #require(setup.server.state.withLock { $0.picture })
        #expect(await FFmpeg.dimensions(of: sent) == (3840, 2160))
        let video = URL(fileURLWithPath: take.path)
        #expect(await FFmpeg.dimensions(of: video) == (7680, 4320))
        // Frame for frame: a lost or added frame would slide the picture against the crops.
        #expect(await setup.service.frameCount(video) == setup.service.frameCount(URL(fileURLWithPath: setup.request.sourcePath)))
        #expect(await FFmpeg.hasAudioStream(video))
        #expect(LipSyncPending.read(take.key, in: setup.takes) == nil)
    }

    @Test func aSmallerClipIsSentAndKeptAsItWas() async throws {
        let setup = try await setup(size: "640x360")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let take = try #require(try await setup.run().takes.first)
        #expect(await FFmpeg.dimensions(of: URL(fileURLWithPath: take.path)) == (640, 360))
        let plain = LipSyncTakes.takeArguments(synced: "a", source: "b", start: 0, seconds: 1, output: "c")
        #expect(plain.contains("copy") && !plain.contains("-vf"))
        #expect(!LipSyncTakes.pictureArguments(source: "a", start: 0, seconds: 1, output: "c", encoder: []).contains("-vf"))
    }

    @Test func anInterruptedClipIsCollectedNotBoughtAgain() async throws {
        let setup = try await setup(size: "320x180")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock { $0.downloadFails = true }
        let ledger = PaidLedger(url: setup.folder.appendingPathComponent("paid.jsonl"))
        try await PaidLedger.$current.withValue(ledger) {
            let first = try await setup.run()
            #expect(first.takes.isEmpty && first.remedy == .retry)
            setup.server.state.withLock { $0.downloadFails = false }
            #expect(try await setup.run().takes.count == 1)
        }
        // Paid once, counted once.
        #expect(ledger.all().count == 1)
        setup.server.state.withLock {
            // The same key with the same body: Sync Labs answers with the video it already made.
            #expect($0.keys.count == 2 && Set($0.keys).count == 1)
            #expect($0.bodies[0] == $0.bodies[1])
            #expect($0.uploads == 2)
        }
    }

    @Test func twoJobsThatNeedTheSameClipPayOnce() async throws {
        let setup = try await setup(size: "320x180")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        async let a = setup.run()
        async let b = setup.run()
        let made = try await (a, b)
        #expect(made.0.takes.count == 1 && made.1.takes.count == 1)
        setup.server.state.withLock { #expect($0.keys.count == 1) }
    }

    @Test func aClipPaidForThatCameBackUnusableIsNotBoughtAgainQuietly() async throws {
        let setup = try await setup(size: "320x180")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let other = setup.folder.appendingPathComponent("other.mp4")
        try await FFmpeg.run(["-y", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=10:d=3", "-pix_fmt", "yuv420p", other.path], purpose: "test")
        var service = setup.service
        let client = setup.server.client
        service.client = { _ in
            var client = client
            client.downloader = { _, destination in try FileManager.default.copyItem(at: other, to: destination) }
            return client
        }
        service.askAgain = { _, _ in .stop }
        func run(_ service: LipSyncService) async throws -> Int {
            try await service.takes(for: [setup.request], model: .sync3, scratch: setup.folder, directory: setup.takes, dubs: setup.folder).takes.count
        }
        #expect(try await run(service) == 0)
        #expect(try await run(service) == 0)
        setup.server.state.withLock { #expect($0.keys.count == 1) }
        service.askAgain = { _, _ in .buy }
        service.client = { _ in client }
        #expect(try await run(service) == 1)
        setup.server.state.withLock { #expect($0.keys.count == 2) }
    }

    @Test func aTeammatesClipOutOfReachIsNeverBoughtQuietly() async throws {
        let setup = try await setup(size: "320x180")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let asked = Mutex<[PaidAgain.Kind]>([])
        let sharing = LipSyncTakeSharing(fetch: { keys, _, _ in .init(unreachable: Set(keys), reason: "Drive is down.") }, publish: { _, _ in })
        var service = setup.service
        service.askAgain = { kind, _ in asked.withLock { $0.append(kind) }; return .stop }
        await #expect(throws: PaidAgain.Declined.self) {
            _ = try await service.takes(for: [setup.request], model: .sync3, scratch: setup.folder, directory: setup.takes, dubs: setup.folder, sharing: sharing)
        }
        setup.server.state.withLock { #expect($0.keys.isEmpty) }
        #expect(asked.withLock { $0 } == [.lipSync(clips: 1, cost: LipSync.estimateLabel(seconds: setup.request.seconds, model: .sync3))])
        service.askAgain = { _, _ in .buy }
        #expect(try await service.takes(for: [setup.request], model: .sync3, scratch: setup.folder, directory: setup.takes, dubs: setup.folder, sharing: sharing).takes.count == 1)
    }

    @Test func aRefusedClipStartsOverWithANewKey() async throws {
        let setup = try await setup(size: "320x180")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock { $0.script = [(400, #"{"message":"The video resolution is too high."}"#)] }
        let first = try await setup.run()
        #expect(first.problem?.contains("resolution is too high") == true && first.remedy == .retry)
        #expect(try await setup.run().takes.count == 1)
        setup.server.state.withLock { #expect(Set($0.keys).count == 2 && $0.uploads == 4) }
    }

    @Test func anEarlierTryThatFailedMeanwhileIsReplacedAtOnce() async throws {
        let setup = try await setup(size: "320x180")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock { $0.script = [(503, "{}"), (200, #"{"id":"g1","status":"FAILED","error":"Lost"}"#)] }
        #expect(try await setup.run().takes.isEmpty)
        #expect(try await setup.run().takes.count == 1)
        setup.server.state.withLock { #expect($0.keys.count == 3 && $0.keys[0] == $0.keys[1] && $0.keys[2] != $0.keys[1]) }
    }

    /// Runs once with `script`, then again with the server well.
    private func triesTwice(_ script: [(status: Int, body: String)]) async throws -> (keys: [String], second: Int) {
        let setup = try await setup(size: "320x180")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock { $0.script = script }
        #expect(try await setup.run().takes.isEmpty)
        let second = try await setup.run().takes.count
        return (setup.server.state.withLock { $0.keys }, second)
    }

    @Test func aJobThatWasAcceptedIsNeverBoughtTwice() async throws {
        let accepted = (status: 200, body: #"{"id":"g1","status":"PROCESSING"}"#)
        // The key, the credit or the server gave out while waiting.
        for status in [401, 402, 400, 500] {
            let result = try await triesTwice([accepted, (status, "{}")])
            #expect(result.second == 1 && result.keys.count == 2 && Set(result.keys).count == 1, "\(status)")
        }
        // Sync Labs no longer knows the job.
        let gone = try await triesTwice([accepted, (404, "{}")])
        #expect(gone.second == 1 && Set(gone.keys).count == 2)
    }

    @Test func aRefusedKeyDoesNotLoseAPaidJob() async throws {
        let setup = try await setup(size: "320x180")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock { $0.downloadFails = true }
        #expect(try await setup.run().takes.isEmpty)
        // Revoked meanwhile: neither the saved job nor a new upload is let in.
        setup.server.state.withLock { $0.downloadFails = false; $0.script = [(401, "{}")]; $0.uploadsRefused = true }
        #expect(try await setup.run().takes.isEmpty)
        setup.server.state.withLock { $0.uploadsRefused = false }
        #expect(try await setup.run().takes.count == 1)
        setup.server.state.withLock { #expect($0.keys.count == 3 && Set($0.keys).count == 1) }
    }

    @Test func noCreditAndNothingToSyncDoNotStartOverAtOnce() async throws {
        let setup = try await setup(size: "320x180")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.server.state.withLock {
            $0.script = [(503, "{}"), (402, "{}"), (200, #"{"id":"g1","status":"NO_OP"}"#)]
        }
        for _ in 0..<3 { #expect(try await setup.run().takes.isEmpty) }
        setup.server.state.withLock { #expect($0.keys.count == 3 && Set($0.keys).count == 1 && $0.uploads == 2) }
    }

    @Test func aKeyUsedForAnotherRequestIsReplacedButABusyOneIsKept() async throws {
        let conflict = try await triesTwice([(503, "{}"), (409, #"{"message":"Conflict","errorCode":"IDEMPOTENCY_KEY_CONFLICT"}"#)])
        #expect(conflict.second == 1 && conflict.keys.count == 3 && Set(conflict.keys).count == 2)
        let busy = try await triesTwice([(409, #"{"message":"Busy","errorCode":"IDEMPOTENCY_IN_PROGRESS"}"#)])
        #expect(busy.second == 1 && Set(busy.keys).count == 1)
    }

    @Test(.timeLimit(.minutes(3))) func aLargeSourceWithAnOddSideStillMakesATake() async throws {
        let setup = try await setup(size: "5120x2879", seconds: 0.4, pixels: "yuv444p")
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let take = try #require(try await setup.run().takes.first)
        #expect(await FFmpeg.dimensions(of: URL(fileURLWithPath: take.path)) == (5120, 2878))
    }

    @Test func aSavedRequestRunsOutBeforeItsKeyDoes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lipsync-pending-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        try LipSyncPending(idempotencyKey: "k", body: Data("{}".utf8),
                           created: start).write("take", in: folder)
        #expect(LipSyncPending.read("take", in: folder, now: start + 3600)?.idempotencyKey == "k")
        #expect(LipSyncPending.read("take", in: folder, now: start + 7 * 24 * 3600) == nil)
        #expect(LipSyncTakes.all(in: folder).isEmpty)
    }

    @Test func onlyAKeyProblemPointsToSettings() throws {
        #expect(LipSyncReport.remedy(for: SyncLabsError.missingKey) == .settings)
        #expect(LipSyncReport.remedy(for: SyncLabsError.keyRejected(nil)) == .settings)
        #expect(LipSyncReport.remedy(for: SyncLabsError.rejected("too high")) == .retry)
        #expect(LipSyncReport.remedy(for: URLError(.timedOut)) == .retry)
        let old = try JSONDecoder().decode(LipSyncReport.self, from: Data(#"{"clips":2,"synced":1,"reason":"Busy"}"#.utf8))
        #expect(old.remedy == nil && old.warning != nil)
    }
}
