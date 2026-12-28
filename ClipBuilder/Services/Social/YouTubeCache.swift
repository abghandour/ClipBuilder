import CryptoKit
import Foundation
import Synchronization

/// What was last read from YouTube for one profile. YouTube's rules: gone
/// after 30 days unless read again, and as soon as the user disconnects.
nonisolated struct YouTubeCache: Codable, Sendable, Equatable {
    static let lifetime: TimeInterval = 30 * 86400

    var channel: YouTubeChannelStats
    var videos: [YouTubeVideo]
    var fetchedAt: Date
    /// By `ReportPeriod.id`.
    var reports: [String: YouTubeReport] = [:]

    /// Without what is too old to keep; nil when that is everything.
    func kept(now: Date) -> YouTubeCache? {
        guard now.timeIntervalSince(fetchedAt) < Self.lifetime else { return nil }
        var copy = self
        copy.reports = reports.filter { now.timeIntervalSince($0.value.fetchedAt) < Self.lifetime }
        return copy
    }
}

/// One file per profile, never synced. Everything happens one at a time, in
/// the order of the tickets: a save that was on its way when the profile was
/// erased, or after a newer save, is dropped.
nonisolated final class YouTubeCacheStore: Sendable {
    private struct Order {
        var last = 0
        /// The newest save or erase of each file.
        var done: [String: Int] = [:]
        mutating func next() -> Int { last += 1; return last }
    }

    let folder: URL
    private let order = Mutex(Order())

    init(folder: URL) { self.folder = folder }

    private func file(_ profile: String) -> URL {
        let name = SHA256.hash(data: Data(profile.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".json")
    }

    /// Taken when the numbers are final, before the save waits its turn.
    func ticket() -> Int { order.withLock { $0.next() } }

    @concurrent func load(_ profile: String, now: Date = Date()) async -> YouTubeCache? {
        order.withLock { _ in trim(file(profile), now: now) }
    }

    @concurrent func save(_ cache: YouTubeCache, _ profile: String, ticket: Int) async {
        let file = file(profile)
        order.withLock { order in
            guard ticket > order.done[file.lastPathComponent, default: 0] else { return }
            order.done[file.lastPathComponent] = ticket
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(cache).write(to: file, options: .atomic)
        }
    }

    func erase(_ profile: String) {
        let file = file(profile)
        order.withLock { order in
            order.done[file.lastPathComponent] = order.next()
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Also for profiles nobody opens any more.
    @concurrent func sweep(now: Date = Date()) async {
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "json" {
            order.withLock { _ in _ = trim(url, now: now) }
        }
    }

    /// Reads a file and takes out what is too old; all of it, or an
    /// unreadable file, goes. Only inside the lock.
    private func trim(_ url: URL, now: Date) -> YouTubeCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let saved = try? JSONDecoder().decode(YouTubeCache.self, from: data)
        guard let kept = saved?.kept(now: now) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        if kept != saved { try? JSONEncoder().encode(kept).write(to: url, options: .atomic) }
        return kept
    }
}
