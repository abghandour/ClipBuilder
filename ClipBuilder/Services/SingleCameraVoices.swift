import Foundation

/// Remembered voices on a recording with no tiles to seat people in (one
/// camera, or a guest and an off-camera host): the voices are told apart
/// with the neural embeddings, and a voice that matches one the app knows
/// from another file takes that person's name. People on the video's roster
/// are the first candidates; anyone else the app knows may still be heard off
/// camera, on a closer match. A file where nobody is recognized keeps the
/// turns and the visibility rules it had, unless its talking is commentary:
/// then every voice is off camera and an unrecognized one stays unnamed.
nonisolated enum SingleCameraVoices {
    struct Match: Sendable, Equatable {
        var cluster: Int
        var personKey: String
        var cosine: Double
        /// Nobody on the roster: someone heard and not seen.
        var offCamera = false
    }

    struct Outcome: Sendable, Equatable {
        /// Turns per voice; `personKey` is set on the recognized ones only.
        var turns: [SpeakerTurn]
        var matches: [Match]
        /// `SpeakerTracker.blindTrust` when the voices are clearly different
        /// people, else 0: what the turn cleanup may believe.
        var voiceTrust: Double
        /// The speech windows of each voice, for remembering it.
        var windows: [Int: [SpeakerFeatures.Window]] = [:]
    }

    /// Voices looked for when nobody on screen bounds the number: a booth
    /// of three and a ring announcer.
    static let commentaryVoices = 4

    /// Turns of either voice this close together are one stretch of speech:
    /// the embedding needs seconds of it, not one turn's worth.
    static let speechGap = 0.7

    /// The remembered voices of the people in this video.
    static func candidates(roster: [VideoPersonRecord], voices: [String: VoiceProfiles.Voice]) -> [String: VoiceProfiles.Voice] {
        let keys = Set(roster.map(\.key))
        return voices.filter { keys.contains($0.key) }
    }

    /// Where anyone speaks, whoever it is.
    static func speech(_ turns: [SpeakerTurn]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for turn in turns.sorted(by: { $0.start < $1.start }) where turn.end > turn.start {
            if let last = result.last, turn.start - last.upperBound <= speechGap {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, turn.end)
            } else {
                result.append(turn.start...turn.end)
            }
        }
        return result
    }

    /// The voices nobody on screen claimed, matched against everyone else the
    /// app remembers: close (`sureCosine`) and clearly ahead of the next
    /// person. Two voices may be one person: the clustering splits a voice
    /// that shouts, and the user can give both halves the same name.
    static func offCameraMatches(centroids: [[Double]], taken: Set<Int>, voices: [String: VoiceProfiles.Voice],
                                 excluding keys: Set<String>) -> [Match] {
        var pairs: [Match] = []
        for cluster in centroids.indices where !taken.contains(cluster) {
            let ranked = voices.filter { $0.value.vector.count == centroids[cluster].count }
                .map { (key: $0.key, cosine: SpeakerClustering.cosine(centroids[cluster], $0.value.vector)) }
                .sorted { $0.cosine != $1.cosine ? $0.cosine > $1.cosine : $0.key < $1.key }
            guard let best = ranked.first, !keys.contains(best.key), best.cosine >= VoiceProfiles.sureCosine,
                  best.cosine - (ranked.dropFirst().first?.cosine ?? -1) >= VoiceProfiles.nameMargin else { continue }
            pairs.append(Match(cluster: cluster, personKey: best.key, cosine: best.cosine, offCamera: true))
        }
        return pairs
    }

    /// A recording with one voice in it: all of its windows. Nil when two
    /// people talk.
    static func loneVoice(_ windows: [SpeakerFeatures.Window]) -> [SpeakerFeatures.Window]? {
        guard !windows.isEmpty else { return nil }
        let clustering = SpeakerClustering.cluster(windows.map(\.vector), maximum: 2, geometry: .cosine)
        guard clustering.centroids.count < 2 || !SpeakerTracker.distinctVoices(clustering.centroids, geometry: .cosine) else { return nil }
        return windows
    }

    /// Nil when no voice matched: nothing here is better than what the
    /// caller already has. `people` is how many are on the roster, `library`
    /// everyone the app remembers. Commentary matches on the library alone
    /// and always answers.
    static func resolve(windows: [SpeakerFeatures.Window], speech: [ClosedRange<Double>],
                        candidates: [String: VoiceProfiles.Voice], library: [String: VoiceProfiles.Voice] = [:],
                        people: Int, commentary: Bool = false, videoID: Int64) -> Outcome? {
        guard !windows.isEmpty, commentary || !candidates.isEmpty || !library.isEmpty else { return nil }
        let candidates = commentary ? [:] : candidates
        let clustering = SpeakerClustering.cluster(windows.map(\.vector), maximum: commentary ? commentaryVoices : max(2, people),
                                                   geometry: .cosine)
        let keys = candidates.keys.sorted()
        let priors = keys.enumerated().map { index, key in
            SpeakerTracker.Prior(slot: index, vector: candidates[key]!.vector, windows: candidates[key]!.windows)
        }
        let anchors = SpeakerTracker.anchoredClusters(centroids: clustering.centroids, priors: priors,
                                                      slots: keys.count, geometry: .cosine)
        let onScreen = anchors.map { cluster, slot in
            Match(cluster: cluster, personKey: keys[slot],
                  cosine: SpeakerClustering.cosine(clustering.centroids[cluster], priors[slot].vector))
        }
        let unseen = offCameraMatches(centroids: clustering.centroids, taken: Set(anchors.keys), voices: library,
                                      excluding: Set(candidates.keys))
        let matches = (onScreen + unseen).sorted { $0.cluster < $1.cluster }
        guard commentary || !matches.isEmpty else { return nil }
        let offCamera = Set(unseen.map(\.cluster))
        let names = Dictionary(uniqueKeysWithValues: matches.map { ($0.cluster, $0.personKey) })

        let posteriors = clustering.vectors.map {
            SpeakerClustering.posterior($0, centroids: clustering.centroids, geometry: .cosine)
        }
        var turns: [SpeakerTurn] = []
        for range in speech {
            // A stretch too short for a window of its own is left out rather
            // than guessed; `filled` gives it to the nearest turn.
            let inside = windows.indices.filter { windows[$0].end > range.lowerBound && windows[$0].start < range.upperBound }
            guard !inside.isEmpty else { continue }
            let step = VisualSpeechActivity.binSeconds
            let count = max(1, Int(((range.upperBound - range.lowerBound) / step).rounded(.up)))
            let scores = (0..<count).map { bin -> [Double] in
                let middle = min(range.upperBound, range.lowerBound + (Double(bin) + 0.5) * step)
                var covering = inside.filter { windows[$0].start <= middle && middle < windows[$0].end }
                if covering.isEmpty, let near = inside.min(by: { gap(windows[$0], middle) < gap(windows[$1], middle) }) {
                    covering = [near]
                }
                return clustering.centroids.indices.map { cluster in
                    covering.reduce(0) { $0 + posteriors[$1][cluster] } / Double(covering.count)
                }
            }
            let path = SpeakerTracker.viterbi(scores: scores, active: Array(repeating: true, count: count))
            var first = 0
            for bin in 1...count where bin == count || path[bin] != path[first] {
                let cluster = path[first]
                let confidence = (first..<bin).reduce(0) { $0 + scores[$1][cluster] } / Double(bin - first)
                var turn = SpeakerTurn(videoID: videoID, start: range.lowerBound + Double(first) * step,
                                       end: bin == count ? range.upperBound : range.lowerBound + Double(bin) * step,
                                       cluster: cluster, confidence: confidence)
                turn.personKey = names[cluster]
                if commentary || offCamera.contains(cluster) { turn.resolvedSide = .offCamera }
                turns.append(turn)
                first = bin
            }
        }
        guard !turns.isEmpty else { return nil }
        let distinct = SpeakerTracker.distinctVoices(clustering.centroids, geometry: .cosine)
        return Outcome(turns: filled(turns, speech: speech), matches: matches,
                       voiceTrust: distinct ? SpeakerTracker.blindTrust : 0,
                       windows: Dictionary(grouping: windows.indices, by: { clustering.labels[$0] }).mapValues { $0.map { windows[$0] } })
    }

    /// Speech too short for the embedding ("yes", "right") goes to the voice
    /// nearest in time, with no confidence of its own.
    private static func filled(_ turns: [SpeakerTurn], speech: [ClosedRange<Double>]) -> [SpeakerTurn] {
        var result = turns
        for range in speech where !turns.contains(where: { $0.start < range.upperBound && $0.end > range.lowerBound }) {
            guard var near = turns.min(by: { distance($0, range) < distance($1, range) }) else { continue }
            near.start = range.lowerBound
            near.end = range.upperBound
            near.confidence = 0
            result.append(near)
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func gap(_ window: SpeakerFeatures.Window, _ time: Double) -> Double {
        max(0, window.start - time, time - window.end)
    }

    private static func distance(_ turn: SpeakerTurn, _ range: ClosedRange<Double>) -> Double {
        max(0, turn.start - range.upperBound, range.lowerBound - turn.end)
    }
}
