import Foundation

/// The voices of a video the user can name: the ones with no name yet, and
/// the ones heard off camera, whose name came from a remembered voice or an
/// earlier answer and may be wrong.
nonisolated enum UnseenVoices {
    struct Voice: Identifiable, Sendable, Equatable {
        var cluster: Int
        /// Nil while the voice reads "Speaker N".
        var name: String?
        var seconds: Double
        /// Its longest stretch, to listen to before answering.
        var sample: ClosedRange<Double>
        var id: Int { cluster }
        var label: String { name ?? "Speaker \(cluster + 1)" }
    }

    /// Voices shorter than this altogether are a shout or a jingle, not a
    /// speaker worth asking about.
    static let minimumSeconds = 2.0
    static let sampleSeconds = 8.0

    /// `turns` as the transcript shows them (`TranscriptSpeakers.named`).
    /// Voices seen in a feed are named by the People pass, not here.
    static func list(turns: [SpeakerTurn], roster: [VideoPersonRecord]) -> [Voice] {
        Dictionary(grouping: turns.filter { $0.tile == nil && $0.end > $0.start }, by: \.cluster).compactMap { cluster, turns in
            let key = turns.lazy.compactMap(\.personKey).first { !$0.hasPrefix("speaker-") }
            let offCamera = turns.contains { $0.resolvedSide == .offCamera }
            guard key == nil || offCamera, let longest = turns.max(by: { $0.end - $0.start < $1.end - $1.start }) else { return nil }
            let seconds = turns.reduce(0) { $0 + $1.end - $1.start }
            guard key != nil || seconds >= minimumSeconds else { return nil }
            return Voice(cluster: cluster, name: key == nil ? nil : TranscriptSpeakers.turnLabel(turns.first { $0.personKey != nil }!, roster: roster),
                         seconds: seconds, sample: longest.start...min(longest.end, longest.start + sampleSeconds))
        }.sorted { ($0.name == nil ? 0 : 1, -$0.seconds, $0.cluster) < ($1.name == nil ? 0 : 1, -$1.seconds, $1.cluster) }
    }
}
