import CryptoKit
import Foundation

/// One moment of a fight worth a highlight, as stored and shown in Express
/// Fight metrics. Ranked 1 (best) to N; `judged` is false when no model
/// saw the frames and the local signals alone ranked it.
nonisolated struct FightMoment: Identifiable, Sendable, Equatable {
    var id: Int64
    var videoID: Int64
    var rank: Int
    var start: Double
    var end: Double
    /// 0...10.
    var score: Double
    var kind: String
    var title: String
    var reason: String
    /// The evidence, 0...1 each.
    var action: Double
    var crowd: Double
    var commentary: Double
    var eventIDs: [Int64]
    var judged: Bool
    var provider: String?
    var model: String?
    /// `FightMoments.actionsKey` of the scored actions the moment was found from.
    var actionsKey: String? = nil

    var range: ClosedRange<Double> { start...max(start, end) }
}

/// Fight Moments, phase 2: the judge. A model looks at stills of each
/// candidate with its signal numbers and the commentary, keeps the real
/// highlights, scores them on one 0-10 scale and names them. Without a
/// model the local ranking stands in. See docs/Fight-Moments-Plan.md.
nonisolated enum FightMoments {
    /// Kept when the judge scores at least this.
    static let keepScore = 6.0
    /// Stills per candidate.
    static let stillsPerCandidate = 6
    /// Candidates per call, so a call stays well under the frame budget.
    static let candidatesPerCall = 3
    /// Fallback ranking keeps candidates at or above this blend.
    static let fallbackKeep = 0.35
    static let kinds: Set<String> = ["knockdown", "flurry", "takedown", "near_finish", "reaction", "other"]

    /// A moment before it is stored.
    struct Draft: Sendable, Equatable {
        var start: Double
        var end: Double
        var score: Double
        var kind: String
        var title: String
        var reason: String
        var action: Double
        var crowd: Double
        var commentary: Double
        var eventIDs: [Int64]
        var judged: Bool
    }

    /// The judge's answer for one candidate.
    struct Verdict: Sendable, Equatable {
        var index: Int
        var keep: Bool
        var score: Double
        var start: Double?
        var end: Double?
        var kind: String
        var title: String
        var reason: String
    }

    /// Still times across a candidate: from just before the first action
    /// through the reaction.
    static func stillTimes(_ candidate: FightMomentSignals.Candidate, count: Int = stillsPerCandidate) -> [Double] {
        let from = max(candidate.start, candidate.firstAction - 0.5)
        let to = max(from, min(candidate.end, candidate.lastAction + 2))
        guard count > 1, to > from else { return [from] }
        let step = (to - from) / Double(count - 1)
        return (0..<count).map { index -> Double in
            let time = from + step * Double(index)
            return (time * 100).rounded() / 100
        }
    }

    /// The label a still carries, so the model can tell candidates apart.
    static func stillLabel(candidate index: Int, time: Double) -> String {
        "C\(index + 1) \(String(format: "%.1f", time))s"
    }

    /// A short line per action for the prompt.
    static func actionLine(_ action: MiniWizardFightRules.Action, names: [String: String]) -> String {
        let who = names[action.fighterKey] ?? (action.fighterKey.isEmpty ? "unknown" : action.fighterKey)
        return "\(String(format: "%.1f", action.time))s \(who): \(action.label)"
    }

    static func prompt(candidates: [(index: Int, candidate: FightMomentSignals.Candidate)],
                       actions: [MiniWizardFightRules.Action], names: [String: String]) -> String {
        let byID = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let blocks = candidates.map { index, candidate -> String in
            let lines = candidate.eventIDs.compactMap { byID[$0] }.map { "  - " + actionLine($0, names: names) }
            let said = candidate.words.isEmpty ? "(no commentary transcript)" : "\"\(candidate.words)\""
            return """
            Candidate C\(index + 1): \(String(format: "%.1f", candidate.start))s to \(String(format: "%.1f", candidate.end))s
              signals (0 to 1): action \(String(format: "%.2f", candidate.action)), crowd \(String(format: "%.2f", candidate.crowd)), commentary \(String(format: "%.2f", candidate.commentary))
              hype words heard: \(candidate.hype.isEmpty ? "none" : candidate.hype.joined(separator: ", "))
              scored actions:
            \(lines.joined(separator: "\n"))
              commentary: \(said)
            """
        }
        return """
        You judge which moments of a combat sports fight belong in a highlight reel.
        The stills are labelled with the candidate and the time ("C2 24.5s"), in order.

        Judge each candidate on three things together:
        1. What happens in the stills: a clean shot landing, a fighter hurt, stumbling, dropped or backing off,
           a flurry, a big takedown or slam, a near finish. Feints, clinch leaning and missed shots are not highlights.
        2. The crowd: the crowd signal measures how loud the arena got right after the action, over this fight's own baseline.
        3. The commentators: their words and the hype heard. Excited calls right after the action count;
           talk about something else does not.
        The scored actions come from an automatic scorer and can be wrong or double-counted; trust the stills when they disagree.
        Name only what the stills or the commentary show: "knockdown" and "hurts" need a fighter visibly dropped,
        buckled or stumbling, or a commentator saying so. A clinch against the cage or a takedown attempt is not a knockdown.

        \(blocks.joined(separator: "\n\n"))

        Answer for every candidate, including the ones you would not keep (keep false).
        Score every candidate from 0 to 10 on one absolute scale for this fight
        (10 = a knockdown or finish the arena erupts for, 6 = clearly worth showing, below 5 = filler).
        You may tighten a candidate's start and end to the part worth showing (stay inside it, keep at least 2 s,
        and keep the reaction right after the action).
        Title: under 40 characters, names the fighter and what happened ("Ulberg drops Blachowicz").
        Reason: one sentence naming the evidence (what the stills show, the crowd, the commentators).

        Answer with JSON only:
        {"moments": [{"candidate": "C1", "keep": true, "score": 8.5, "start": 12.0, "end": 18.5,
          "kind": "knockdown|flurry|takedown|near_finish|reaction|other", "title": "...", "reason": "..."}]}
        """
    }

    /// The judge's verdicts, checked against the candidates it was shown:
    /// unknown candidates are dropped, scores clamped, ranges kept inside the
    /// candidate and at least 2 s long.
    static func parse(_ text: String, candidates: [(index: Int, candidate: FightMomentSignals.Candidate)]) -> [Verdict] {
        guard let object = AIResponseParser.jsonObject(from: text),
              let rows = object["moments"] as? [[String: Any]] else { return [] }
        let shown = Dictionary(candidates.map { ($0.index, $0.candidate) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<Int> = []
        return rows.compactMap { row -> Verdict? in
            let label = (row["candidate"] as? String) ?? (row["candidate"] as? NSNumber).map { "C\($0.intValue)" } ?? ""
            guard let number = Int(label.uppercased().replacingOccurrences(of: "C", with: "")),
                  let candidate = shown[number - 1], seen.insert(number - 1).inserted else { return nil }
            let score = min(10, max(0, (row["score"] as? NSNumber)?.doubleValue ?? 0))
            var start = (row["start"] as? NSNumber)?.doubleValue
            var end = (row["end"] as? NSNumber)?.doubleValue
            if let s = start, let e = end {
                let lower = min(max(s, candidate.start), candidate.end)
                let upper = max(min(e, candidate.end), lower)
                if upper - lower >= 2 { start = lower; end = upper } else { start = nil; end = nil }
            } else {
                start = nil; end = nil
            }
            let kind = ((row["kind"] as? String) ?? "other").lowercased()
            let title = ((row["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return Verdict(index: number - 1, keep: (row["keep"] as? Bool) ?? (score >= keepScore), score: score,
                           start: start, end: end, kind: kinds.contains(kind) ? kind : "other",
                           title: String(title.prefix(60)),
                           reason: ((row["reason"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// The kept moments from the verdicts, best first. `answered` holds the
    /// candidates whose call came back with verdicts: one of those the judge
    /// left out was passed over, not missed. A candidate no call answered for
    /// (a failed call) falls back to its signals.
    static func drafts(candidates: [FightMomentSignals.Candidate], verdicts: [Verdict]?, answered: Set<Int> = [],
                       actions: [MiniWizardFightRules.Action], names: [String: String]) -> [Draft] {
        let byIndex = Dictionary((verdicts ?? []).map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        let drafts = candidates.enumerated().compactMap { index, candidate -> Draft? in
            if byIndex[index] == nil, answered.contains(index) { return nil }
            if let verdict = byIndex[index] {
                guard verdict.keep, verdict.score >= keepScore else { return nil }
                let start = verdict.start ?? candidate.start
                let end = verdict.end ?? candidate.end
                return Draft(start: start, end: end, score: verdict.score, kind: verdict.kind,
                             title: verdict.title.isEmpty ? fallbackTitle(candidate, actions: actions, names: names) : verdict.title,
                             reason: verdict.reason.isEmpty ? fallbackReason(candidate) : verdict.reason,
                             action: candidate.action, crowd: candidate.crowd, commentary: candidate.commentary,
                             eventIDs: eventIDs(candidate, actions: actions, start: start, end: end), judged: true)
            }
            guard candidate.combined >= fallbackKeep else { return nil }
            return Draft(start: candidate.start, end: candidate.end,
                         score: (candidate.combined * 100).rounded() / 10, kind: fallbackKind(candidate, actions: actions),
                         title: fallbackTitle(candidate, actions: actions, names: names), reason: fallbackReason(candidate),
                         action: candidate.action, crowd: candidate.crowd, commentary: candidate.commentary,
                         eventIDs: candidate.eventIDs, judged: false)
        }
        return drafts.sorted { $0.score == $1.score ? $0.start < $1.start : $0.score > $1.score }
    }

    /// The candidate's actions inside a tightened range; all of them when none are.
    static func eventIDs(_ candidate: FightMomentSignals.Candidate, actions: [MiniWizardFightRules.Action],
                         start: Double, end: Double) -> [Int64] {
        let byID = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let inside = candidate.eventIDs.filter { id in byID[id].map { $0.time >= start && $0.time <= end } ?? false }
        return inside.isEmpty ? candidate.eventIDs : inside
    }

    static func fallbackTitle(_ candidate: FightMomentSignals.Candidate, actions: [MiniWizardFightRules.Action],
                              names: [String: String]) -> String {
        let byID = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return MiniWizardFightRules.title(for: candidate.eventIDs.compactMap { byID[$0] }, names: names, number: 1, limit: 40)
    }

    static func fallbackKind(_ candidate: FightMomentSignals.Candidate, actions: [MiniWizardFightRules.Action]) -> String {
        let families = Set(actions.filter { candidate.eventIDs.contains($0.id) }.map(\.family))
        if families.contains("knockdown") || families.contains("hurt") { return "knockdown" }
        if families.contains("takedown") { return "takedown" }
        if families.contains("submission") { return "near_finish" }
        if candidate.eventIDs.count >= 3 { return "flurry" }
        return candidate.crowd > candidate.action ? "reaction" : "other"
    }

    static func fallbackReason(_ candidate: FightMomentSignals.Candidate) -> String {
        var parts: [String] = []
        parts.append(candidate.eventIDs.count == 1 ? "1 scored action" : "\(candidate.eventIDs.count) scored actions")
        if candidate.crowd >= 0.3 { parts.append("the crowd gets loud") }
        if !candidate.hype.isEmpty { parts.append("commentators: \(candidate.hype.prefix(3).joined(separator: ", "))") }
        return parts.joined(separator: "; ").capitalizedFirstLetter + "."
    }

    /// A fingerprint of a video's scored actions (id, time, action). Row ids
    /// alone cannot tell a new scoring pass apart: SQLite reuses the ids a
    /// re-score deletes, so the times and actions go in too.
    static func actionsKey(_ events: [FightEventRecord]) -> String {
        let text = events.sorted { $0.id < $1.id }
            .map { "\($0.id):\(String(format: "%.2f", $0.time)):\($0.action)" }
            .joined(separator: "|")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The scored actions a moment covers: what picking it adds. Those that
    /// overlap its range (an action can start before a range the judge
    /// tightened to the finish); else, while the scoring it was found from
    /// still stands (`fresh`), the actions it was found from. None when a
    /// later scoring pass left the range empty.
    static func actionIDs(of moment: FightMoment, in actions: [MiniWizardFightRules.Action], fresh: Bool) -> [Int64] {
        let overlapping = actions.filter { max($0.time, $0.endTime ?? $0.time) >= moment.start && $0.time <= moment.end }
        if !overlapping.isEmpty { return overlapping.map(\.id) }
        guard fresh else { return [] }
        let stored = Set(moment.eventIDs)
        return actions.filter { stored.contains($0.id) }.map(\.id)
    }

    /// The SF Symbol for a moment's kind.
    static func symbol(kind: String) -> String {
        switch kind {
        case "knockdown": "bolt.fill"
        case "takedown": "arrow.down.to.line"
        case "near_finish": "flag.checkered"
        case "flurry": "hands.clap.fill"
        case "reaction": "speaker.wave.3.fill"
        default: "star.fill"
        }
    }
}
