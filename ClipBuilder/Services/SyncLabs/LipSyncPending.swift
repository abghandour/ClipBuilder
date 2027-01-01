import Foundation

/// A take Sync Labs was asked for and has not delivered yet: the exact
/// request and its idempotency key, beside where the take will be. Sync Labs
/// answers a resent key with the same generation only when the body is the
/// same too, and every upload gets new asset ids, so a later try has to send
/// the saved request to collect a video that is already running or paid for.
nonisolated struct LipSyncPending: Codable, Equatable, Sendable {
    var idempotencyKey: String
    /// The bytes that were sent, not the request: encoding it again could
    /// order its keys differently after a relaunch, or differ after an update.
    var body: Data
    var created: Date
    /// Why the video it brought could not be used. It was paid for, so a new
    /// request waits for a yes. Optional: older files have none.
    var rejected: String? = nil
    /// Counted in Settings › Paid Services: collecting it again costs nothing.
    var billed: Bool? = nil

    /// Sync Labs keeps a key for seven days.
    static let lifetime: TimeInterval = 6 * 24 * 3600

    /// Not `.json`: `LipSyncTakes.all` reads every sidecar with that name.
    static func file(_ key: String, in directory: URL) -> URL { directory.appendingPathComponent("\(key).pending") }

    /// The request to resend, or nil when there is none or its key ran out.
    static func read(_ key: String, in directory: URL, now: Date = Date()) -> LipSyncPending? {
        guard let data = try? Data(contentsOf: file(key, in: directory)),
              let pending = try? JSONDecoder().decode(LipSyncPending.self, from: data),
              now.timeIntervalSince(pending.created) < lifetime else { return nil }
        return pending
    }

    func write(_ key: String, in directory: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.file(key, in: directory), options: .atomic)
    }

    static func remove(_ key: String, in directory: URL) {
        try? FileManager.default.removeItem(at: file(key, in: directory))
    }

    /// What an error leaves of the saved request.
    enum Verdict: Equatable {
        /// It may still be running, finished or accepted: send it again next time.
        case keep
        /// Nothing came of it and asking again would say the same.
        case forget
        /// Nothing came of it: a new request can be made at once.
        case startOver
    }

    /// Sync Labs refused to start the job.
    static func verdict(onStarting error: Error) -> Verdict {
        switch error as? SyncLabsError {
        // The account check passed with this key, so what it may not use is the saved uploads.
        case .rejected, .requestConflict, .keyRejected: .startOver
        // Other 409s say it is still being submitted.
        case .http(let status, _): (400..<500).contains(status) && status != 408 && status != 409 ? .startOver : .keep
        // No credit starts nothing, and the same request is good once there is some.
        default: .keep
        }
    }

    /// The job was accepted, so it may be paid for: only its absence settles it.
    static func verdict(onPolling error: Error) -> Verdict {
        if case .http(404, _) = error as? SyncLabsError { return .startOver }
        return .keep
    }
}
