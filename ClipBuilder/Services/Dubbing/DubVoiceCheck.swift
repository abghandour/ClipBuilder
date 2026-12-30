import Foundation

/// Voices before a dub (docs/Nano-Steps-Plan.md, "Voices before a dub").
/// Pure: the caller reads the people who speak in the videos, the profile's
/// per-person dub voices (`ProfileEditingDefaults.dubVoices`) and the voices
/// the dub engine offers for each language; this says who lacks one. A
/// voice is per person, never per line, and one voice serves every language
/// the engine offers it in.
nonisolated enum DubVoiceCheck {
    /// One person who speaks in the videos.
    struct Speaker: Identifiable, Equatable, Sendable {
        var key: String
        var name: String
        /// Seconds they speak with nobody else talking, over the videos checked.
        var aloneSeconds: Double
        var id: String { key }
    }

    /// Each person's dub languages that have no usable voice, by person key.
    /// A language whose voice list could not be read (empty) is not held
    /// against anyone: the dub itself reports what is missing there.
    static func gaps(speakers: [String], voices: [String: String],
                     available: [String: Set<String>]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        let languages = available.keys.sorted()
        for key in speakers {
            let voice = voices[key]
            let missing = languages.filter { language in
                let offered = available[language] ?? []
                guard !offered.isEmpty else { return false }
                return voice.map { !offered.contains($0) } ?? true
            }
            if !missing.isEmpty { result[key] = missing }
        }
        return result
    }

    /// Whether anyone lacks a voice.
    static func needsVoices(_ gaps: [String: [String]]) -> Bool { gaps.values.contains { !$0.isEmpty } }

    /// The voices a person can be given: offered in every dub language that
    /// could be read, in the first language's order.
    static func usable(available: [String: [DubSynthesizer.Voice]]) -> [DubSynthesizer.Voice] {
        let lists = available.values.filter { !$0.isEmpty }
        guard let first = available.keys.sorted().compactMap({ available[$0] }).first(where: { !$0.isEmpty }) else { return [] }
        let sets = lists.map { Set($0.map(\.identifier)) }
        return first.filter { voice in sets.allSatisfy { $0.contains(voice.identifier) } }
    }

    /// Seconds `personKey` speaks with no other turn over theirs.
    static func aloneSeconds(personKey: String, turns: [SpeakerTurn]) -> Double {
        let valid = turns.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
        let own = valid.filter { $0.personKey == personKey }
        var total = 0.0
        for turn in own {
            let others = valid.filter { $0.videoID == turn.videoID && $0.personKey != personKey
                && $0.start < turn.end && $0.end > turn.start }
                .map { max($0.start, turn.start)...min($0.end, turn.end) }
                .sorted { $0.lowerBound < $1.lowerBound }
            var covered = 0.0
            var reach = turn.start
            for span in others {
                let start = max(span.lowerBound, reach)
                if span.upperBound > start { covered += span.upperBound - start }
                reach = max(reach, span.upperBound)
            }
            total += max(0, (turn.end - turn.start) - covered)
        }
        // Two turns of the same person never overlap in a speaker map; if
        // they do, the total is capped by the span they cover.
        return total
    }

    /// A speaker key the dub will use for one video, with how long they speak alone.
    struct Heard: Equatable, Sendable {
        var key: String
        var aloneSeconds: Double
    }

    /// Lines nobody is known to say are dubbed with the "unknown" voice;
    /// they count as a speaker once they add up to this, or when nobody
    /// else is heard (a Talking Head video, never speaker-mapped).
    static let unknownSeconds = 5.0

    /// Who the dub hears in one video, in the order they first speak, keyed
    /// as `DubPlanning.lines` keys its lines: a line's own speaker (Unknown
    /// is "unknown"), else the turn at its middle, else "unknown". `turns`
    /// are already named (`DubPlanning.namingTurns`). With no spoken lines,
    /// the turns' people. Alone time comes from the turns; a speaker the
    /// turns do not know, alone in the video, speaks alone for all their lines.
    /// `within`: only the lines heard in these source times (a reel's
    /// passages); alone time still covers the whole video, which a clone uses.
    static func heard(rows: [TranscriptRow], turns: [SpeakerTurn], within: [ClosedRange<Double>]? = nil) -> [Heard] {
        let turnsHeard = within.map { ranges in turns.filter { turn in ranges.contains { plays(turn.start, turn.end, in: $0) } } } ?? turns
        let spoken = rows.filter { row in
            within?.contains { plays(row.startTime, row.endTime, in: $0) } ?? true
        }.filter {
            !$0.isTranslation && $0.endTime > $0.startTime
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var order: [String] = []
        var seconds: [String: Double] = [:]
        if spoken.isEmpty {
            for key in turnsHeard.compactMap(\.personKey) where !order.contains(key) { order.append(key) }
        }
        for row in spoken {
            let key: String
            switch row.speaker {
            case .person(let person): key = person
            case .unknown: key = "unknown"
            case .automatic:
                let midpoint = (row.startTime + row.endTime) / 2
                key = turns.first { $0.videoID == row.videoID && $0.start <= midpoint && midpoint < $0.end }?.personKey ?? "unknown"
            }
            if !order.contains(key) { order.append(key) }
            seconds[key, default: 0] += row.endTime - row.startTime
        }
        if order.count > 1, (seconds["unknown"] ?? 0) < unknownSeconds { order.removeAll { $0 == "unknown" } }
        let mapped = Set(turns.compactMap(\.personKey))
        return order.map { key in
            let alone = mapped.contains(key) ? aloneSeconds(personKey: key, turns: turns)
                : order.count == 1 ? seconds[key] ?? 0 : 0
            return Heard(key: key, aloneSeconds: alone)
        }
    }

    /// A cut's edge touching a line is not hearing it.
    private static func plays(_ start: Double, _ end: Double, in range: ClosedRange<Double>) -> Bool {
        min(end, range.upperBound) - max(start, range.lowerBound) > 0.05
    }

    /// Several videos' speakers as one list: first heard first, alone time added up.
    static func merging(_ first: [Heard], _ second: [Heard]) -> [Heard] {
        var result = first
        for item in second {
            if let index = result.firstIndex(where: { $0.key == item.key }) {
                result[index].aloneSeconds += item.aloneSeconds
            } else {
                result.append(item)
            }
        }
        return result
    }

    /// Alone this long, a person can be cloned from the video.
    static let cloneSeconds = 30.0

    static func canClone(aloneSeconds: Double) -> Bool { aloneSeconds >= cloneSeconds }

    /// "Voices for the Spanish dub", "Voices for the Spanish and French dubs".
    static func title(languages: [String]) -> String {
        let names = languages.map(DubLanguageChoices.languageName)
        guard names.count > 1 else { return "Voices for the \(names.first ?? "") dub" }
        return "Voices for the \(ListFormatter.localizedString(byJoining: names)) dubs"
    }

    /// The sheet's line under the title.
    static func message(recipe: String?, languages: [String], inReel: Bool = false) -> String {
        let names = ListFormatter.localizedString(byJoining: languages.map(DubLanguageChoices.languageName))
        let who = recipe.map { "\($0) dubs into \(names)." } ?? "This reel dubs into \(names)."
        return who + " Every person who speaks in this \(inReel ? "reel" : "video") needs a voice before the reel can be made."
    }

    /// A row's second line.
    static func status(voiceName: String?, aloneSeconds: Double) -> String {
        if let voiceName { return voiceName }
        let alone = aloneSeconds >= 1 ? " · speaks \(NanoPassagePick.clock(aloneSeconds)) alone in this video" : ""
        return "No voice yet" + alone
    }
}
