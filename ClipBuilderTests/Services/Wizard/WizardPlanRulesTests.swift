import Foundation
import Testing

@testable import Clip_Builder

struct WizardPlanRulesTests {
    private func podcastTurns(start: Double = 100, answer: Double = 104, end: Double = 131) -> [SpeakerTurn] {
        [SpeakerTurn(videoID: 1, start: start, end: answer, cluster: 0, confidence: 1, tile: 0),
         SpeakerTurn(videoID: 1, start: answer, end: end, cluster: 0, confidence: 1, tile: 1)]
    }

    @Test func podcastKeepsWholeExchangeWithoutTargetOrWhenItFits() {
        for target: Int? in [nil, 31, 45] {
            let result = WizardPlanRules.podcastExchangeCuts(scene: 100...131, sentenceEnds: [104, 108],
                turns: podcastTurns(), proposed: [110...114], targetSeconds: target)
            #expect(result.cuts == [100...131])
            #expect(!result.exceededTarget)
        }
    }

    @Test func podcastContiguousPlannerFragmentsKeepTheAnswer() {
        let result = WizardPlanRules.podcastExchangeCuts(scene: 1419.7...1450.8,
            sentenceEnds: [1423.5, 1427.7, 1431.7, 1435.7, 1441.7],
            turns: podcastTurns(start: 1419.7, answer: 1423.5, end: 1450.8),
            proposed: [1419.7...1423.7, 1423.7...1427.7, 1427.7...1431.7, 1431.7...1435.7],
            targetSeconds: 15)
        #expect(result.cuts == [1419.7...1431.7])
        #expect(!result.exceededTarget)
    }

    @Test func podcastCompletenessOverridesLength() {
        let result = WizardPlanRules.podcastExchangeCuts(scene: 100...131, sentenceEnds: [112, 120, 125],
            turns: podcastTurns(answer: 112), proposed: [100...104], targetSeconds: 15)
        #expect(result.cuts == [100...120])
        #expect(result.exceededTarget)
    }

    @Test func podcastOpeningTurnStartingAfterTheSceneStillKeepsTheAnswer() {
        let result = WizardPlanRules.podcastExchangeCuts(scene: 100...131, sentenceEnds: [106, 112, 120, 125],
            turns: podcastTurns(start: 100.2, answer: 112), proposed: [100...104], targetSeconds: 10)
        #expect(result.cuts == [100...120])
        #expect(result.exceededTarget)
    }

    @Test func beatSnapPicksTheNearestEarlierBeat() {
        #expect(WizardPlanRules.beatSnapTarget(boundary: 10, beats: [10.05, 9.85, 9.5]) == 9.85)
        #expect(WizardPlanRules.beatSnapTarget(boundary: 10, beats: [10.05, 9.99, 9.6]) == nil)
        #expect(WizardPlanRules.beatSnapTarget(boundary: 10, beats: [.nan, 9.7]) == 9.7)
    }

    @Test func podcastMissingOrSingleSpeakerFallsBackToFirstSentence() {
        let single = [SpeakerTurn(videoID: 1, start: 100, end: 131, cluster: 0, confidence: 1)]
        for turns in [[], single] {
            let result = WizardPlanRules.podcastExchangeCuts(scene: 100...131, sentenceEnds: [104, 111, 125],
                turns: turns, proposed: [100...104], targetSeconds: 6)
            #expect(result.cuts == [100...111])
            #expect(result.exceededTarget)
        }
        let unknown = WizardPlanRules.podcastExchangeCuts(scene: 100...131, sentenceEnds: [],
            turns: [], proposed: [100...104], targetSeconds: 15)
        #expect(unknown.cuts == [100...131])
        #expect(unknown.exceededTarget)
    }

    @Test func podcastClosingJumpSurvivesOnlyWhenItFits() {
        for target in [14, 15] {
            let result = WizardPlanRules.podcastExchangeCuts(scene: 100...131,
                sentenceEnds: [104, 110, 120, 125, 130], turns: podcastTurns(),
                proposed: [100...104, 125...130], targetSeconds: target)
            #expect(result.cuts == (target == 15 ? [100...110, 125...130] : [100...110]))
            #expect(!result.exceededTarget)
        }
    }

    @Test func podcastMidSceneProposalStillStartsWithQuestion() {
        let result = WizardPlanRules.podcastExchangeCuts(scene: 100...131, sentenceEnds: [104, 110, 120, 125],
            turns: podcastTurns(), proposed: [112...118], targetSeconds: 15)
        #expect(result.cuts == [100...110])
    }

    @Test func podcastSnapsMergesClampsAndLimitsCutsInSourceOrder() {
        let ends: [Double] = [2, 4, 5, 20, 22, 23, 25, 26, 28, 29, 29.5, 29.8]
        let result = WizardPlanRules.podcastExchangeCuts(scene: 0...30, sentenceEnds: ends,
            turns: podcastTurns(start: 0, answer: 2, end: 30),
            proposed: [28...29, 25.2...25.8, 20.1...21, 21...22, 22...23,
                       -10...2, 29.5...40, 29...29.5], targetSeconds: 15)
        #expect(result.cuts == [0...5, 20...23, 25...26])
        #expect(result.cuts.count <= 3)
        for cut in result.cuts {
            #expect(([0, 30] + ends).contains(cut.lowerBound))
            #expect(([0, 30] + ends).contains(cut.upperBound))
            #expect(cut.lowerBound >= 0 && cut.upperBound <= 30)
        }
        for (first, second) in zip(result.cuts, result.cuts.dropFirst()) {
            #expect(first.upperBound < second.lowerBound)
        }
        #expect(result.cuts.last!.upperBound > 2)
    }

    @Test func podcastDropsShortClosingFragments() {
        let result = WizardPlanRules.podcastExchangeCuts(scene: 0...30,
            sentenceEnds: [2, 4, 5, 20, 20.4, 25, 26],
            turns: podcastTurns(start: 0, answer: 2, end: 30),
            proposed: [20...20.4, 25...26], targetSeconds: 15)
        #expect(result.cuts == [0...5, 25...26])
    }

    @Test func podcastClampsClosingProposalToSceneEdgeAndIgnoresOutsideRanges() {
        let result = WizardPlanRules.podcastExchangeCuts(scene: 0...30, sentenceEnds: [2, 5, 20, 28],
            turns: podcastTurns(start: 0, answer: 2, end: 30),
            proposed: [-10 ... -2, 28...40, 40...50], targetSeconds: 15)
        #expect(result.cuts == [0...5, 28...30])
        #expect(!result.exceededTarget)
    }

    @Test func podcastTranscriptShowsSourceTimesSpeakersAndBothEndsWithinCap() {
        var segments = [TranscriptSegment(start: 100, end: 104, text: "Why did you start?", words: nil)]
        for index in 0..<24 {
            let start = 104 + Double(index)
            segments.append(TranscriptSegment(start: start, end: start + 1,
                text: "Answer \(index): " + String(repeating: "detail ", count: 25) + ".", words: nil))
        }
        segments.append(TranscriptSegment(start: 128, end: 131, text: "That is the key point.", words: nil))
        var turns = podcastTurns()
        turns[0].personKey = "host"
        turns[1].personKey = "guest"
        let text = WizardPlanRules.podcastTranscriptText(scene: 100...131, segments: segments,
            turns: turns, speakerNames: ["host": "Host", "guest": "Guest"])
        #expect(text.count <= 1500)
        #expect(text.contains("[100.0–104.0] Host: Why did you start?"))
        #expect(text.contains("[… transcript truncated …]"))
        #expect(text.contains("[128.0–131.0] Guest: That is the key point."))
    }

    @Test func podcastTranscriptClampsToSceneAndCapsASingleLongSentence() {
        let segments = [TranscriptSegment(start: 0, end: 10, text: "Outside.", words: nil),
                        TranscriptSegment(start: 100, end: 131,
                            text: "Opening " + String(repeating: "word ", count: 1000) + "closing.", words: nil)]
        let text = WizardPlanRules.podcastTranscriptText(scene: 102...130, segments: segments,
            turns: [], speakerNames: [:])
        #expect(text.count <= 1500)
        #expect(text.contains("[102.0–130.0]"))
        #expect(text.contains("[… transcript truncated …]"))
        #expect(text.contains("Opening") && text.contains("closing."))
        #expect(!text.contains("Outside"))
        #expect(WizardPlanRules.podcastTranscriptText(scene: 102...130, segments: [],
            turns: [], speakerNames: [:]).isEmpty)
    }

    private func scene(id: Int64, tags: [String]) -> SceneRecord {
        var scene = Fixtures.scene(id: id)
        scene.tags = tags
        return scene
    }
    private func person(_ key: String, name: String, descriptor: String = "", hidden: Bool = false) -> PersonRecord {
        var person = PersonRecord(id: Int64(key.hashValue & 0xffff), key: key, name: name, descriptor: descriptor)
        person.hidden = hidden
        return person
    }

    @Test func longestFreeGapPicksTheWidestUncoveredStretch() {
        let gap = WizardPlanRules.longestFreeGap(start: 0, end: 20, used: [(2, 4), (10, 11)])
        #expect(gap?.start == 11 && gap?.end == 20)
        #expect(WizardPlanRules.longestFreeGap(start: 0, end: 10, used: [(0, 10)]) == nil)
        // Blockers outside the window are ignored; an unsorted list is fine.
        let inner = WizardPlanRules.longestFreeGap(start: 5, end: 15, used: [(12, 30), (-5, 6)])
        #expect(inner?.start == 6 && inner?.end == 12)
    }

    @Test func templateAdherenceFlagsDurationAndCutCount() {
        var options = WizardOptions()
        options.templateJSON = #"{"duration": 20, "cut_count": 10}"#
        let short = Fixtures.plan(clips: [Fixtures.planClip(start: 0, end: 4), Fixtures.planClip(sceneID: 2, start: 0, end: 4)])
        let findings = WizardPlanRules.templateAdherenceFindings(short, options: options)
        #expect(findings.count == 2)
        #expect(findings[0].contains("8.0s") && findings[0].contains("20.0s"))
        #expect(findings[1].contains("2 clips"))
        // A user-set target duration silences the duration check; a matching cadence silences the other.
        options.targetDurationSeconds = 8
        options.templateJSON = #"{"duration": 20, "cut_count": 2}"#
        #expect(WizardPlanRules.templateAdherenceFindings(short, options: options).isEmpty)
        #expect(WizardPlanRules.templateAdherenceFindings(short, options: WizardOptions()).isEmpty)
    }

    @Test func pinnedOverlaysRestyleAndReplaceText() {
        var options = WizardOptions()
        options.enableTextOverlays = true
        var first = Fixtures.planClip(sceneID: 1)
        var second = Fixtures.planClip(sceneID: 2)
        second.textOverlay = "ORIGINAL"
        second.overlayStyle = "bold"
        let plan = Fixtures.plan(clips: [first, second])

        options.pinnedOverlayTemplate = "minimal"
        let restyled = WizardPlanRules.enforcePinnedOverlays(plan, options: options)
        #expect(restyled.clips[1].overlayStyle == "minimal")
        #expect(restyled.clips[0].textOverlay == nil)

        options.pinnedOverlayText = "PINNED"
        let replaced = WizardPlanRules.enforcePinnedOverlays(plan, options: options)
        #expect(replaced.clips[1].textOverlay == "PINNED")

        first.textOverlay = nil
        let none = Fixtures.plan(clips: [first])
        #expect(WizardPlanRules.enforcePinnedOverlays(none, options: options).clips[0].textOverlay == "PINNED")

        options.enableTextOverlays = false
        #expect(WizardPlanRules.enforcePinnedOverlays(plan, options: options).clips[1].textOverlay == "ORIGINAL")
    }

    @Test func interviewLowerThirdsIntroduceEachPersonOnce() {
        var options = WizardOptions()
        options.enableTextOverlays = true
        options.formatPreset = "interview"
        let people = [person("ana", name: "Ana", descriptor: "Coach"), person("bo", name: "Bo"),
                      person("ghost", name: "Ghost", hidden: true)]
        let scenes: [Int64: SceneRecord] = [
            1: scene(id: 1, tags: ["person:ana"]), 2: scene(id: 2, tags: ["person:ana", "person:bo"]),
            3: scene(id: 3, tags: ["person:ghost"]),
        ]
        var titled = Fixtures.planClip(sceneID: 2)
        titled.textOverlay = "KEEP"
        let plan = Fixtures.plan(clips: [Fixtures.planClip(sceneID: 1), titled, Fixtures.planClip(sceneID: 2),
                                         Fixtures.planClip(sceneID: 3)])
        let result = WizardPlanRules.addAutomaticLowerThirds(plan, options: options, people: people, sceneMap: scenes)
        #expect(result.clips[0].textOverlay == "Ana")
        #expect(result.clips[0].overlayKicker == "Coach")
        #expect(result.clips[0].overlayStyle == "lower-third")
        #expect(result.clips[1].textOverlay == "KEEP")
        #expect(result.clips[2].textOverlay == "Bo")
        #expect(result.clips[2].overlayKicker == "Guest")
        #expect(result.clips[3].textOverlay == nil)
        options.formatPreset = "custom"
        #expect(WizardPlanRules.addAutomaticLowerThirds(plan, options: options, people: people, sceneMap: scenes)
            .clips[0].textOverlay == nil)
    }

    @Test func podcastIntroductionsFollowSpeakerTurns() {
        var options = WizardOptions()
        options.enableTextOverlays = true
        options.formatPreset = "podcast"
        let people = [person("host", name: "Host", descriptor: "Presenter")]
        var turn = SpeakerTurn(videoID: 1, start: 3, end: 5, cluster: 0, confidence: 1)
        turn.personKey = "host"
        let scenes: [Int64: SceneRecord] = [1: Fixtures.scene(id: 1, start: 2, end: 8)]
        let plan = Fixtures.plan(clips: [Fixtures.planClip(sceneID: 1, start: 2, end: 8),
                                         Fixtures.planClip(sceneID: 1, start: 2, end: 8)])
        let result = WizardPlanRules.addAutomaticLowerThirds(
            plan, options: options, people: people, sceneMap: scenes, speakerTurns: [1: [turn]])
        let intro = try? #require(result.clips[0].speakerIntroductions.first)
        #expect(intro?.text == "Host")
        #expect(intro?.startTime == 1)
        #expect(intro?.endTime == 4)
        #expect(result.clips[0].textOverlay == nil)
        // Introduced once: the second clip over the same turn gets nothing.
        #expect(result.clips[1].speakerIntroductions.isEmpty)
    }

    @Test func critiqueFeedbackBlockListsEverySectionAndTruncatesThePlan() {
        let critique = ReelCritique(score: 61, summary: "Flat hook", strengths: ["Good ending"],
                                    issues: ["Hook starts on a wide shot"], notes: ["Open on clip 3"],
                                    regenerate: true)
        let block = WizardPlanRules.critiqueFeedbackBlock(critique, attempt: 2,
                                                          previousPlanJSON: String(repeating: "x", count: 5000))
        #expect(block.contains("PROXY TAKE 2"))
        #expect(block.contains("61/100: Flat hook"))
        #expect(block.contains("- Hook starts on a wide shot"))
        #expect(block.contains("- Open on clip 3"))
        #expect(block.contains("- Good ending"))
        #expect(block.contains(String(repeating: "x", count: 4000)))
        #expect(!block.contains(String(repeating: "x", count: 4001)))
        let bare = WizardPlanRules.critiqueFeedbackBlock(
            ReelCritique(score: 70, summary: "", strengths: [], issues: [], notes: [], regenerate: false),
            attempt: 1, previousPlanJSON: "{}")
        #expect(!bare.contains("Content issues visible") && !bare.contains("Keep what"))
    }
}

extension WizardPlanRulesTests {
    @Test func pacingProtectsTheMarkedEndAndUsesScreenTime() {
        var opening = Fixtures.planClip(start: 10, end: 20)
        opening.reason = "Keep the hook at the start"
        var ending = Fixtures.planClip(sceneID: 2, start: 30, end: 40)
        ending.reason = "Keep end: payoff at end; trim start"
        ending.speed = 0.5
        ending.areaClips = [WizardPlanAreaClip(area: "Side", sceneID: 3, start: 50, end: 60)]
        let plan = Fixtures.plan(clips: [opening, ending])
        let paced = WizardPlanRules.applyPacing(plan: plan, pacing: EditPacing(cadence: .threeSeconds))
        #expect(paced.clips[0].start == 10 && paced.clips[0].end == 13)
        #expect(paced.clips[1].start == 38.5 && paced.clips[1].end == 40)
        #expect(paced.clips[1].areaClips[0].start == 58.5)
        #expect(paced.targetDuration == 6)
        #expect(plan.clips[1].start == 30)
    }

    @Test func pacingPreservesAutomaticShortClipsAndReplayPairs() {
        var replay = Fixtures.planClip(start: 0, end: 8)
        replay.replay = true
        var echo = replay
        echo.replay = false
        echo.speed = 0.5
        let short = Fixtures.planClip(sceneID: 2, start: 0, end: 1)
        let plan = Fixtures.plan(clips: [replay, echo, short])
        for pacing in [EditPacing(), EditPacing(cadence: .twoSeconds, curve: .accelerate)] {
            let result = WizardPlanRules.applyPacing(plan: plan, pacing: pacing)
            #expect(result.clips.map(\.start) == plan.clips.map(\.start))
            #expect(result.clips.map(\.end) == plan.clips.map(\.end))
        }
    }

    @Test func pacingCurveHasAFloorAndNeverExtendsFootage() {
        let clips = (0..<8).map { Fixtures.planClip(sceneID: Int64($0), start: 0, end: 10) }
        let result = WizardPlanRules.applyPacing(plan: Fixtures.plan(clips: clips),
            pacing: EditPacing(cadence: .twoSeconds, curve: .accelerate))
        let lengths = result.clips.map { ($0.end - $0.start) / $0.speed }
        #expect(lengths.first! > lengths.last!)
        #expect(lengths.allSatisfy { $0 >= 1.5 && $0 <= 10 })
    }

    @Test func transitionsAreStableValidatedAndBounded() {
        #expect(WizardPlanRules.transitions(allowed: ["fade"], count: -1).isEmpty)
        #expect(WizardPlanRules.transitions(allowed: nil, count: 2) == ["cut", "cut"])
        #expect(WizardPlanRules.transitions(allowed: ["bogus"], count: 3) == ["cut", "cut", "cut"])
        let result = WizardPlanRules.transitions(allowed: ["cut", "fade", "fade", "wipeleft"], count: 7)
        #expect(result == ["cut", "cut", "fade", "cut", "cut", "wipeleft", "cut"])
    }

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    @Test func transitionChoiceRepeatsAnEffectOrDrawsADifferentOneAtEveryCut() {
        var rng = SeededGenerator(state: 3)
        #expect(WizardPlanRules.transitions(choice: "fade", allowed: nil, count: 3, using: &rng) == ["fade", "fade", "fade"])
        #expect(WizardPlanRules.transitions(choice: "fade", allowed: nil, count: 0, using: &rng).isEmpty)
        // nil, blank, unknown, "cut", or a name outside the allowed list: planner cadence.
        for choice in [nil, "", "bogus", "cut"] {
            #expect(WizardPlanRules.transitions(choice: choice, allowed: nil, count: 2, using: &rng) == ["cut", "cut"])
        }
        #expect(WizardPlanRules.transitions(choice: "fade", allowed: ["wipeleft"], count: 3, using: &rng) == ["cut", "cut", "wipeleft"])
        // Random: every boundary gets an effect, never the same one twice in a row.
        let random = WizardPlanRules.transitions(choice: "random", allowed: ["fade", "wipeleft", "zoomin"], count: 40, using: &rng)
        #expect(random.count == 40 && !random.contains("cut"))
        #expect(random.allSatisfy { ["fade", "wipeleft", "zoomin"].contains($0) })
        #expect(zip(random, random.dropFirst()).allSatisfy { $0 != $1 })
        #expect(Set(random).count == 3)
        #expect(WizardPlanRules.transitions(choice: "random", allowed: ["fade"], count: 3, using: &rng) == ["fade", "fade", "fade"])
        #expect(WizardPlanRules.transitions(choice: "random", allowed: ["cut"], count: 2, using: &rng) == ["cut", "cut"])
        #expect(!WizardPlanRules.transitions(choice: "random", allowed: nil, count: 5, using: &rng).contains("cut"))
    }

    @Test func musicUsesStableOrderFolderBoundariesAndSufficientLength() {
        let tracks: [(name: String, duration: Double)] = [
            ("Calmer/A", 60), ("Calm/Z", 60), ("Calm/A", 9),
            ("Calm/Sub/B", 30), ("Calm/Invalid", .nan), ("Root", 90)
        ]
        #expect(WizardPlanRules.musicTrack(folder: "Calm", tracks: tracks, duration: 20) == "Calm/Sub/B")
        #expect(WizardPlanRules.musicTrack(folder: "Calm/", tracks: Array(tracks.reversed()), duration: 60) == "Calm/Z")
        #expect(WizardPlanRules.musicTrack(folder: "Calm", tracks: tracks, duration: 61) == nil)
        #expect(WizardPlanRules.musicTrack(folder: "Missing", tracks: tracks, duration: 10) == nil)
        #expect(WizardPlanRules.musicTrack(folder: nil, tracks: tracks, duration: 90) == "Root")
    }

    @Test func overlayStyleReplacesOldLookAndKeepsAllWords() {
        var clip = Fixtures.planClip()
        clip.textOverlay = "Keep these words"
        clip.overlayKicker = "Guest"
        clip.overlayStyle = "banner"
        clip.overlayAccent = "#abc"
        clip.overlayPlacement = "top"
        clip.overlayAnimation = "pop"
        clip.speakerIntroductions = [TextOverlayItem()]
        let result = WizardPlanRules.overlayStyle(plan: Fixtures.plan(clips: [clip]), style: "Saved template")
        #expect(result.clips[0].overlayStyle == "Saved template")
        #expect(result.clips[0].textOverlay == clip.textOverlay && result.clips[0].overlayKicker == "Guest")
        #expect(result.clips[0].overlayAccent == nil && result.clips[0].overlayAnimation == nil)
        #expect(result.clips[0].speakerIntroductions == clip.speakerIntroductions)
        #expect(clip.overlayStyle == "banner")
    }

    @Test func overlayStyleKeepsAutomaticLowerThirdsUnlessPinned() {
        var clip = Fixtures.planClip()
        clip.textOverlay = "Alice"
        clip.overlayStyle = "lower-third"
        clip.overlayAnimation = "slide_left"
        let plan = Fixtures.plan(clips: [clip])
        let kept = WizardPlanRules.overlayStyle(plan: plan, style: "impact")
        #expect(kept.clips[0].overlayStyle == "lower-third" && kept.clips[0].overlayAnimation == "slide_left")
        let pinned = WizardPlanRules.overlayStyle(plan: plan, style: "Saved template", overridesLowerThirds: true)
        #expect(pinned.clips[0].overlayStyle == "Saved template")
    }
}

extension WizardPlanRulesTests {
    @Test func miniCandidatesRejectOverlapAcrossSceneIDsButAllowTouchingAndDifferentVideos() {
        var firstScene = Fixtures.scene(id: 1, start: 0, end: 30)
        firstScene.videoDuration = 30
        var secondScene = firstScene
        secondScene.id = 2
        var otherVideo = firstScene
        otherVideo.id = 3
        otherVideo.videoID = 2
        otherVideo.videoPath = "/tmp/other.mp4"
        let scenes = [firstScene, secondScene, otherVideo]
        func plan(_ id: Int64, _ start: Double, _ end: Double) -> WizardPlan {
            WizardSelectionRules.snapshot(Fixtures.plan(clips: [Fixtures.planClip(sceneID: id, start: start, end: end)]), scenes: scenes)
        }
        let a = plan(1, 0, 10)
        let overlap = plan(2, 9.49, 15)
        let touching = plan(2, 10, 20)
        let other = plan(3, 0, 10)
        let kept = WizardPlanRules.candidatesWithoutOverlap([a, overlap, touching, other])
        #expect(kept.map { $0.clips[0].sceneID } == [1, 2, 3])
        #expect(kept.map { $0.clips[0].start } == [0, 10, 0])
        #expect(WizardPlanRules.candidatesWithoutOverlap([Fixtures.plan(clips: [])]).isEmpty)
        #expect(WizardPlanRules.candidatesWithoutOverlap([Fixtures.plan()]).isEmpty)
    }

    @Test(arguments: [9.49, 9.5, 9.51, 10.0])
    func miniCandidateOverlapMatchesHalfSecondValidationTolerance(start: Double) {
        let scenes = [Fixtures.scene(id: 1, start: 0, end: 20), Fixtures.scene(id: 2, start: 0, end: 20)]
        let first = WizardSelectionRules.snapshot(
            Fixtures.plan(clips: [Fixtures.planClip(sceneID: 1, start: 0, end: 10)]), scenes: scenes)
        let next = WizardSelectionRules.snapshot(
            Fixtures.plan(clips: [Fixtures.planClip(sceneID: 2, start: start, end: 15)]), scenes: scenes)
        let allowed = start >= 9.5
        #expect(WizardPlanRules.candidatesWithoutOverlap([first, next]).count == (allowed ? 2 : 1))
        #expect(WizardPlanRules.avoidsRanges(next, ranges: WizardPlanRules.footageRanges(first)) == allowed)
    }

    @Test func miniOverlapChecksSecondaryAreasAndDropsWholeCandidate() {
        let scenes = [Fixtures.scene(id: 1, start: 0, end: 30), Fixtures.scene(id: 2, start: 0, end: 30)]
        var clip = Fixtures.planClip(sceneID: 1, start: 0, end: 5)
        clip.areaClips = [WizardPlanAreaClip(area: "Side", sceneID: 2, start: 10, end: 15)]
        let first = WizardSelectionRules.snapshot(Fixtures.plan(clips: [clip]), scenes: scenes)
        let second = WizardSelectionRules.snapshot(Fixtures.plan(clips: [
            Fixtures.planClip(sceneID: 1, start: 20, end: 25),
            Fixtures.planClip(sceneID: 2, start: 12, end: 18)
        ]), scenes: scenes)
        #expect(WizardPlanRules.candidatesWithoutOverlap([first, second]).count == 1)
        // Replays inside one candidate are valid; only cross-candidate reuse is rejected.
        let replay = WizardSelectionRules.snapshot(Fixtures.plan(clips: [clip, clip]), scenes: scenes)
        #expect(WizardPlanRules.candidatesWithoutOverlap([replay]).count == 1)
    }

    @Test func miniAvoidRuleListsExactSourceRangesInStableOrder() {
        let rule = WizardPlanRules.avoidRangesRule([
            (videoID: 9, start: 100.125, end: 110.5), (videoID: 2, start: 0, end: 10),
            (videoID: 2, start: .nan, end: 12), (videoID: 2, start: 4, end: 4)
        ])
        #expect(rule.contains("Avoid all footage"))
        #expect(rule.contains("video_id 2: [0.0, 10.0) seconds\n- video_id 9: [100.125, 110.5) seconds"))
        #expect(!rule.contains("nan"))
        #expect(WizardPlanRules.avoidRangesRule([]).isEmpty)
    }
}

extension WizardPlanRulesTests {
    @Test func combinedPlanPreservesCardOrderTextAndSumOfPlaybackDurations() {
        var first = Fixtures.planClip(sceneID: 2, start: 10, end: 16)
        first.textOverlay = "First clip"
        first.speed = 2
        first.speakerIntroductions = [TextOverlayItem()]
        var second = Fixtures.planClip(sceneID: 1, start: 0, end: 4)
        second.textOverlay = "Second clip"
        second.overlayKicker = "Context"
        var firstPlan = Fixtures.plan(clips: [first])
        firstPlan.headline = "First headline"
        firstPlan = WizardSelectionRules.snapshot(firstPlan, scenes: [Fixtures.scene(id: 2, start: 10, end: 16)])
        let secondPlan = WizardSelectionRules.snapshot(Fixtures.plan(clips: [second]),
            scenes: [Fixtures.scene(id: 1, start: 0, end: 4)])
        func take(_ plan: WizardPlan, id: Int64) -> WizardSelectionTake {
            WizardSelectionTake(id: id, selectionID: id, ordinal: 1, plan: plan, sceneIDs: plan.clips.map(\.sceneID))
        }
        let joined = WizardPlanRules.combinedPlan([take(firstPlan, id: 2), take(secondPlan, id: 1)])
        #expect(joined.clips.map(\.sceneID) == [2, 1])
        #expect(joined.clips.map(\.textOverlay) == ["First clip", "Second clip"])
        #expect(joined.clips[0].speakerIntroductions == first.speakerIntroductions)
        #expect(joined.clips[1].overlayKicker == "Context")
        #expect(joined.transitions == ["cut"] && joined.targetDuration == 7)
        #expect(joined.headline == "First headline" && joined.provenance == nil && joined.musicName == nil)
        #expect(joined.footage?.map(\.sceneID) == [2, 1])
        let empty = WizardPlanRules.combinedPlan([])
        #expect(empty.clips.isEmpty && empty.transitions.isEmpty && empty.targetDuration == 0)
        #expect(WizardPlanRules.combinedPlan([take(firstPlan, id: 2)]).transitions.isEmpty)
    }

    @Test func flashWhipMixesAccentsOnEveryOtherCut() {
        let mix = WizardPlanRules.transitions(choice: WizardPlanRules.flashWhipChoice, allowed: ["cut"], count: 9)
        #expect(mix == ["cut", "flash_white", "cut", "whip_left", "cut", "flash_white", "cut", "whip_right", "cut"])
        // Fixed: the same every time, so a cached rough cut stays valid.
        #expect(WizardPlanRules.transitions(choice: WizardPlanRules.flashWhipChoice, allowed: nil, count: 9) == mix)
        #expect(mix.allSatisfy { $0 == "cut" || RenderEngine.allTransitions.contains($0) })
        #expect(WizardPlanRules.transitionChoiceTitle(WizardPlanRules.flashWhipChoice) == "Flash & Whip")
        #expect(WizardPlanRules.choosesEffects(WizardPlanRules.flashWhipChoice))
        #expect(!WizardPlanRules.choosesEffects("whip_left"))
        // A whip beside a drawn clip becomes the mix's flash, so the drawing keeps its pause.
        var options = WizardOptions()
        options.transitionChoice = WizardPlanRules.flashWhipChoice
        #expect(WizardStrikePauses.sparingDrawings(["cut", "whip_left", "cut"], drawn: [1], options: options)
                == ["cut", "flash_white", "cut"])
    }
}
