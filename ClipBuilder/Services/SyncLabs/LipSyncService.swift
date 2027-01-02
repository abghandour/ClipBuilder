import Foundation
import Synchronization

/// One lip-sync pass over a finished reel: upload the reel and its audio to
/// Sync Labs, wait, download, and put the synced picture under the reel's
/// own audio. docs/Lip-Sync-Plan.md has the steps and their limits.
nonisolated struct LipSyncService: Sendable {
    enum Result: Equatable, Sendable {
        case synced
        /// Sync Labs changed nothing; the reel is as it was.
        case unchanged(String)
    }

    var key: @Sendable () throws -> String? = { try ServiceKeys.syncLabs() }
    var client: @Sendable (String) -> SyncLabsClient = { SyncLabsClient(apiKey: $0) }
    var duration: @Sendable (URL) async -> Double = { await FFmpeg.duration(of: $0) }
    /// How long the picture itself runs: the first video stream, not the
    /// container, which a longer audio track would stretch.
    var pictureDuration: @Sendable (URL) async -> Double = { url in
        let text = try? await FFmpeg.probe(["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=duration",
                                            "-of", "default=noprint_wrappers=1:nokey=1", url.path])
        if let seconds = text.flatMap({ Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), seconds > 0 { return seconds }
        return await FFmpeg.duration(of: url)
    }
    var ffmpeg: @Sendable ([String]) async throws -> Void = { try await FFmpeg.run($0, purpose: "lip sync") }
    /// Seconds between two looks at the generation, and the longest wait.
    var pollSeconds = 5.0
    var timeoutSeconds = 3600.0
    /// How long a clip waits for room on the account before it is given up.
    var busySeconds = 600.0

    /// The model Settings names. Read from disk: the pass runs off the main actor.
    static func chosenModel() -> LipSync.Model { LipSync.model(SettingsStore.loadSettings().ai.lipSync?.model) }

    /// Posted when the key is saved or removed in Settings.
    static let keyChanged = Notification.Name("LipSyncService.keyChanged")

    static var hasKey: Bool { keyState == true }

    /// Whether a key is saved; nil when the keychain could not be read, which
    /// is not the same as having none.
    static var keyState: Bool? {
        do { return try ServiceKeys.syncLabs()?.isEmpty == false } catch { return nil }
    }

    /// `keyState` read once and kept until Settings saves or removes the key.
    /// For code that runs while views draw: each keychain read of an ad-hoc
    /// build can raise a password prompt.
    @MainActor static var rememberedKeyState: Bool? {
        if let memo = KeyStateMemo.value { return memo }
        if KeyStateMemo.observer == nil {
            KeyStateMemo.observer = NotificationCenter.default.addObserver(forName: keyChanged, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { KeyStateMemo.value = nil }
            }
        }
        let state = keyState
        KeyStateMemo.value = .some(state)
        return state
    }

    /// Replaces `reel` with its lip-synced version. Throws without touching it when anything fails.
    @concurrent
    func sync(reel: URL, model: LipSync.Model, scratch: URL,
              log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Result {
        guard let key = try key()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw SyncLabsError.missingKey
        }
        let client = client(key)
        let seconds = await duration(reel)
        guard seconds > 0 else { throw SyncLabsError.failed("The reel could not be read for lip sync.") }
        let account = try await client.account()
        if let limit = account.limits?.maxOutputDurationSeconds, limit > 0, seconds > limit + 0.5 {
            throw SyncLabsError.tooLong(seconds: seconds, limit: limit)
        }
        log("Lip sync with \(model.label): \(LipSync.length(seconds)), \(LipSync.estimateLabel(seconds: seconds, model: model)) on your Sync Labs account")

        try await PaidLimits.check(.lipSync, adding: LipSync.estimate(seconds: seconds, model: model))
        let work = scratch.appendingPathComponent("lipsync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let audio = work.appendingPathComponent("reel.wav")
        try await ffmpeg(LipSync.audioArguments(source: reel.path, output: audio.path))
        try Task.checkCancellation()

        log("Lip sync: uploading the reel…")
        // Generic names: no reel title, profile or person leaves this Mac.
        let videoAsset = try await client.upload(reel, as: "reel.mp4", contentType: "video/mp4", type: "VIDEO")
        try Task.checkCancellation()
        let audioAsset = try await client.upload(audio, as: "reel.wav", contentType: "audio/wav", type: "AUDIO")
        try Task.checkCancellation()

        var generation = try await client.generate(LipSync.request(videoAsset: videoAsset, audioAsset: audioAsset, model: model),
                                                   idempotencyKey: UUID().uuidString)
        log("Lip sync: Sync Labs is re-timing the mouths…")
        let started = Date()
        var synced: URL?
        waiting: while true {
            switch LipSync.outcome(generation) {
            case .done(let url):
                synced = url
                PaidLedger.current.record(.lipSync, model: model.rawValue, estimated: LipSync.estimate(seconds: seconds, model: model), seconds: seconds)
                break waiting
            case .unchanged(let reason):
                return .unchanged(reason)
            case .failed(let reason):
                throw SyncLabsError.failed("Sync Labs could not lip-sync this reel: \(reason)")
            case .waiting:
                guard Date().timeIntervalSince(started) < timeoutSeconds else { throw SyncLabsError.timedOut }
                try await Task.sleep(for: .seconds(pollSeconds))
                generation = try await client.generation(generation.id)
            }
        }
        guard let synced else { throw SyncLabsError.failed("Sync Labs finished without a video to download.") }

        log("Lip sync: downloading the result…")
        let downloaded = work.appendingPathComponent("synced.mp4")
        try await client.download(synced, to: downloaded)
        try Task.checkCancellation()
        // Measured before the mux: the reel's own audio would lend a short picture its length.
        let length = await pictureDuration(downloaded)
        guard LipSync.sameLength(length, as: seconds) else {
            throw SyncLabsError.failed("The synced video is \(LipSync.length(length)) long and the reel is \(LipSync.length(seconds)); the reel was kept as it was.")
        }
        let muxed = work.appendingPathComponent("muxed.mp4")
        try await ffmpeg(LipSync.muxArguments(synced: downloaded.path, original: reel.path, output: muxed.path))
        guard LipSync.sameLength(await pictureDuration(muxed), as: seconds) else {
            throw SyncLabsError.failed("The synced video could not be joined with the reel's audio; the reel was kept as it was.")
        }
        // Staged beside the reel and swapped in one step: a failed copy never costs the reel.
        let staged = reel.deletingLastPathComponent().appendingPathComponent(".lipsync-\(UUID().uuidString).mp4")
        do {
            try FileManager.default.copyItem(at: muxed, to: staged)
            try Task.checkCancellation()
            _ = try FileManager.default.replaceItemAt(reel, withItemAt: staged)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        return .synced
    }

    // MARK: Takes

    /// Asked before paying for what the team, or this Mac, already paid for.
    var askAgain: PaidAgain.Ask = { await PaidAgainPrompt.shared.ask($0, reason: $1) }
    /// Two jobs that need the same clip: the second waits and reuses it.
    private static let making = KeyedLock()

    var fingerprint: @Sendable (URL) throws -> String = { try SourceIdentityCache.shared.fingerprint(of: $0) }
    var encoder: @Sendable () -> [String] = { FFmpeg.encodeArgs }
    var dimensions: @Sendable (URL) async -> (width: Int, height: Int) = { await FFmpeg.dimensions(of: $0) }

    var frameCount: @Sendable (URL) async -> Int = { url in
        let text = try? await FFmpeg.probe(["-v", "error", "-select_streams", "v:0", "-count_packets", "-show_entries",
                                            "stream=nb_read_packets", "-of", "default=noprint_wrappers=1:nokey=1", url.path])
        return text.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
    }

    /// The takes a render reads from, and why any are missing.
    struct Made: Sendable {
        var takes: [LipSyncTakes.Substitute] = []
        /// The first failure, for the reel's `LipSyncReport`, and what helps.
        var problem: String?
        var remedy: LipSyncReport.Remedy?
    }

    /// What a timeline keeps of the lip sync already paid for. Never buys:
    /// clips without a saved take keep their own picture.
    struct Saved: Equatable, Sendable {
        /// Clips with dubbed speech that could be lip-synced.
        var clips = 0
        var takes: [LipSyncTakes.Substitute] = []

        /// "Lip sync kept on 2 of 3 clips", nil when none is saved.
        var label: String? {
            guard !takes.isEmpty else { return nil }
            return takes.count >= clips ? "Lip sync kept" : "Lip sync kept on \(takes.count) of \(clips) clips"
        }

        /// Why the others go without, in a sentence; nil when all are kept.
        var detail: String? {
            guard !takes.isEmpty, takes.count < clips else { return nil }
            return "The dubbed words or the cut changed on the other \(clips - takes.count == 1 ? "clip" : "clips"), so the mouths there follow the original. Make the reel again in the AI Wizard to lip-sync them."
        }
    }

    /// The saved takes the document's dubbed clips can read from, whichever
    /// model made them. With `sharing`, also those a teammate paid for.
    @concurrent
    func saved(for document: TimelineDocument, scenes: [SceneRecord], database: Database,
               directory: URL = LipSyncTakes.directory, scratch: URL = FileManager.default.temporaryDirectory,
               sharing: LipSyncTakeSharing? = nil,
               log: @escaping @Sendable (String) -> Void = { _ in }) async -> Saved {
        guard document.dub?.keepsLipSync == true, document.dubLines?.isEmpty == false else { return Saved() }
        let byID = Dictionary(scenes.map { ($0.id, $0.videoPath) }, uniquingKeysWith: { first, _ in first })
        let sourcePath = { (clip: TimelineClip) in clip.videoFile ?? clip.sceneID.flatMap { byID[$0] } }
        let places = await LipSyncFaces.places(paths: Set(document.videoTrack.compactMap(sourcePath)), database: database)
        let requests = LipSyncTakes.requests(document: document, places: places, sourcePath: sourcePath)
            .filter { FileManager.default.fileExists(atPath: $0.sourcePath) }
        return await saved(requests, directory: directory, scratch: scratch, sharing: sharing, log: log)
    }

    @concurrent
    func saved(_ requests: [LipSyncTakes.Request], directory: URL = LipSyncTakes.directory,
               scratch: URL = FileManager.default.temporaryDirectory, sharing: LipSyncTakeSharing? = nil,
               log: @escaping @Sendable (String) -> Void = { _ in }) async -> Saved {
        var result = Saved(clips: requests.count)
        var left = requests
        let chosen = Self.chosenModel()
        for model in [chosen] + LipSync.Model.allCases.filter({ $0 != chosen }) where !left.isEmpty {
            guard let made = try? await takes(for: left, model: model, scratch: scratch, directory: directory,
                                              sharing: sharing, buying: false) else { continue }
            result.takes += made.takes
            left.removeAll { request in
                made.takes.contains { $0.sourcePath == request.sourcePath && $0.sourceStart == request.sourceStart && $0.sourceEnd == request.sourceEnd }
            }
        }
        if let label = result.label { log(label + (result.detail.map { ". " + $0 } ?? "")) }
        return result
    }

    /// Makes the takes that are missing and returns every one a render can
    /// read from. A stretch that fails is logged and left out, with the
    /// first reason in `problem`: that clip renders from its source.
    @concurrent
    func takes(for requests: [LipSyncTakes.Request], model: LipSync.Model, scratch: URL,
               directory: URL = LipSyncTakes.directory, dubs: URL = DubSynthesizer.cacheDirectory,
               sharing: LipSyncTakeSharing? = nil, buying: Bool = true,
               log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Made {
        guard !requests.isEmpty else { return Made() }
        var ready: [LipSyncTakes.Substitute] = []
        var missing: [(request: LipSyncTakes.Request, key: String)] = []
        let onDisk = LipSyncTakes.all(in: directory)
        var prints: [String: String] = [:]
        for request in requests {
            let print = try fingerprint(URL(fileURLWithPath: request.sourcePath))
            prints[request.sourcePath] = print
            let key = LipSyncTakes.key(request, sourceFingerprint: print, model: model)
            if let take = LipSyncTakes.covering(request, fingerprint: print, model: model, in: onDisk) {
                // A longer take with the same lines: nothing to buy.
                // Only this request's range was checked against its lines.
                ready.append(.init(sourcePath: request.sourcePath, sourceStart: request.sourceStart,
                                   sourceEnd: request.sourceEnd, path: LipSyncTakes.video(take.key, in: directory).path,
                                   key: take.key, takeStart: take.sourceStart))
            } else if onDisk.contains(where: { $0.key == key }) {
                // A readable sidecar with its video; a broken pair is made again.
                ready.append(.init(sourcePath: request.sourcePath, sourceStart: request.sourceStart,
                                   sourceEnd: request.sourceEnd, path: LipSyncTakes.video(key, in: directory).path, key: key,
                                   takeStart: request.sourceStart))
            } else {
                missing.append((request, key))
            }
        }
        // What this Mac already has goes to the team; what a teammate already paid for comes from it.
        if let sharing {
            for take in ready { await sharing.publish(take.key, directory) }
            if !missing.isEmpty {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let fetched = try await shared(missing, model: model, sharing: sharing, directory: directory, buying: buying, log: log)
                var usable: Set<String> = []
                let arrived = LipSyncTakes.all(in: directory)
                for item in missing where fetched.contains(item.key) {
                    // The sidecar came without a path; here it names this Mac's recording.
                    guard var take = arrived.first(where: { $0.key == item.key }) else { continue }
                    usable.insert(item.key)
                    take.sourcePath = item.request.sourcePath
                    take.fingerprint = prints[item.request.sourcePath]
                    try LipSyncTakes.write(take, in: directory)
                    ready.append(.init(sourcePath: item.request.sourcePath, sourceStart: item.request.sourceStart,
                                       sourceEnd: item.request.sourceEnd, path: LipSyncTakes.video(item.key, in: directory).path,
                                       key: item.key, takeStart: item.request.sourceStart))
                }
                if !usable.isEmpty {
                    missing.removeAll { usable.contains($0.key) }
                    log("Lip sync: \(usable.count) clips came from your team's shared takes")
                    NotificationCenter.default.post(name: LipSyncTakes.changed, object: nil)
                }
            }
        }
        let reused = ready.reduce(0) { $0 + ($1.sourceEnd - $1.sourceStart) }
        if buying, reused > 0 {
            PaidLedger.current.record(.lipSync, model: model.rawValue, estimated: LipSync.estimate(seconds: reused, model: model),
                                      seconds: reused, reused: true)
        }
        let owed = missing.reduce(0) { $0 + $1.request.seconds }
        if missing.isEmpty {
            log("Lip sync: all \(ready.count) clips reuse earlier takes (\(LipSync.length(reused))); nothing sent to Sync Labs")
            return Made(takes: ready)
        }
        guard buying else { return Made(takes: ready) }
        // Takes already on disk are used whatever happens to the missing ones.
        let saved: String?
        do { saved = try key() } catch {
            // A locked keychain is not a missing key.
            log("Lip sync: \(missing.count) clips kept without it: \(error.localizedDescription)")
            return Made(takes: ready, problem: error.localizedDescription, remedy: LipSyncReport.remedy(for: error))
        }
        guard let key = saved?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            log("Lip sync: \(missing.count) clips kept without it: \(SyncLabsError.missingKey.localizedDescription)")
            return Made(takes: ready, problem: LipSyncReport.missingKey, remedy: .settings)
        }
        let client = client(key)
        let account: LipSync.Account
        do {
            account = try await client.account()
        } catch {
            try Task.checkCancellation()
            log("Lip sync: \(missing.count) clips kept without it: \(error.localizedDescription)")
            return Made(takes: ready, problem: error.localizedDescription, remedy: LipSyncReport.remedy(for: error))
        }
        let limit = account.limits?.maxOutputDurationSeconds
        log("Lip sync with \(model.label): \(missing.count) of \(requests.count) clips to make, \(LipSync.length(owed)), "
            + "\(LipSync.estimateLabel(seconds: owed, model: model)) on your Sync Labs account"
            + (ready.isEmpty ? "" : "; \(ready.count) reuse earlier takes (\(LipSync.length(reused)))"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let spending = LipSyncSpending()
        /// One clip, made or not. Throws only when the whole job is stopped.
        @Sendable func outcome(_ index: Int) async throws -> Swift.Result<LipSyncTakes.Substitute, Error> {
            try Task.checkCancellation()
            let item = missing[index], request = item.request
            do {
                if let limit, limit > 0, request.seconds > limit + 0.5 {
                    throw SyncLabsError.tooLong(seconds: request.seconds, limit: limit)
                }
                log("Lip sync: clip \(index + 1) of \(missing.count) (\(LipSync.length(request.seconds)))…")
                let lock = directory.path + "/" + item.key
                try await Self.making.acquire(lock)
                defer { Task { await Self.making.release(lock) } }
                // Another job may have made it while this one waited.
                if !LipSyncTakes.all(in: directory).contains(where: { $0.key == item.key }) {
                  try await make(request, key: item.key, fingerprint: prints[request.sourcePath], model: model,
                                 client: client, spending: spending, scratch: scratch, directory: directory, dubs: dubs, log: log)
                }
                await sharing?.publish(item.key, directory)
                return .success(.init(sourcePath: request.sourcePath, sourceStart: request.sourceStart,
                                      sourceEnd: request.sourceEnd, path: LipSyncTakes.video(item.key, in: directory).path, key: item.key,
                                      takeStart: request.sourceStart))
            } catch is CancellationError {
                throw CancellationError()
            } catch let declined as PaidAgain.Declined {
                return .failure(declined)
            } catch {
                // Stop during an upload or download surfaces as URLError.cancelled.
                try Task.checkCancellation()
                log("Lip sync: clip \(index + 1) kept without it: \(error.localizedDescription)")
                return .failure(error)
            }
        }
        let made = try await withThrowingTaskGroup(of: (index: Int, outcome: Swift.Result<LipSyncTakes.Substitute, Error>).self) { group in
            var made: [Int: Swift.Result<LipSyncTakes.Substitute, Error>] = [:]
            var next = 0
            var declined: PaidAgain.Declined?
            func start() {
                let index = next
                next += 1
                group.addTask { (index, try await outcome(index)) }
            }
            while next < min(account.clipsAtOnce, missing.count) { start() }
            while let (index, outcome) = try await group.next() {
                made[index] = outcome
                if case .failure(let error as PaidAgain.Declined) = outcome { declined = declined ?? error }
                else { log("PROGRESS: \(Double(made.count) / Double(missing.count))") }
                // After a no, nothing more is started; what is already paid for is finished and kept.
                if declined == nil, next < missing.count { start() }
            }
            if let declined { throw declined }
            return made
        }
        // In the order of the clips, whichever was done first.
        var problem: String?
        var remedy: LipSyncReport.Remedy?
        for index in missing.indices {
            switch made[index] {
            case .success(let take): ready.append(take)
            case .failure(let error) where problem == nil:
                problem = error.localizedDescription
                remedy = LipSyncReport.remedy(for: error)
            case .failure, nil: break
            }
        }
        return Made(takes: ready, problem: problem, remedy: remedy)
    }

    /// The clips a teammate paid for, brought here. Where Drive won't give
    /// them, the person is asked before anything is bought again.
    private func shared(_ missing: [(request: LipSyncTakes.Request, key: String)], model: LipSync.Model,
                        sharing: LipSyncTakeSharing, directory: URL, buying: Bool,
                        log: @escaping @Sendable (String) -> Void) async throws -> Set<String> {
        var fetched = try await sharing.fetch(missing.map(\.key), directory, log)
        var keys = fetched.keys
        while buying, !fetched.unreachable.isEmpty {
            let owed = missing.filter { fetched.unreachable.contains($0.key) }.reduce(0) { $0 + $1.request.seconds }
            let kind = PaidAgain.Kind.lipSync(clips: fetched.unreachable.count, cost: LipSync.estimateLabel(seconds: owed, model: model))
            let answer = await askAgain(kind, fetched.reason ?? "Google Drive did not answer.")
            try Task.checkCancellation()
            switch answer {
            case .buy: return keys
            case .stop: throw PaidAgain.Declined(kind: kind)
            case .tryAgain:
                fetched = try await sharing.fetch(Array(fetched.unreachable), directory, log)
                keys.formUnion(fetched.keys)
            }
        }
        return keys
    }

    /// Asks again while the account is at its limit: clips made side by side,
    /// here or for another reel, make room for each other as they finish.
    private func whenThereIsRoom<T: Sendable>(log: @Sendable (String) -> Void = { _ in }, _ ask: () async throws -> T) async throws -> T {
        let started = Date()
        var isWaiting = false
        while true {
            do { return try await ask() } catch SyncLabsError.tooManyRequests where Date().timeIntervalSince(started) < busySeconds {
                if !isWaiting { log("Lip sync: waiting for Sync Labs to finish other clips of this account…") }
                isWaiting = true
                try await Task.sleep(for: .seconds(pollSeconds * 2))
            }
        }
    }

    private func make(_ request: LipSyncTakes.Request, key: String, fingerprint: String?, model: LipSync.Model, client: SyncLabsClient,
                      spending: LipSyncSpending, scratch: URL, directory: URL, dubs: URL, log: @Sendable (String) -> Void) async throws {
        let work = scratch.appendingPathComponent("lipsync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        defer { spending.release(key) }
        let picture = work.appendingPathComponent("clip.mp4"), speech = work.appendingPathComponent("clip.wav")
        // Sync Labs takes 4K at most: a larger recording is sent smaller and brought back to its size below.
        let full = await dimensions(URL(fileURLWithPath: request.sourcePath))
        let sent = LipSyncTakes.sentSize(width: full.width, height: full.height)
        if let sent {
            log("Lip sync: the recording is \(full.width)×\(full.height), so the clip is sent at \(sent.width)×\(sent.height)")
        }
        try await ffmpeg(LipSyncTakes.pictureArguments(source: request.sourcePath, start: request.sourceStart,
            seconds: request.seconds, output: picture.path, encoder: encoder(), scaledTo: sent))
        try Task.checkCancellation()
        let seconds = await pictureDuration(picture)
        guard seconds > 0 else { throw SyncLabsError.failed("The clip could not be cut for lip sync.") }

        /// Uploads the clip and saves the request before it is sent, so an interrupted one can be collected.
        func fresh() async throws -> LipSyncPending {
            try await spending.reserve(LipSync.estimate(seconds: seconds, model: model), for: key)
            try await ffmpeg(LipSyncTakes.speechArguments(
                cues: request.cues.map { (dubs.appendingPathComponent($0.audio).path, $0) },
                seconds: request.seconds, output: speech.path))
            try Task.checkCancellation()
            let size = await dimensions(picture)
            let speaker = await LipSyncFaces.detection(picture: picture, request: request, frames: await frameCount(picture),
                                                       seconds: seconds, width: size.width, height: size.height)
            // Generic names: no title, profile or person leaves this Mac.
            let videoAsset = try await client.upload(picture, as: "clip.mp4", contentType: "video/mp4", type: "VIDEO")
            try Task.checkCancellation()
            let audioAsset = try await client.upload(speech, as: "clip.wav", contentType: "audio/wav", type: "AUDIO")
            try Task.checkCancellation()
            let pending = LipSyncPending(idempotencyKey: UUID().uuidString,
                                         body: try JSONEncoder().encode(LipSync.request(
                                             videoAsset: videoAsset, audioAsset: audioAsset, model: model, speaker: speaker)),
                                         created: Date())
            try spending.goOn()
            try pending.write(key, in: directory)
            return pending
        }
        /// An unusable clip's request, when this one is made in its place.
        var replaced: LipSyncPending?
        /// The finished video's address, or nil when nothing came of `pending`
        /// and `startingOver` allows a new request in its place.
        func result(of pending: LipSyncPending, startingOver: Bool) async throws -> URL? {
            func settle(_ verdict: LipSyncPending.Verdict, _ error: Error) throws {
                // Starting over writes the new request over this one once its
                // uploads are through: until then this one stays, in case the
                // key was the problem and the job is there after all.
                if verdict == .startOver, startingOver { return }
                if verdict != .keep { LipSyncPending.remove(key, in: directory) }
                throw error
            }
            var generation: LipSync.Generation
            do {
                generation = try await whenThereIsRoom(log: log) {
                    // An earlier try may be paid for already; a new one is not before Sync Labs takes it.
                    if !startingOver { try spending.goOn() }
                    return try await client.generate(body: pending.body, idempotencyKey: pending.idempotencyKey)
                }
            } catch let declined as PaidAgain.Declined {
                // Never taken by Sync Labs. What it replaced says the clip came back unusable once: that stays known.
                if let replaced { try? replaced.write(key, in: directory) } else { LipSyncPending.remove(key, in: directory) }
                throw declined
            } catch {
                try settle(LipSyncPending.verdict(onStarting: error), error)
                return nil
            }
            let started = Date()
            while true {
                switch LipSync.outcome(generation) {
                case .done(let url):
                    if pending.billed != true {
                        spending.record(LipSync.estimate(seconds: seconds, model: model), model: model, seconds: seconds, for: key)
                        var counted = pending
                        counted.billed = true
                        try? counted.write(key, in: directory)
                    }
                    return url
                case .unchanged(let reason):
                    try settle(.forget, SyncLabsError.failed("Sync Labs changed nothing: \(reason)"))
                    return nil
                case .failed(let reason):
                    try settle(.startOver, SyncLabsError.failed("Sync Labs could not lip-sync this clip: \(reason)"))
                    return nil
                case .waiting:
                    guard Date().timeIntervalSince(started) < timeoutSeconds else { throw SyncLabsError.timedOut }
                    try await Task.sleep(for: .seconds(pollSeconds))
                    do {
                        let id = generation.id
                        generation = try await whenThereIsRoom { try await client.generation(id) }
                    } catch {
                        try settle(LipSyncPending.verdict(onPolling: error), error)
                        return nil
                    }
                }
            }
        }
        var finished: URL?
        if let earlier = LipSyncPending.read(key, in: directory), let reason = earlier.rejected {
            try spending.goOn()
            let cost = LipSync.estimateLabel(seconds: request.seconds, model: model)
            guard await askAgain(.unusableLipSync(cost: cost), reason) == .buy else { throw SyncLabsError.failed(reason) }
            try Task.checkCancellation()
            replaced = earlier
        } else if let earlier = LipSyncPending.read(key, in: directory) {
            log("Lip sync: collecting this clip from an earlier try…")
            finished = try await result(of: earlier, startingOver: true)
        }
        if finished == nil { finished = try await result(of: try await fresh(), startingOver: false) }
        guard let synced = finished else { throw SyncLabsError.failed("Sync Labs finished without a video to download.") }
        let downloaded = work.appendingPathComponent("synced.mp4")
        // Kept on file until the video is here: a failed download is not paid for again.
        try await client.download(synced, to: downloaded)
        try Task.checkCancellation()
        // A take stands in for the source frame for frame: a different length would slide every later frame.
        func reject(_ reason: String) -> SyncLabsError {
            if var paid = LipSyncPending.read(key, in: directory) {
                paid.rejected = reason
                try? paid.write(key, in: directory)
            }
            return .failed(reason)
        }
        guard LipSync.sameLength(await pictureDuration(downloaded), as: seconds, tolerance: 0.1) else {
            throw reject("the synced clip came back a different length")
        }
        // Crops and cameras are measured on the source frame.
        guard await dimensions(downloaded) == dimensions(picture) else {
            throw reject("the synced clip came back at a different size")
        }
        let take = work.appendingPathComponent("take.mp4")
        try await ffmpeg(LipSyncTakes.takeArguments(synced: downloaded.path, source: request.sourcePath,
            start: request.sourceStart, seconds: request.seconds, output: take.path,
            // Even sides: 4:2:0 video has no others.
            restoredTo: sent == nil ? nil : .init(width: full.width / 2 * 2, height: full.height / 2 * 2)))
        guard LipSync.sameLength(await pictureDuration(take), as: seconds, tolerance: 0.1) else {
            throw SyncLabsError.failed("the synced clip could not be joined with its sound")
        }
        try Task.checkCancellation()
        let destination = LipSyncTakes.video(key, in: directory)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: take, to: destination)
        try LipSyncTakes.write(.init(key: key, sourcePath: request.sourcePath, sourceStart: request.sourceStart,
            sourceEnd: request.sourceEnd, model: model.rawValue, created: Date(), cues: request.cues, fingerprint: fingerprint), in: directory)
        LipSyncPending.remove(key, in: directory)
        NotificationCenter.default.post(name: LipSyncTakes.changed, object: nil)
    }
}

/// What one job's clips cost while they are being made. The monthly limit
/// counts a clip once Sync Labs has finished it, so clips made side by side
/// also have to count each other. A no to one of them is a no to all that
/// Sync Labs has not taken yet.
nonisolated final class LipSyncSpending: Sendable {
    private let held = Mutex<[String: Double]>([:])
    private let declined = Mutex<PaidAgain.Declined?>(nil)
    private let asking = KeyedLock()

    /// Throws once the person has said no to spending more on this job.
    func goOn() throws { if let declined = declined.withLock({ $0 }) { throw declined } }

    /// Asks when this clip, with the others under way, goes past the limit.
    /// One clip at a time: the next one waits for the answer, and follows it.
    func reserve(_ amount: Double, for key: String) async throws {
        try await asking.acquire("")
        do { try await ask(amount, for: key) } catch {
            await asking.release("")
            throw error
        }
        await asking.release("")
    }

    private func ask(_ amount: Double, for key: String) async throws {
        try goOn()
        let (others, entries) = held.withLock { held in
            let others = held.reduce(0) { $0 + ($1.key == key ? 0 : $1.value) }
            held[key] = amount
            return (others, PaidLedger.current.all())
        }
        do { try await PaidLimits.check(.lipSync, adding: amount + others, entries: entries) } catch {
            if let no = error as? PaidAgain.Declined { declined.withLock { $0 = no } }
            release(key)
            throw error
        }
    }

    /// Made and charged: from here on the ledger counts it.
    func record(_ amount: Double, model: LipSync.Model, seconds: Double, for key: String) {
        held.withLock { held in
            PaidLedger.current.record(.lipSync, model: model.rawValue, estimated: amount, seconds: seconds)
            held[key] = nil
        }
    }

    func release(_ key: String) { held.withLock { $0[key] = nil } }
}

@MainActor private enum KeyStateMemo {
    static var value: Bool??
    static var observer: NSObjectProtocol?
}
