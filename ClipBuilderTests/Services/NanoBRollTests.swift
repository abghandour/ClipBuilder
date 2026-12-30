import Foundation
import Testing
@testable import Clip_Builder

/// docs/Nano-BRoll-Redesign-Plan.md: B-roll made over the reel's own words.
@Suite("Nano quick B-roll")
struct NanoBRollTests {
    private let passage = NanoClip(start: 10, end: 20)

    private func cut(_ start: Double, _ end: Double, offset: Double = 0) -> BRollCut {
        BRollCut(start: start, end: end, sceneID: 7, sceneOffset: offset, reason: "words", origin: .user)
    }

    private func broll(_ start: Double, _ length: Double, in footageIn: Double = 0) -> NanoReelBRoll {
        NanoReelBRoll(start: start, length: length, footageIn: footageIn, sceneID: 7, videoID: nil, reason: "words")
    }

    @Test func aBRollAcrossTheCutIsStoredAsOnePiecePerPassage() {
        // Reel: passage A 10–20 (reel 0–10), passage B 40–45 (reel 10–15).
        let clips = [NanoClip(start: 10, end: 20), NanoClip(start: 40, end: 45)]
        let made = broll(7, 6, in: 2)
        let stored = NanoBRollRules.applying([made], to: clips)
        let a = stored[0].brollCuts ?? [], b = stored[1].brollCuts ?? []
        #expect(a.count == 1 && b.count == 1)
        #expect(a[0].start == 17 && a[0].end == 20 && a[0].sceneOffset == 2)
        // The footage runs on across the cut: 3 s later in the footage.
        #expect(b[0].start == 40 && b[0].end == 43 && b[0].sceneOffset == 5)
        #expect(a[0].spanID == made.id && b[0].spanID == made.id && a[0].id == made.id)
        // Read back, it is one B-roll again.
        #expect(NanoBRollRules.reel(stored) == [made])
    }

    @Test func aBRollInsideOnePassageHasNoSpan() {
        let stored = NanoBRollRules.applying([broll(1, 2)], to: [passage])
        #expect(stored[0].brollCuts?.first?.spanID == nil)
        #expect(stored[0].brollCuts?.first?.start == 11)
    }

    @Test func makingStartsOnTheFirstWordAndStopsAtFootageAndReelEnd() throws {
        let made = try #require(NanoBRollRules.made(over: 2...6, reelLength: 15, footageLength: 30,
                                                    sceneID: 7, videoID: nil, reason: "w"))
        #expect(made.start == 2 && made.length == 4 && made.footageIn == 0)
        #expect(NanoBRollRules.made(over: 2...6, reelLength: 15, footageLength: 1.5, sceneID: 7, videoID: nil, reason: "")?.length == 1.5)
        #expect(NanoBRollRules.made(over: 12...20, reelLength: 15, footageLength: 30, sceneID: 7, videoID: nil, reason: "")?.length == 3)
        #expect(NanoBRollRules.made(over: 14.9...15, reelLength: 15, footageLength: 30, sceneID: 7, videoID: nil, reason: "") == nil)
    }

    @Test func trimmingMovesTheWordsWithTheFootage() {
        let base = broll(2, 4, in: 1)
        // Trim the end: the B-roll stops sooner on the reel.
        let shorter = NanoBRollRules.trimmed(base, footageIn: 1, footageOut: 3, footageLength: 10, reelLength: 15)
        #expect(shorter.start == 2 && shorter.length == 2 && shorter.footageIn == 1)
        // Trim the start later: it starts later in the footage and is shorter.
        let later = NanoBRollRules.trimmed(base, footageIn: 2.5, footageOut: 5, footageLength: 10, reelLength: 15)
        #expect(later.footageIn == 2.5 && later.length == 2.5)
        // Never past the footage, the reel's end, or under the minimum.
        #expect(NanoBRollRules.trimmed(base, footageIn: 1, footageOut: 40, footageLength: 10, reelLength: 15).length == 9)
        #expect(NanoBRollRules.trimmed(base, footageIn: 0, footageOut: 40, footageLength: 30, reelLength: 15).length == 13)
        #expect(NanoBRollRules.trimmed(base, footageIn: 3, footageOut: 3.1, footageLength: 10, reelLength: 15).length
                == NanoBRollRules.minimumLength)
        #expect(NanoBRollRules.trimmed(base, footageIn: -2, footageOut: 3, footageLength: 10, reelLength: 15).footageIn == 0)
        let swapped = NanoBRollRules.replacing(broll(2, 4, in: 2), sceneID: 0, videoID: 3, footageLength: 1)
        #expect(swapped.videoID == 3 && swapped.footageIn == 0 && swapped.length == 1)
    }

    @Test func aNewBRollCutsAwayWhatLayUnderIt() {
        let old = broll(2, 8, in: 1)
        let placed = NanoBRollRules.placing(broll(4, 2), among: [old])
        #expect(placed.count == 3)
        #expect(placed[0].id == old.id && placed[0].start == 2 && placed[0].length == 2)
        #expect(placed[1].start == 4 && placed[1].length == 2)
        // The later part plays on from where the old footage would have been.
        #expect(placed[2].start == 6 && placed[2].length == 4 && placed[2].footageIn == 5 && placed[2].id != old.id)
        // Fully covered: gone.
        #expect(NanoBRollRules.placing(broll(1, 12), among: [old]).count == 1)
    }

    @Test func passageEditsKeepCutsOnTheirWords() {
        var clip = passage
        clip.brollCuts = [cut(11, 13), cut(15, 19)]
        var draft = NanoDraft(clips: [clip])
        // Trimming the end clamps the later cut; trimming the start carries the footage.
        draft.trim(clip.id, to: 12...18)
        let trimmed = draft.clips[0].brollCuts ?? []
        #expect(trimmed.map(\.start) == [12, 15] && trimmed.map(\.end) == [13, 18])
        #expect(trimmed[0].sceneOffset == 1)
        // Taking out the middle words splits the passage; each cut stays with its words.
        draft.removeWords(13.5...14.5)
        #expect(draft.clips.map(\.range) == [12...13.5, 14.5...18])
        #expect(draft.clips[0].brollCuts?.map(\.start) == [12])
        #expect(draft.clips[1].brollCuts?.map(\.start) == [15])
        #expect(draft.clips[0].id == clip.id && draft.clips[1].id != clip.id)
        // Undo brings the cuts back with the words.
        draft.undo()
        #expect(draft.clips.count == 1 && draft.clips[0].brollCuts?.count == 2)
    }

    @Test func removingOrMovingAPassageRemovesTheBRollOnIt() {
        let a = NanoClip(start: 10, end: 20), b = NanoClip(start: 40, end: 45), c = NanoClip(start: 60, end: 70)
        // B1 crosses from A into B; B2 lies in C only.
        let across = broll(8, 4), onC = broll(16, 2)
        var draft = NanoDraft(clips: NanoBRollRules.applying([across, onC], to: [a, b, c]))
        #expect(NanoBRollRules.touching(b.id, in: draft.clips).map(\.broll.id) == [across.id])
        #expect(NanoBRollRules.touching(c.id, in: draft.clips).map(\.number) == [2])
        // Moving B removes B1 from A too, and keeps B2.
        draft.movePassage(b.id, by: 1)
        #expect(draft.clips.map(\.id) == [a.id, c.id, b.id])
        #expect(NanoBRollRules.reel(draft.clips).count == 1 && draft.clips[0].brollCuts == nil)
        draft.undo()
        #expect(NanoBRollRules.reel(draft.clips).count == 2)
        // Removing C takes B2 with it; B1 stays.
        draft.removePassage(c.id)
        #expect(draft.clips.count == 2 && NanoBRollRules.reel(draft.clips).map(\.id) == [across.id])
        // A move past the ends does nothing.
        let moved = draft.movePassage(a.id, by: -1)
        #expect(!moved)
    }

    @Test func setReplaceAndRemoveAreUndoSteps() {
        var draft = NanoDraft(clips: [passage])
        var made = broll(2, 2)
        draft.setBRoll(made)
        made.length = 3
        draft.setBRoll(made)
        #expect(NanoBRollRules.reel(draft.clips) == [made])
        #expect(NanoBRollRules.numbered(draft.clips).map(\.number) == [1])
        draft.removeBRoll(made.id)
        #expect(draft.clips[0].brollCuts == nil)
        draft.undo()
        #expect(NanoBRollRules.reel(draft.clips).first?.length == 3)
    }

    @Test func removingWholePassageWordsRemovesItsCuts() {
        var clip = passage
        clip.brollCuts = [cut(11, 13)]
        var draft = NanoDraft(clips: [clip, NanoClip(start: 30, end: 32)])
        draft.removeWords(10...20)
        #expect(draft.clips.count == 1 && draft.clips[0].start == 30)
    }

    @Test func thePlanCarriesTheCutsAndOldReelsStillDecode() throws {
        var clip = passage
        clip.brollCuts = [cut(12, 14)]
        let plan = NanoPlan.plan(clips: [clip, NanoClip(start: 30, end: 32)], sceneIDs: [1, 2], name: "Reel", headline: nil)
        #expect(plan.clips[0].brollCuts == clip.brollCuts && plan.clips[1].brollCuts == nil)
        let old = #"[{"id":"\#(UUID().uuidString)","start":1,"end":2}]"#
        let decoded = try JSONDecoder().decode([NanoClip].self, from: Data(old.utf8))
        #expect(decoded.first?.brollCuts == nil)
        let oldCut = #"{"id":"\#(UUID().uuidString)","start":1,"end":2,"sceneID":3,"sceneOffset":0,"reason":"r","origin":"user"}"#
        #expect(try JSONDecoder().decode(BRollCut.self, from: Data(oldCut.utf8)).videoID == nil)
    }

    @Test func aWholeVideoCutRendersFromTheVideoFullFrameAndMuted() {
        var video = Fixtures.video(id: 9)
        video.path = "/tmp/broll.mp4"
        var fromVideo = cut(12, 14, offset: 3)
        fromVideo.sceneID = 0
        fromVideo.videoID = 9
        let clips = BRollCutMapping.timelineClips([fromVideo, cut(15, 16)], sourceRange: 10...20,
                                                 scenes: [Fixtures.scene(id: 7, start: 2, end: 6)], videos: [video])
        #expect(clips.count == 2)
        #expect(clips[0].videoFile == "/tmp/broll.mp4" && clips[0].sceneID == nil)
        #expect(clips[0].sourceStart == 3 && clips[0].sourceEnd == 5 && clips[0].startTime == 2)
        #expect(clips[0].isCutaway && clips[0].muted && clips[0].coverAllAreas)
        #expect(clips[1].sceneID == 7 && clips[1].sourceStart == 2 && clips[1].startTime == 5)
    }

    @Test func placedBRollSurvivesTheOptionsRoundTrip() throws {
        var options = WizardOptions()
        options.placedBRoll = true
        options.useBRoll = false
        let decoded = try JSONDecoder().decode(WizardOptions.self, from: JSONEncoder().encode(options))
        #expect(decoded.placedBRoll == true && !decoded.useBRoll)
    }

    @Test func coveredWordsFollowTheLength() {
        let words = (0..<8).map { TranscriptQATrim.Word(id: $0, text: "w\($0)", start: 10 + Double($0), end: 10.8 + Double($0)) }
        #expect(NanoBRollRules.coveredRange(12...14, words: words) == 12...13.8)
        #expect(NanoBRollRules.coveredRange(12...14.4, words: words) == 12...14.8)
    }

    @Test func speakerTimeAddsEachTurnCutToItsPassage() {
        let words = (0..<30).map { TranscriptQATrim.Word(id: $0, text: "w\($0)", start: Double($0) * 2, end: Double($0) * 2 + 1) }
        var source = TranscriptQATrim.Transcript()
        source.words = words
        source.lines = [TranscriptQATrim.Line(id: 0, start: 0, end: 30, speaker: "Ana", words: Array(words[0..<15])),
                        TranscriptQATrim.Line(id: 1, start: 30, end: 60, speaker: "Raoni", words: Array(words[15...]))]
        // Passage 1: 40–46 (Raoni's w20–w22: 40 to 45), passage 2: 26–33
        // (Ana's w13–w14: 26 to 29, then Raoni's w15–w16: 30 to 33).
        let entries = NanoSpeakerTime.entries([NanoClip(start: 40, end: 46), NanoClip(start: 26, end: 33)], source: source)
        #expect(entries == [.init(name: "Raoni", seconds: 8), .init(name: "Ana", seconds: 3)])
        #expect(NanoSpeakerTime.entries([], source: source).isEmpty)
    }

    @Test func aTurnRunsFromItsNameToItsLastContinuingLine() {
        let lines = [
            TranscriptQATrim.Line(id: 0, start: 0, end: 4, speaker: "Ana", words: []),
            TranscriptQATrim.Line(id: 1, start: 4.5, end: 14, speaker: "Raoni", words: []),
            TranscriptQATrim.Line(id: 2, start: 15, end: 30, speaker: "Raoni", words: [], continuesSpeaker: true),
            TranscriptQATrim.Line(id: 3, start: 31, end: 33.25, speaker: "Ana", words: []),
        ]
        #expect(TranscriptQATrim.turnLengths(lines) == [0: 4, 1: 25.5, 3: 2.25])
        #expect(TranscriptQATrim.turnLabel(4.04) == "4.0 s")
        #expect(TranscriptQATrim.turnLabel(25.5) == "26 s")
    }

    @Test func theReelTranscriptIsTheKeptWordsOnTheReelClock() {
        let words = (0..<30).map { TranscriptQATrim.Word(id: $0, text: "w\($0)", start: Double($0) * 2, end: Double($0) * 2 + 1) }
        var source = TranscriptQATrim.Transcript()
        source.words = words
        source.lines = [TranscriptQATrim.Line(id: 0, start: 0, end: 30, speaker: "Ana", words: Array(words[0..<15])),
                        TranscriptQATrim.Line(id: 1, start: 30, end: 60, speaker: "Raoni", words: Array(words[15...]))]
        // Passage 1: 40–46 (Raoni's w20–w22), passage 2: 4–8 (Ana's w2–w3).
        let reel = NanoReelTranscript.make([NanoClip(start: 40, end: 46), NanoClip(start: 4, end: 8)], source: source)
        #expect(reel.words.map(\.text) == ["w20", "w21", "w22", "w2", "w3"])
        #expect(reel.words.map(\.start) == [0, 2, 4, 6, 8])
        #expect(reel.lines.map(\.speaker) == ["Raoni", "Ana"])
        #expect(NanoReelTranscript.sections([NanoClip(start: 40, end: 46), NanoClip(start: 100, end: 101), NanoClip(start: 4, end: 8)],
                                            source: source) == [0..<1, 1..<1, 1..<2])
        #expect(reel.lineOfWord == [0, 0, 0, 1, 1])
    }

    @Test func librarySearchesNamesTagsAndFiles() async {
        var marked = Fixtures.scene(id: 1)
        marked.tags = ["b-roll", "pads"]
        let library = await NanoBRollLibrary.make(scenes: [marked, Fixtures.scene(id: 2)], videos: [Fixtures.video(id: 4)], people: [])
        #expect(library.items(.marked).map(\.sceneID) == [1])
        #expect(library.items(.scenes).count == 2 && library.items(.sources).map(\.videoID) == [4])
        #expect(await NanoBRollLibrary.search(library.items(.scenes), query: "pads").map(\.sceneID) == [1])
        var used = cut(1, 2)
        used.sceneID = 0
        used.videoID = 4
        #expect(library.item(for: used)?.videoID == 4)
    }
}
