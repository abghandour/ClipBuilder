import Foundation
import Testing
@testable import Clip_Builder

@Suite("Fight moments")
struct FightMomentsTests {
    typealias Signals = FightMomentSignals

    static func event(_ id: Int64, _ time: Double, _ action: String = "strike", head: Bool = false) -> Signals.Event {
        Signals.Event(id: id, time: time, end: time, action: action, fighterKey: "a", headShot: head)
    }

    static func words(_ text: String, at start: Double, step: Double = 0.3) -> [Signals.Word] {
        text.split(separator: " ").enumerated().map { index, word in
            Signals.Word(text: String(word), start: start + Double(index) * step, end: start + Double(index + 1) * step)
        }
    }

    @Test("Actions under 2.5 s apart form one exchange")
    func exchanges() {
        let groups = Signals.exchanges([Self.event(1, 1), Self.event(2, 2.5), Self.event(3, 10), Self.event(4, 11)])
        #expect(groups.map { $0.map(\.id) } == [[1, 2], [3, 4]])
    }

    @Test("The crowd counts when it roars after the action, half when it was already loud")
    func crowdFollowsAction() {
        var curve = Array(repeating: -30.0, count: 40)
        curve[12] = -18 // 12 dB over the median, right after an action at 11 s
        let after = Signals.crowd(loudness: curve, median: -30, firstAction: 11, lastAction: 11)
        #expect(after > 0.7)
        curve[8] = -18 // the same roar three seconds before the action
        let before = Signals.crowd(loudness: curve, median: -30, firstAction: 11, lastAction: 11)
        #expect(before < after * 0.6)
    }

    @Test("A compressed broadcast mix scales the roar to its own range")
    func broadcastRoar() {
        // Broadcast audio moving about 2 dB around -17, with a 2.5 dB peak after an action at 20 s.
        var curve = (0..<60).map { -17.0 + Double($0 % 5) * 0.5 - 1 }
        curve[21] = -14.5
        let median = Signals.median(curve)!
        let roar = Signals.roarScale(loudness: curve, median: median)
        #expect(roar >= Signals.minimumRoar && roar < Signals.fullRoar)
        let scaled = Signals.crowd(loudness: curve, median: median, firstAction: 20, lastAction: 20, roar: roar)
        let raw = Signals.crowd(loudness: curve, median: median, firstAction: 20, lastAction: 20)
        #expect(scaled > 0.4)
        #expect(raw < 0.25)
        // A raw arena recording keeps the full 12 dB scale.
        var arena = Array(repeating: -30.0, count: 40)
        for index in stride(from: 0, to: 40, by: 3) { arena[index] = -24 }
        #expect(Signals.roarScale(loudness: arena, median: -30) == Signals.fullRoar)
    }

    @Test("Hype words, phrases and stammers raise the commentary")
    func commentary() {
        let calm = Self.words("and he is working the jab nicely here", at: 0)
        let hyped = Self.words("oh oh he's hurt big shot", at: 0)
        let low = Signals.commentary(words: calm, from: 0, to: 4, baseRate: 2.5)
        let high = Signals.commentary(words: hyped, from: 0, to: 4, baseRate: 2.5)
        #expect(high.score > low.score)
        #expect(high.hype.contains("he's hurt"))
        #expect(high.hype.contains("big shot"))
    }

    @Test("A knockdown the crowd and commentators react to outranks a quiet flurry")
    func ranking() {
        let events = [Self.event(1, 5), Self.event(2, 6), Self.event(3, 7),
                      Self.event(4, 30, "knockdown", head: true)]
        var curve = Array(repeating: -30.0, count: 60)
        curve[31] = -16; curve[32] = -17
        let words = Self.words("oh wow he dropped him", at: 30.5)
        let candidates = Signals.candidates(events: events, loudness: curve, words: words, duration: 60)
        #expect(candidates.first?.eventIDs == [4])
        #expect(candidates.count == 2)
        #expect(candidates.first.map { $0.start == 29 && $0.end == 33 } == true)
    }

    @Test("Overlapping candidate windows keep only the better one")
    func noOverlap() {
        // 3 s apart: two exchanges whose padded windows overlap.
        let events = [Self.event(1, 10, "knockdown"), Self.event(2, 13)]
        let candidates = Signals.candidates(events: events, loudness: [], words: [], duration: 30)
        #expect(candidates.map(\.eventIDs) == [[1]])
    }

    static func candidate(_ start: Double, _ end: Double, ids: [Int64], combined: Double = 0.5) -> Signals.Candidate {
        Signals.Candidate(start: start, end: end, firstAction: start + 1, lastAction: end - 3, eventIDs: ids,
                          action: combined, crowd: combined, commentary: 0, combined: combined, hype: [], words: "")
    }

    @Test("Verdicts are checked against the candidates shown")
    func parse() {
        let shown = [(index: 0, candidate: Self.candidate(10, 20, ids: [1])),
                     (index: 1, candidate: Self.candidate(30, 40, ids: [2]))]
        let text = """
        {"moments": [
          {"candidate": "C1", "keep": true, "score": 12, "start": 5, "end": 15, "kind": "KNOCKDOWN", "title": "A drops B", "reason": "Crowd erupts."},
          {"candidate": "C2", "keep": false, "score": 3, "start": 31, "end": 32, "kind": "dance", "title": "", "reason": ""},
          {"candidate": "C7", "keep": true, "score": 9},
          {"candidate": "C1", "keep": true, "score": 1}
        ]}
        """
        let verdicts = FightMoments.parse(text, candidates: shown)
        #expect(verdicts.count == 2)
        #expect(verdicts[0].score == 10)
        #expect(verdicts[0].start == 10 && verdicts[0].end == 15)
        #expect(verdicts[0].kind == "knockdown")
        #expect(verdicts[1].start == nil) // under 2 s
        #expect(verdicts[1].kind == "other")
    }

    @Test("Kept verdicts rank by score; without a judge the signals rank and say so")
    func drafts() {
        let candidates = [Self.candidate(10, 20, ids: [1], combined: 0.6), Self.candidate(30, 40, ids: [2], combined: 0.2)]
        let verdicts = [FightMoments.Verdict(index: 0, keep: true, score: 7, start: nil, end: nil, kind: "flurry", title: "T", reason: "R"),
                        FightMoments.Verdict(index: 1, keep: true, score: 9, start: nil, end: nil, kind: "knockdown", title: "K", reason: "R")]
        let judged = FightMoments.drafts(candidates: candidates, verdicts: verdicts, actions: [], names: [:])
        #expect(judged.map(\.title) == ["K", "T"])
        #expect(judged.allSatisfy { $0.judged })
        let local = FightMoments.drafts(candidates: candidates, verdicts: nil, actions: [], names: [:])
        #expect(local.count == 1)
        #expect(local.first?.judged == false)
        #expect(local.first?.score == 6)
        // A candidate the judge answered for by leaving it out is passed over, not revived by the signals.
        let partial = FightMoments.drafts(candidates: candidates, verdicts: [verdicts[1]], answered: [0, 1],
                                          actions: [], names: [:])
        #expect(partial.map(\.title) == ["K"])
        // A candidate whose call failed still falls back.
        let failed = FightMoments.drafts(candidates: candidates, verdicts: [verdicts[1]], answered: [1],
                                         actions: [], names: [:])
        #expect(failed.map(\.judged) == [true, false])
    }

    @Test("Longer hype phrases match on runs of words")
    func longPhrases() {
        let heard = Signals.commentary(words: Self.words("he took that right on the chin and went off his feet", at: 0),
                                       from: 0, to: 5, baseRate: nil).hype
        #expect(heard.contains("right on the chin"))
        #expect(heard.contains("off his feet"))
    }

    @Test("A re-score that reuses row ids still changes the actions key")
    func actionsKey() {
        let first = [FightEventRecord(id: 1, videoID: 5, time: 3.0, fighterKey: "a", action: "strike", points: 1),
                     FightEventRecord(id: 2, videoID: 5, time: 8.0, fighterKey: "b", action: "takedown", points: 2)]
        var rescored = first
        rescored[1].time = 40
        #expect(FightMoments.actionsKey(first) == FightMoments.actionsKey(first.reversed()))
        #expect(FightMoments.actionsKey(first) != FightMoments.actionsKey(rescored))
    }

    @Test("A moment covers the actions overlapping it, and its own while the scoring stands")
    func momentActionIDs() {
        func action(_ id: Int64, _ time: Double, end: Double? = nil) -> MiniWizardFightRules.Action {
            MiniWizardFightRules.Action(id: id, time: time, endTime: end, fighterKey: "a", action: "strike",
                                        outcome: nil, detail: nil, range: time...(end ?? time))
        }
        // Tightened to the finish of a submission attempt that started before it.
        let moment = FightMoment(id: 1, videoID: 5, rank: 1, start: 12, end: 18, score: 8, kind: "near_finish",
                                 title: "", reason: "", action: 1, crowd: 0, commentary: 0, eventIDs: [7, 8], judged: true)
        #expect(FightMoments.actionIDs(of: moment, in: [action(7, 10, end: 16), action(9, 30)], fresh: false) == [7])
        // Nothing overlaps: the moment's own actions while fresh, none once re-scored.
        let actions = [action(7, 3), action(8, 4), action(9, 30)]
        #expect(FightMoments.actionIDs(of: moment, in: actions, fresh: true) == [7, 8])
        #expect(FightMoments.actionIDs(of: moment, in: actions, fresh: false).isEmpty)
    }

    @Test("Stills run from just before the first action through the reaction")
    func stillTimes() {
        let times = FightMoments.stillTimes(Self.candidate(10, 20, ids: [1]))
        #expect(times.count == FightMoments.stillsPerCandidate)
        #expect(times.first == 10.5)
        #expect(times.last == 19)
    }
}
