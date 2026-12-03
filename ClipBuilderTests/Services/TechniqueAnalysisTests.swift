import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

nonisolated struct TechniqueAnalysisTests {
    private let fighters = [TechniqueAnalysis.Fighter(key: "ana", name: "Ana Silva", descriptor: "red gloves, black shorts"),
                            TechniqueAnalysis.Fighter(key: "bea", name: "Bea Costa", descriptor: "blue gloves")]

    private let sample = """
    Here is the breakdown.
    ```json
    {"moments":[
      {"at_time":"44.26s","fighter":"ana silva","side":"left","title":"Lead hand drops",
       "kicker":"hands low","line":"The lead hand drops and the jab has a clear lane to the chin today",
       "figures":[
         {"kind":"oval","color":"yellow","on":"opponent.lead_hand","say":"Watch the lead hand fall to the hip."},
         {"kind":"arrow","color":"red","on":"fighter.lead_hand","to":"opponent.chin","say":"That leaves the chin open."},
         {"kind":"arrow","color":"cyan","on":"fighter.rear_foot"},
         {"kind":"oval","on":"opponent.left_ear"},
         {"kind":"stamp","color":"purple","on":"fighter's hips"}
       ],
       "summary":"Keep the hand up after every feint."},
      {"at_time":45.0,"fighter":"Bea Costa","side":"right","line":"Too close to the first one"},
      {"at_time":51.5,"fighter":"Someone Else","side":"up","line":"Weight over the front foot",
       "figures":[{"kind":"cross","color":"red","on":"lead_knee"}]},
      {"at_time":48.5,"fighter":"Ana Silva","side":"left","line":"Nothing to point at"},
      {"at_time":90,"fighter":"Ana Silva","side":"left","line":"Outside the window"},
      {"at_time":50,"fighter":"Ana Silva","side":"left"}
    ]}
    ```
    """

    @Test func thePromptNamesTheFightersTheWindowAndTheLimits() {
        let prompt = TechniqueAnalysis.prompt(window: (42, 54), fighters: fighters,
                                              hints: [TechniqueAnalysis.Hint(time: 44.25, fighter: "Ana Silva", action: "jab")],
                                              focus: fighters[1])
        #expect(prompt.contains("- Ana Silva: red gloves, black shorts"))
        #expect(prompt.contains("42.00s to 54.00s"))
        #expect(prompt.contains("- 44.25s Ana Silva: jab"))
        #expect(prompt.contains("Only comment on Bea Costa's technique"))
        #expect(prompt.contains("lead_hand"))
        #expect(prompt.contains("Never give coordinates"))
        #expect(prompt.contains("\"moments\""))
        let bare = TechniqueAnalysis.prompt(window: (0, 5), fighters: [], hints: [])
        #expect(bare.contains("not identified"))
        #expect(!bare.contains("Already scored"))
    }

    @Test func parsesASampleResponse() throws {
        let moments = TechniqueAnalysis.parse(sample, window: (42, 54), fighters: fighters, stills: [44.0, 44.25, 44.5, 51.5])
        #expect(moments.map(\.time) == [44.25, 51.5])
        #expect(moments.map(\.id) == [0, 1])
        let first = try #require(moments.first)
        #expect(first.fighterKey == "ana")
        #expect(first.fighterName == "Ana Silva")
        #expect(first.side == .left)
        #expect(first.kicker == "HANDS LOW")
        #expect(first.line?.split(separator: " ").count == TechniqueAnalysis.lineWords)
        #expect(first.summary == "Keep the hand up after every feint.")
        // The unknown part is dropped; the arrow with no end marks the spot;
        // an unknown kind and colour fall back to a yellow oval.
        #expect(first.marks.map(\.kind) == [.oval, .arrow, .oval, .oval])
        #expect(first.marks.map(\.color) == [.yellow, .red, .cyan, .yellow])
        #expect(first.marks[1].to == TechniqueAnalysis.Anchor(who: .opponent, part: .chin))
        #expect(first.marks[2].to == nil)
        #expect(first.marks[3].on == TechniqueAnalysis.Anchor(who: .fighter, part: .hips))
        #expect(first.marks[0].say == "Watch the lead hand fall to the hip.")
        // An unlisted fighter keeps the model's name and gets no key or side.
        #expect(moments[1].fighterKey.isEmpty)
        #expect(moments[1].fighterName == "Someone Else")
        #expect(moments[1].side == nil)
        #expect(moments[1].title == "Weight over the front foot")
    }

    @Test func theCommentaryDepthSetsTheLimitsAndThePauseLength() {
        typealias Depth = TechniqueAnalysis.Depth
        #expect(Depth.allCases.map(\.typicalPause) == Depth.allCases.map(\.typicalPause).sorted())
        #expect(Depth.brief.typicalPause < 9)
        let brief = TechniqueAnalysis.prompt(window: (0, 5), fighters: fighters, hints: [], depth: .brief)
        #expect(brief.contains("one to 2"))
        #expect(brief.contains("at most 8 words"))
        #expect(brief.contains("Leave \"summary\" out"))
        let detailed = TechniqueAnalysis.prompt(window: (0, 5), fighters: fighters, hints: [], depth: .detailed)
        #expect(detailed.contains("one to 4"))
        #expect(detailed.contains("one closing sentence, at most 22 words"))

        let moments = TechniqueAnalysis.parse(sample, window: (42, 54), fighters: fighters, depth: .brief)
        let first = moments[0]
        #expect(first.marks.count == 2)
        #expect(first.summary == nil)
        #expect(first.marks.allSatisfy { ($0.say ?? "").split(separator: " ").count <= 8 })
        #expect(first.marks[0].say == "Watch the lead hand fall to the hip.")
    }

    @Test func momentsOfEveryWindowBecomeOneSpacedList() {
        let first = TechniqueAnalysis.parse(sample, window: (42, 54), fighters: fighters)
        var late = first[0]
        late.time = 53
        var next = first[0]
        next.time = 54.5
        var later = first[0]
        later.time = 60
        let merged = TechniqueAnalysis.merged([[next, later], first, [late]])
        // 53 is too close to 51.5, and 54.5 to nothing kept after it.
        #expect(merged.map(\.time) == [44.26, 51.5, 60])
        #expect(merged.map(\.id) == [0, 1, 2])
    }

    @Test func smallModelsAreRecognised() {
        #expect(TechniqueAnalysis.isSmallModel("claude-haiku-4-5-20251001"))
        #expect(TechniqueAnalysis.isSmallModel("gemini-3.8-flash-medium"))
        #expect(!TechniqueAnalysis.isSmallModel("claude-sonnet-5-5"))
        #expect(!TechniqueAnalysis.isSmallModel(nil))
    }

    @Test func anUnreadableResponseGivesNoMoments() {
        #expect(TechniqueAnalysis.parse("I could not see the stills.", window: (0, 10), fighters: fighters).isEmpty)
        #expect(TechniqueAnalysis.parse(#"{"moments":"none"}"#, window: (0, 10), fighters: fighters).isEmpty)
        #expect(TechniqueAnalysis.parse(#"{"moments":[]}"#, window: (0, 10), fighters: fighters).isEmpty)
    }

    private func pose(x: CGFloat, lead: CGFloat, rear: CGFloat, ankles: Bool = true) -> StrikeHighlightRules.Pose {
        var joints: [StrikeHighlightRules.Joint: CGPoint] = [
            .nose: CGPoint(x: x, y: 0.2), .neck: CGPoint(x: x, y: 0.3), .root: CGPoint(x: x, y: 0.55),
            .leftWrist: CGPoint(x: lead, y: 0.5), .rightWrist: CGPoint(x: rear, y: 0.35),
            .leftAnkle: CGPoint(x: x - 0.05, y: 0.9),
        ]
        if ankles { joints[.rightAnkle] = CGPoint(x: x + 0.05, y: 0.9) }
        return StrikeHighlightRules.Pose(joints: joints)
    }

    private func moment(_ marks: [TechniqueAnalysis.Mark], side: TechniqueAnalysis.Side? = .left) -> TechniqueAnalysis.Moment {
        TechniqueAnalysis.Moment(id: 0, time: 44.25, fighterKey: "ana", fighterName: "Ana Silva", side: side,
                                 title: "Lead hand drops", kicker: "HANDS LOW", line: "The jab has a clear lane.",
                                 marks: marks, summary: "Keep the hand up.")
    }

    @Test func figuresAreDrawnOnTheNamedBodyParts() throws {
        let left = pose(x: 0.3, lead: 0.42, rear: 0.28), right = pose(x: 0.7, lead: 0.6, rear: 0.74)
        let marks = [
            TechniqueAnalysis.Mark(kind: .oval, color: .yellow, on: .init(who: .opponent, part: .leadHand), say: "The hand."),
            TechniqueAnalysis.Mark(kind: .arrow, color: .red, on: .init(who: .fighter, part: .leadHand),
                                   to: .init(who: .opponent, part: .chin)),
        ]
        // Listed right first: the side decides who is who, not the order.
        let figures = TechniqueAnalysis.place(moment(marks), poses: [right, left], aspect: 16.0 / 9)
        #expect(figures.map(\.kind) == [.oval, .arrow])
        let oval = try #require(figures.first)
        let centre = CGPoint(x: (oval.points[0].x + oval.points[1].x) / 2, y: (oval.points[0].y + oval.points[1].y) / 2)
        #expect(abs(centre.x - 0.6) < 0.0001 && abs(centre.y - 0.5) < 0.0001)
        // Round in the picture: the box is narrower in frame units by the aspect.
        let size = CGSize(width: oval.points[1].x - oval.points[0].x, height: oval.points[1].y - oval.points[0].y)
        #expect(abs(size.height - 2 * TechniqueAnalysis.boxRadius * right.height) < 0.0001)
        #expect(abs(size.width * 16 / 9 - size.height) < 0.0001)
        #expect(oval.say == "The hand.")
        #expect(figures[1].points[0] == CGPoint(x: 0.42, y: 0.5))
        #expect(abs(figures[1].points[1].x - 0.7) < 0.0001 && abs(figures[1].points[1].y - 0.25) < 0.0001)

        // The same moment told from the other side swaps the fighters.
        let swapped = TechniqueAnalysis.place(moment(marks, side: .right), poses: [left, right], aspect: 16.0 / 9)
        #expect(swapped[1].points[0] == CGPoint(x: 0.6, y: 0.5))
    }

    @Test func aFigureWhoseJointsAreMissingIsLeftOut() {
        let left = pose(x: 0.3, lead: 0.42, rear: 0.28), right = pose(x: 0.7, lead: 0.6, rear: 0.74, ankles: false)
        let marks = [
            TechniqueAnalysis.Mark(kind: .cross, color: .red, on: .init(who: .opponent, part: .rearFoot)),
            TechniqueAnalysis.Mark(kind: .rectangle, color: .green, on: .init(who: .fighter, part: .rearFoot)),
            TechniqueAnalysis.Mark(kind: .line, color: .white, on: .init(who: .fighter, part: .chest),
                                   to: .init(who: .fighter, part: .chest)),
        ]
        #expect(TechniqueAnalysis.place(moment(marks), poses: [left, right], aspect: 1).map(\.kind) == [.rectangle])
        // One skeleton, or no side: nobody can be told apart, nothing is drawn.
        #expect(TechniqueAnalysis.place(moment(marks), poses: [left], aspect: 1).isEmpty)
        #expect(TechniqueAnalysis.place(moment(marks, side: nil), poses: [left, right], aspect: 1).isEmpty)
    }

    @Test func theModelIsAskedToPointAtEachBodyPartOnce() {
        let item = moment([
            TechniqueAnalysis.Mark(kind: .oval, color: .yellow, on: .init(who: .opponent, part: .leadHand)),
            TechniqueAnalysis.Mark(kind: .arrow, color: .red, on: .init(who: .fighter, part: .rearHand),
                                   to: .init(who: .opponent, part: .leadHand)),
        ])
        let targets = TechniqueAnalysis.targets(for: item, fighters: fighters)
        #expect(targets.map(\.name) == ["Bea Costa's lead hand", "Ana Silva's rear hand"])
        let prompt = TechniqueAnalysis.pointPrompt(moment: item, targets: targets, fighters: fighters)
        #expect(prompt.contains("1. Bea Costa's lead hand\n2. Ana Silva's rear hand"))
        #expect(prompt.contains("never guess a hidden part"))
        #expect(TechniqueAnalysis.targets(for: item, fighters: []).first?.name == "the other fighter's lead hand")
    }

    @Test func figuresAreDrawnOnTheSpotsTheModelPointedAt() throws {
        let hand = TechniqueAnalysis.Anchor(who: .opponent, part: .leadHand)
        let glove = TechniqueAnalysis.Anchor(who: .fighter, part: .rearHand)
        let foot = TechniqueAnalysis.Anchor(who: .fighter, part: .leadFoot)
        let item = moment([
            TechniqueAnalysis.Mark(kind: .oval, color: .yellow, on: hand, say: "The hand."),
            TechniqueAnalysis.Mark(kind: .arrow, color: .red, on: glove, to: hand),
            TechniqueAnalysis.Mark(kind: .cross, color: .red, on: foot),
        ])
        let targets = TechniqueAnalysis.targets(for: item, fighters: fighters)
        let raw = """
        ```json
        {"points":[{"n":1,"x":60,"y":50,"r":10,"visible":true},{"n":2,"x":"20","y":50,"r":90},
                   {"n":3,"x":40,"y":90,"visible":false},{"n":9,"x":1,"y":1},{"n":1,"x":160,"y":50}]}
        ```
        """
        let spots = TechniqueAnalysis.parseSpots(raw, targets: targets)
        #expect(spots[hand] == TechniqueAnalysis.Spot(point: CGPoint(x: 0.6, y: 0.5), radius: 0.1))
        #expect(spots[glove]?.radius == TechniqueAnalysis.maximumSpot)
        #expect(spots[foot] == nil)
        // The hidden foot's figure is left out; the arrow stops short of the hand.
        let figures = TechniqueAnalysis.place(item, spots: spots, aspect: 2)
        #expect(figures.map(\.kind) == [.oval, .arrow])
        #expect(abs(figures[0].points[1].x - figures[0].points[0].x - 0.1) < 0.0001)
        #expect(abs(figures[0].points[1].y - figures[0].points[0].y - 0.2) < 0.0001)
        #expect(figures[1].points[0] == CGPoint(x: 0.2, y: 0.5))
        let tip = try #require(figures[1].points.last)
        #expect(tip.x < 0.6 && tip.x > 0.5 && tip.y == 0.5)
        #expect(TechniqueAnalysis.parseSpots("no idea", targets: targets).isEmpty)
    }

    @Test func aFigureMayNameTheFighterInsteadOfTheRole() {
        let raw = """
        {"moments":[{"at_time":44.25,"fighter":"Bea Costa","side":"right","line":"The hand reaches.",
          "figures":[{"kind":"oval","on":"bea costa.lead_hand"},{"kind":"oval","on":"Costa's chin"},
                     {"kind":"arrow","on":"silva.rear_hand","to":"bea_costa.chin"},
                     {"kind":"oval","on":"nobody.chin"}]}]}
        """
        let marks = TechniqueAnalysis.parse(raw, window: (42, 54), fighters: fighters, stills: [], depth: .detailed)
            .first?.marks ?? []
        #expect(marks.map(\.on) == [.init(who: .fighter, part: .leadHand), .init(who: .fighter, part: .chin),
                                    .init(who: .opponent, part: .rearHand)])
        #expect(marks.last?.to == .init(who: .fighter, part: .chin))
    }

    @Test func theFightersAreBoxedBeforeAnyPartIsPointedAt() {
        let item = moment([TechniqueAnalysis.Mark(kind: .oval, color: .yellow, on: .init(who: .opponent, part: .leadHand))])
        let prompt = TechniqueAnalysis.boxPrompt(moment: item, fighters: fighters)
        #expect(prompt.contains("1. Ana Silva (the one on the left of the two)\n2. Bea Costa (the one on the right of the two)"))
        #expect(prompt.contains("are not fighters"))
        let raw = """
        {"fighters":[{"n":1,"x0":40,"y0":10,"x1":60,"y1":"90","visible":true},
                     {"n":2,"x0":70,"y0":20,"x1":71,"y1":80},{"n":3,"x0":0,"y0":0,"x1":50,"y1":50}]}
        """
        let boxes = TechniqueAnalysis.parseBoxes(raw)
        // The second box is a sliver and the third names nobody.
        #expect(boxes.keys.map(\.rawValue) == ["fighter"])
        let box = boxes[.fighter] ?? .zero
        #expect(abs(box.minX - 0.4) < 0.0001 && abs(box.maxX - 0.6) < 0.0001 && abs(box.height - 0.8) < 0.0001)
        #expect(TechniqueAnalysis.parseBoxes(#"{"fighters":[{"n":2,"x0":10,"y0":10,"x1":40,"y1":90,"visible":false}]}"#).isEmpty)
        // A model that corrects itself: the last object is the answer.
        let twice = #"{"fighters":[{"n":1,"x0":50,"y0":8,"x1":63,"y1":77}]}"#
            + "\n\nWait, let me correct that.\n\n" + #"{"fighters":[{"n":1,"x0":55,"y0":8,"x1":70,"y1":76}]}"#
        #expect(abs((TechniqueAnalysis.parseBoxes(twice)[.fighter]?.minX ?? 0) - 0.55) < 0.0001)
        // Corners the other way round are the same box.
        #expect(abs((TechniqueAnalysis.parseBoxes(#"{"fighters":[{"n":1,"x0":60,"y0":10,"x1":40,"y1":90}]}"#)[.fighter]?.minX ?? 0) - 0.4) < 0.0001)
    }

    @Test func aCloseUpKeepsAMarginAndStaysInsideTheFrame() {
        // 0.8 tall is the longer side on a 2:1 frame: 0.12 of margin up and
        // down, 0.06 left and right.
        let zoom = TechniqueAnalysis.zoom(CGRect(x: 0.4, y: 0.1, width: 0.2, height: 0.8), aspect: 2)
        #expect(abs(zoom.minX - 0.34) < 0.0001 && abs(zoom.maxX - 0.66) < 0.0001)
        #expect(zoom.minY == 0 && abs(zoom.maxY - 1) < 0.0001)
    }

    @Test func aSpotOnACloseUpIsMappedBackToTheFrame() {
        let hand = TechniqueAnalysis.Anchor(who: .opponent, part: .leadHand)
        let glove = TechniqueAnalysis.Anchor(who: .fighter, part: .rearHand)
        let item = moment([TechniqueAnalysis.Mark(kind: .arrow, color: .red, on: glove, to: hand)])
        let targets = TechniqueAnalysis.targets(for: item, fighters: fighters)
        let prompt = TechniqueAnalysis.zoomPrompt(moment: item, targets: targets, fighters: fighters,
                                                  pictures: [.fighter, .opponent])
        #expect(prompt.contains("Picture 1 is around Ana Silva (red gloves, black shorts). Picture 2 is around Bea Costa (blue gloves)."))
        #expect(prompt.contains("1. Ana Silva's rear hand, in picture 1\n2. Bea Costa's lead hand, in picture 2"))
        let crops: [TechniqueAnalysis.Who: CGRect] = [.fighter: CGRect(x: 0.2, y: 0.1, width: 0.2, height: 0.8),
                                                      .opponent: CGRect(x: 0.5, y: 0, width: 0.4, height: 0.5)]
        let raw = #"{"points":[{"n":1,"x":50,"y":50,"r":10},{"n":2,"x":25,"y":80,"r":10}]}"#
        let spots = TechniqueAnalysis.parseSpots(raw, targets: targets, crops: crops)
        // The middle of the first close-up, and a quarter across the second.
        #expect(abs((spots[glove]?.point.x ?? 0) - 0.3) < 0.0001 && abs((spots[glove]?.point.y ?? 0) - 0.5) < 0.0001)
        #expect(abs((spots[hand]?.point.x ?? 0) - 0.6) < 0.0001 && abs((spots[hand]?.point.y ?? 0) - 0.4) < 0.0001)
        // The radius is in the close-up's y units: 10 of a picture 0.8 tall.
        #expect(abs((spots[glove]?.radius ?? 0) - 0.08) < 0.0001)
        #expect(abs((spots[hand]?.radius ?? 0) - 0.05) < 0.0001)
    }

    @Test func aMomentBecomesAPacedDrawingWithItsTextAndScript() {
        let left = pose(x: 0.3, lead: 0.42, rear: 0.28), right = pose(x: 0.7, lead: 0.6, rear: 0.74)
        let item = moment([
            TechniqueAnalysis.Mark(kind: .oval, color: .yellow, on: .init(who: .opponent, part: .leadHand),
                                   say: "Watch the lead hand fall all the way down to the hip here."),
            TechniqueAnalysis.Mark(kind: .oval, color: .red, on: .init(who: .opponent, part: .chin), say: "The chin is open."),
        ])
        let drawing = TechniqueAnalysis.drawing(for: item, figures: TechniqueAnalysis.place(item, poses: [left, right], aspect: 1))
        #expect(drawing.time == 44.25)
        #expect(drawing.caption == Telestration.Caption(kicker: "HANDS LOW", line: "The jab has a clear lane."))
        #expect(drawing.summary == "Keep the hand up.")
        #expect((drawing.figures[1].wait ?? 0) > 3)
        #expect(TelestrationScript.cues(of: drawing).count == 3)
        #expect(StrikeFreezeRules.drawingHoldRange.contains(drawing.duration))
    }

    @Test func aSegmentIsCutIntoCallsAndTheWholeVideoFollowsTheScoredEvents() {
        func spans(_ ranges: [TechniqueAnalysis.Range]) -> [[Double]] { ranges.map { [$0.start, $0.end] } }
        #expect(spans(TechniqueAnalysis.windows(scope: .segment(42...72), eventTimes: [], duration: 600))
            == [[42, 52], [52, 62], [62, 72]])
        #expect(spans(TechniqueAnalysis.windows(scope: .segment(590...640), eventTimes: [], duration: 600)) == [[590, 600]])
        let events: [(time: Double, end: Double?)] = [(40, nil), (10, nil), (11, 12.5)]
        #expect(spans(TechniqueAnalysis.windows(scope: .wholeVideo, eventTimes: events, duration: 600))
            == [[7, 15], [37, 42.5]])
        #expect(TechniqueAnalysis.windows(scope: .wholeVideo, eventTimes: [], duration: 60).count == 5)
        #expect(TechniqueAnalysis.windows(scope: .wholeVideo, eventTimes: [], duration: 600).isEmpty)
    }

    @Test func theClipRunsFromTheSetupThroughThePauseToTheResult() throws {
        func moment(_ extra: String) throws -> TechniqueAnalysis.Moment {
            let raw = #"{"moments":[{"at_time":20,"fighter":"Ana Silva","side":"left","line":"Her hand drops","#
                + extra + #""figures":[{"kind":"oval","on":"fighter.lead_hand"}]}]}"#
            return try #require(TechniqueAnalysis.parse(raw, window: (10, 30), fighters: fighters).first)
        }
        // The model's own setup and result.
        #expect(try moment(#""setup_time":17.5,"result_time":21.25,"#).clip(duration: 60) == 17.5...21.25)
        // None named: three seconds of setup, two and a half of result.
        #expect(try moment("").clip(duration: 60) == 17...22.5)
        // Too tight or too wide is brought inside the limits; the pause is never at an edge.
        #expect(try moment(#""setup_time":19.9,"result_time":20.1,"#).clip(duration: 60) == 19...20.75)
        #expect(try moment(#""setup_time":2,"result_time":55,"#).clip(duration: 60) == 14...26)
        // The video ends first.
        #expect(try moment("").clip(duration: 21) == 17...21)
        // An analysis saved before clips existed still gets one.
        var old = try moment("")
        old.clipStart = nil
        old.clipEnd = nil
        #expect(old.clip(duration: 60) == 17...22.5)
        old.time = 1
        #expect(old.clip(duration: 60) == 0...3.5)
    }

    @Test func thePromptAsksForPunishedMistakesAndTheirClip() {
        let prompt = TechniqueAnalysis.prompt(window: (42, 54), fighters: fighters, hints: [])
        #expect(prompt.contains("mistakes that got punished"))
        #expect(prompt.contains("\"setup_time\"") && prompt.contains("\"result_time\""))
        #expect(prompt.contains("never pick the still of the impact itself"))
    }
}
