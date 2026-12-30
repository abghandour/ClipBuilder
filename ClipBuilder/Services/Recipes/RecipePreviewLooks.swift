import Foundation

/// The looks a reel really has, one still each: title on, title gone,
/// captions off while no one speaks, the other person speaking, B-roll, the
/// opening and closing clips. Built on `RecipePreviewSteps`, which knows when
/// each element is on screen; this adds what the footage decides, shows each
/// look once and names it.
nonisolated enum RecipePreviewLooks {
    typealias Step = RecipePreviewSteps.Step
    typealias Element = RecipePreviewSteps.Element

    /// A transcript line: captions are on screen from its start to its end.
    struct Line: Equatable, Sendable {
        var start: Double
        var end: Double
        /// Who says it; nil when nobody is known to.
        var speaker: String?
    }

    /// What is said in the video, in source time.
    struct Speech: Equatable, Sendable {
        var lines: [Line] = []
        /// Display names by speaker key.
        var names: [String: String] = [:]
    }

    /// Where the stills' footage comes from.
    enum Place: Equatable, Sendable {
        /// A reel cut into passages: only what they hold can be shown.
        case passages([ClosedRange<Double>])
        /// A recipe on a video: from `time` on, inside the video's `scenes`.
        case video(time: Double, scenes: [ClosedRange<Double>])
    }

    /// What the options change from one moment to the next.
    struct Changes: Equatable, Sendable {
        /// Framing, name tag or captions differ by who is speaking.
        var bySpeaker = false
        var nameTags = false
    }

    static let maximum = 5
    /// Shorter silences read as a breath, not as captions going away.
    static let quiet = 0.8
    /// How long someone else must speak to be a look of its own.
    static let turn = 1.0

    /// Who says each line, as captions and dubs decide it
    /// (`DubVoiceCheck.heard`): the line's own speaker, else the turn at its middle.
    static func speech(rows: [TranscriptRow], turns: [SpeakerTurn], names: [String: String]) -> Speech {
        let turns = turns.sorted { $0.start < $1.start }
        let lines = rows.filter {
            !$0.isTranslation && $0.endTime > $0.startTime && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map { row in
            let speaker: String?
            switch row.speaker {
            case .person(let key): speaker = key
            case .unknown: speaker = nil
            case .automatic:
                let middle = (row.startTime + row.endTime) / 2
                speaker = turns.first { $0.start <= middle && middle < $0.end }?.personKey
            }
            return Line(start: row.startTime, end: row.endTime, speaker: speaker)
        }
        return Speech(lines: lines.sorted { $0.start < $1.start }, names: names)
    }

    /// `lead`: the opening clip's length, before the footage starts.
    static func looks(steps: [Step], lead: Double, place: Place, speech: Speech, changes: Changes) -> [Step] {
        var kept: [(step: Step, weight: Int)] = []
        var seen: Set<[Element]> = []
        for step in steps where seen.insert(step.bumper ?? step.shows.sorted()).inserted {
            var step = step
            let before = kept.last { !$0.step.isBumper }?.step.shows
            step.name = name(step.shows, before: before)
            kept.append((step, weight(step.shows, before: before)))
        }
        // The stretch the footage's own looks are drawn in: captions on, and
        // nothing over the picture that would hide the difference.
        let hosts = steps.filter { $0.shows.contains(.captions) && !$0.coversFootage }
        let plain = hosts.filter { !$0.shows.contains(where: \.isTitle) && !$0.shows.contains(.headline) }
        // The other speaker is a look even with no captions.
        let people = hosts.isEmpty ? steps.filter { !$0.coversFootage } : hosts
        switch place {
        case .passages(let passages):
            let heard = onReel(speech.lines, passages: passages, lead: lead)
            let end = lead + passages.reduce(0) { $0 + max(0, $1.upperBound - $1.lowerBound) }
            for index in kept.indices where kept[index].step.shows.contains(.captions) && !kept[index].step.coversFootage {
                kept[index].step.time = spoken(near: kept[index].step, lines: heard)
            }
            func host(at time: Double, in steps: [Step]) -> Step? { steps.first { $0.start <= time && time < $0.end } }
            let gaps = silences(heard, from: lead, to: end)
            let ranked = gaps.filter { host(at: middle($0), in: hosts) != nil }.sorted { ($0.upperBound - $0.lowerBound) > ($1.upperBound - $1.lowerBound) }
            if !heard.isEmpty, let gap = ranked.first(where: { gap in plain.contains { $0.start <= middle(gap) && middle(gap) < $0.end } }) ?? ranked.first,
               let host = host(at: middle(gap), in: hosts) {
                add(quietLook(host, time: middle(gap), footage: nil))
            }
            if changes.bySpeaker, let first = firstSpeaker(kept.map(\.step), lines: heard),
               let other = heard.filter({ line in
                   line.speaker.map { $0 != first } ?? false && line.end - line.start >= turn && host(at: middle(line), in: people) != nil
               }).max(by: { $0.end - $0.start < $1.end - $1.start }), let host = host(at: middle(other), in: people) {
                kept.append((speakerLook(host, line: other, time: middle(other), footage: nil), 7))
            }
        case .video(let anchor, let scenes):
            func inside(_ time: Double) -> Bool { scenes.contains { $0.contains(time) } }
            let lines = speech.lines.filter { inside(middle($0)) }
            for index in kept.indices where kept[index].step.shows.contains(.captions) && !kept[index].step.coversFootage {
                // Captions are drawn while someone speaks, never on a silence.
                let time = anchor + kept[index].step.time - lead
                let isIn = inside(time) && lines.contains { $0.start <= time && time < $0.end }
                if !isIn, let line = nearest(lines, to: time) { kept[index].step.footage = middle(line) }
            }
            if let host = plain.last ?? hosts.last,
               let gap = silences(speech.lines, from: nil, to: nil).filter({ inside(middle($0)) })
                .min(by: { abs(middle($0) - anchor) < abs(middle($1) - anchor) }) {
                add(quietLook(host, time: min(host.time + 0.01, host.end), footage: middle(gap)))
            }
            if let host = plain.last ?? people.last {
                let base = kept.first { !$0.step.coversFootage }?.step
                let start = base.map { $0.footage ?? anchor + $0.time - lead } ?? anchor
                if changes.bySpeaker, let first = nearest(lines, to: start)?.speaker,
                   let other = nearest(lines.filter { $0.speaker != nil && $0.speaker != first && $0.end - $0.start >= turn }, to: start) {
                    kept.append((speakerLook(host, line: other, time: min(host.time + 0.02, host.end), footage: middle(other)), 7))
                }
            }
        }
        while kept.count > maximum, let least = kept.indices.min(by: {
            (kept[$0].weight, -$0) < (kept[$1].weight, -$1)
        }) { kept.remove(at: least) }
        return kept.map(\.step).sorted { $0.time < $1.time }

        func add(_ step: Step) {
            guard seen.insert(step.shows.sorted()).inserted else { return }
            kept.append((step, 6))
        }
        func quietLook(_ host: Step, time: Double, footage: Double?) -> Step {
            var step = host
            step.shows.remove(.captions)
            step.time = time
            step.footage = footage
            step.name = "No one speaking"
            step.label = step.name
            return step
        }
        func speakerLook(_ host: Step, line: Line, time: Double, footage: Double?) -> Step {
            var step = host
            if changes.nameTags { step.shows.insert(.nameTag) }
            step.time = time
            step.footage = footage
            step.name = line.speaker.flatMap { speech.names[$0] }.map { "\($0) speaking" } ?? "The other speaker"
            step.label = step.name
            return step
        }
    }

    // MARK: Names

    /// "Title and captions", "Title gone, captions stay": what is on screen
    /// for the first look, what changed for the others.
    static func name(_ shows: Set<Element>, before: Set<Element>?) -> String {
        if shows.contains(.intro) { return "Opening clip" }
        if shows.contains(.outro) { return "Closing clip" }
        if shows.contains(.endCard) { return "End card" }
        if shows.contains(.bRoll) { return "B-roll" }
        if shows.contains(.pause) { return "Pause on contact" }
        func hasDesign(_ shows: Set<Element>) -> Bool { shows.contains(where: \.isTitle) }
        func hasTitle(_ shows: Set<Element>) -> Bool { shows.contains { $0.isTitle || $0 == .headline } }
        guard let before else { return list(shows) }
        if hasTitle(before), !hasTitle(shows) {
            return shows.contains(.captions) ? "Title gone, captions stay" : "Title gone"
        }
        // The recipe's title design leaves; the headline card is still up.
        if hasDesign(before), !hasDesign(shows), shows.contains(.headline) { return "Title gone, headline stays" }
        if hasTitle(shows), !hasTitle(before) { return "Title" }
        let added = shows.subtracting(before), removed = before.subtracting(shows)
        if added.contains(where: \.isTitle) { return "More of the title" }
        if removed.contains(where: { $0.isTitle || $0 == .headline }) { return "Title changes" }
        if !added.isEmpty { return list(added) }
        if removed.contains(.nameTag) { return "Name tag gone" }
        if removed.contains(.captions) { return "No captions" }
        return list(shows)
    }

    private static func list(_ shows: Set<Element>) -> String {
        var names: [String] = []
        if shows.contains(where: { $0.isTitle || $0 == .headline }) { names.append("title") }
        if shows.contains(.nameTag) { names.append("name tag") }
        if shows.contains(.captions) { names.append("captions") }
        // The logo is in every look; it is named only when it is all there is.
        if names.isEmpty { return shows.contains(.watermark) ? "Logo" : "Plain picture" }
        return names.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))).capitalizedFirstLetter
    }

    /// Which looks go first when there are more than `maximum`: lowest leaves.
    private static func weight(_ shows: Set<Element>, before: Set<Element>?) -> Int {
        if shows.contains(.outro) || shows.contains(.endCard) { return 9 }
        if shows.contains(.intro) { return 5 }
        guard let before else { return 10 }
        if shows.contains(.bRoll) { return 7 }
        if shows.contains(.pause) { return 4 }
        switch name(shows, before: before) {
        case "Title gone, captions stay", "Title gone, headline stays", "Title gone", "Title": return 8
        case "More of the title", "Title changes": return 1
        default: return 2
        }
    }

    // MARK: Times

    private static func middle(_ line: Line) -> Double { (line.start + line.end) / 2 }
    private static func middle(_ range: ClosedRange<Double>) -> Double { (range.lowerBound + range.upperBound) / 2 }

    private static func nearest(_ lines: [Line], to time: Double) -> Line? {
        lines.min { abs(middle($0) - time) < abs(middle($1) - time) }
    }

    /// The lines as the reel plays them: cut to the passages, on its clock.
    static func onReel(_ lines: [Line], passages: [ClosedRange<Double>], lead: Double) -> [Line] {
        var cursor = lead
        var result: [Line] = []
        for passage in passages where passage.upperBound > passage.lowerBound {
            for line in lines where line.end > passage.lowerBound && line.start < passage.upperBound {
                let start = max(line.start, passage.lowerBound), end = min(line.end, passage.upperBound)
                result.append(Line(start: cursor + start - passage.lowerBound, end: cursor + end - passage.lowerBound, speaker: line.speaker))
            }
            cursor += passage.upperBound - passage.lowerBound
        }
        return result.sorted { $0.start < $1.start }
    }

    /// Stretches nobody speaks in, `quiet` or longer. Without ends, only those between lines.
    static func silences(_ lines: [Line], from start: Double?, to end: Double?) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        var reach = start
        func add(_ upper: Double) {
            if let reach, upper - reach >= quiet { result.append(reach...upper) }
        }
        for line in lines.sorted(by: { $0.start < $1.start }) {
            add(line.start)
            reach = max(reach ?? line.end, line.end)
        }
        if let end { add(end) }
        return result
    }

    /// The step's own time, or the nearest moment of its stretch with words.
    private static func spoken(near step: Step, lines: [Line]) -> Double {
        if lines.contains(where: { $0.start <= step.time && step.time < $0.end }) { return step.time }
        let lower = step.time, upper = step.end - 0.1
        let inside = lines.compactMap { line -> Double? in
            let start = max(line.start, lower), end = min(line.end, upper)
            return end > start ? (start + min(end, start + 0.5)) / 2 : nil
        }
        return inside.min() ?? step.time
    }

    private static func firstSpeaker(_ steps: [Step], lines: [Line]) -> String? {
        guard let first = steps.first(where: { !$0.coversFootage }) else { return nil }
        return nearest(lines.filter { $0.speaker != nil }, to: first.time)?.speaker
    }
}

nonisolated extension RecipePreviewSteps.Step {
    var isBumper: Bool { bumper != nil }
    /// A bumper is one look, whatever is laid over it meanwhile.
    var bumper: [RecipePreviewSteps.Element]? { shows.contains(.intro) ? [.intro] : shows.contains(.outro) ? [.outro] : nil }
    /// The footage is hidden or held: another picture stands in its place.
    var coversFootage: Bool { isBumper || shows.contains(.endCard) || shows.contains(.bRoll) || shows.contains(.pause) }
}
