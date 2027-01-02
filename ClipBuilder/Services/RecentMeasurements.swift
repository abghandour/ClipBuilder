import Foundation
import Synchronization

/// The last few results of a long measurement, for the same question asked
/// again soon after: mapping a video's speakers once more decodes the same
/// picture and hears the same speech. In memory only; the key holds
/// everything the result depends on, the file's own fingerprint included.
nonisolated final class RecentMeasurements<Key: Equatable & Sendable, Value: Sendable>: Sendable {
    private let kept = Mutex<[(key: Key, value: Value)]>([])
    private let limit: Int

    init(limit: Int = 2) { self.limit = limit }

    /// Without a key nothing is kept.
    func value(for key: Key?, measure: () async throws -> Value) async rethrows -> (value: Value, reused: Bool) {
        if let key, let known = kept.withLock({ kept in kept.first { $0.key == key }?.value }) { return (known, true) }
        let value = try await measure()
        if let key {
            kept.withLock { kept in
                kept.removeAll { $0.key == key }
                kept.append((key, value))
                if kept.count > limit { kept.removeFirst(kept.count - limit) }
            }
        }
        return (value, false)
    }
}

nonisolated enum SpeakerMeasurements {
    struct Voices: Equatable, Sendable {
        var fingerprint: String
        var speech: [ClosedRange<Double>]
    }
    struct Picture: Equatable, Sendable {
        var fingerprint: String
        var tiles: [PodcastTile]
        var duration: Double
    }
    static let voices = RecentMeasurements<Voices, [SpeakerFeatures.Window]>()
    static let picture = RecentMeasurements<Picture, VisualSpeechActivity.Activity>()

    static func embeddings(of source: URL, audioURL: URL, speech: [ClosedRange<Double>]) async throws -> [SpeakerFeatures.Window] {
        let key = (try? SourceIdentityCache.shared.fingerprint(of: source)).map { Voices(fingerprint: $0, speech: speech) }
        return try await voices.value(for: key) { try SpeakerEmbedder.windows(audioURL: audioURL, speech: speech) }.value
    }

    static func activity(of source: URL, tiles: [PodcastTile], duration: Double,
                         log: @escaping @Sendable (String) -> Void) async throws -> VisualSpeechActivity.Activity {
        // Who sits in a tile changes nothing about how its mouth moves.
        let places = tiles.map { tile in
            var tile = tile
            tile.personKey = nil
            return tile
        }
        let key = (try? SourceIdentityCache.shared.fingerprint(of: source)).map { Picture(fingerprint: $0, tiles: places, duration: duration) }
        let found = try await picture.value(for: key) {
            try await VisualSpeechActivity.measure(url: source, tiles: tiles, duration: duration, log: log)
        }
        if found.reused { log("Mouth movement: kept from the last speaker map of this video") }
        return found.value
    }
}
