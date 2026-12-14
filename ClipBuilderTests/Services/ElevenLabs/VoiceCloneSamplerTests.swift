import Foundation
import Testing
@testable import Clip_Builder

struct VoiceCloneSamplerTests {
    private func turn(_ start: Double, _ end: Double, video: Int64 = 1,
                      person: String? = "alice", confidence: Double = 0.9) -> SpeakerTurn {
        SpeakerTurn(videoID: video, start: start, end: end, cluster: person == "alice" ? 0 : 1,
                    confidence: confidence, personKey: person)
    }

    private func row(_ start: Double, _ end: Double, speaker: String? = nil) -> TranscriptRow {
        TranscriptRow(id: 0, videoID: 1, language: "pt", isTranslation: false,
                      startTime: start, endTime: end, text: "Clean speech", originalText: nil,
                      wordsJSON: nil, provider: nil, model: nil, speakerKey: speaker)
    }

    private func select(_ turns: [SpeakerTurn], rows: [TranscriptRow] = [],
                        preferred: Int64? = nil) -> VoiceCloneSampler.Selection {
        VoiceCloneSampler.select(personKey: "alice", name: "Alice", turns: turns, transcripts: rows, preferredVideoID: preferred)
    }

    @Test func excludesOtherSpeakersAndTheirSafetyMargins() {
        let result = select([turn(0, 20), turn(6, 9, person: "bob"), turn(14, 16, person: nil)])
        #expect(result.ranges == [.init(videoID: 1, start: 0, end: 5.7), .init(videoID: 1, start: 9.3, end: 13.7),
                                  .init(videoID: 1, start: 16.3, end: 20)])
    }

    @Test func aTranscriptLineSpanningTwoSpeakersDoesNotDiscardTheirSpeech() {
        let result = select([turn(0, 40), turn(41, 50, person: "bob")], rows: [row(0, 50)])
        #expect(result.ranges == [.init(videoID: 1, start: 0, end: 40)])
    }

    @Test func fillsTwoMinutesFromAcrossTheWholeVideo() {
        let turns = stride(from: 0.0, to: 1000, by: 100).map { turn($0, $0 + 20) }
        let result = select(turns)
        #expect(result.seconds == 120)
        #expect(result.ranges.count == 6)
        #expect(select([turn(0, 180)]).ranges == [.init(videoID: 1, start: 0, end: 120)])
    }

    @Test func oneVideoIsUsedUpBeforeTheNext() {
        let turns = [turn(0, 50, video: 1), turn(0, 100, video: 2)]
        // A minute or more from one video: no second room.
        #expect(select(turns).ranges.map(\.videoID) == [2])
        #expect(select(turns).ranges.map(\.duration) == [100])
        // Less than that: the next video tops it up.
        #expect(select(turns, preferred: 1).ranges.map(\.duration) == [50, 70])
    }

    @Test func aVideoWithOnlyLinesSetByHandCounts() {
        let rows = [TranscriptRow(id: 0, videoID: 3, language: "pt", isTranslation: false, startTime: 0, endTime: 30,
                                  text: "Mine", originalText: nil, wordsJSON: nil, provider: nil, model: nil, speakerKey: "alice")]
        #expect(select([], rows: rows).ranges == [.init(videoID: 3, start: 0, end: 30)])
    }

    @Test func candidatesListEveryStretchWithWhyAndTheDefaultPick() {
        let turns = [turn(0, 20, confidence: 0.8), turn(18, 30, person: "bob"), turn(40, 44, confidence: 0.5),
                     turn(0, 15, video: 2)]
        let rows = [row(50, 62, speaker: "alice")]
        let found = VoiceCloneSampler.candidates(personKey: "alice", name: "Alice", turns: turns, transcripts: rows)
        #expect(found.videos.map(\.videoID) == [1, 2])
        let clips = found.videos[0].clips
        #expect(clips.map(\.basis) == [.setByHand, .sure, .unsure])
        #expect(clips[0].confidence == 1 && clips[0].text == "Clean speech")
        // Bob's turn cut the sure stretch at 17.7: its edge was trimmed.
        #expect(abs(clips[1].end - 17.7) < 1e-9 && clips[1].trimmed)
        #expect(clips[2].trimmed == false && clips[2].picked == 0)
        #expect(abs(found.selection.seconds - 44.7) < 1e-9)
        #expect(found.videos[1].pickedSeconds == 15)
    }

    @Test func aSureAndAnUnsureTurnTouchingAreNotTrimmed() {
        let found = VoiceCloneSampler.candidates(personKey: "alice", name: "Alice",
                                                 turns: [turn(0, 15, confidence: 0.85), turn(15, 30, confidence: 0.5)], transcripts: [])
        #expect(found.videos[0].clips.map(\.trimmed) == [false, false])
    }

    @Test func theUsersPicksAreCutToTwoMinutesAndNeedTenSeconds() {
        let clips = [VoiceCloneSampler.Clip(videoID: 1, start: 0, end: 90, basis: .sure, confidence: 0.9, trimmed: false,
                                            text: "", picked: 90),
                     VoiceCloneSampler.Clip(videoID: 2, start: 10, end: 60, basis: .sure, confidence: 0.9, trimmed: false,
                                            text: "", picked: 0)]
        let picked = VoiceCloneSampler.selection(from: clips, name: "Alice")
        #expect(picked.ranges == [.init(videoID: 1, start: 0, end: 90), .init(videoID: 2, start: 10, end: 40)])
        #expect(VoiceCloneSampler.selection(from: [], name: "Alice").reason == "Only 0 s of Alice picked; pick at least 10 s.")
    }

    @Test func aTypedCloneNameWinsOverThePersonsName() {
        #expect(AppStore.cloneName("  Marcello · podcast ", person: "Marcello Spinelli") == "Marcello · podcast")
        #expect(AppStore.cloneName(" ", person: "Marcello Spinelli") == "Marcello Spinelli")
        #expect(AppStore.cloneName(nil, person: "Marcello Spinelli") == "Marcello Spinelli")
    }

    @Test func shortAnswersOnlyTopUp() {
        let result = select([turn(0, 110), turn(200, 202), turn(300, 301)])
        #expect(result.ranges.map(\.duration) == [110, 2])
    }

    @Test func unsureTurnsAreUsedOnlyWhenLittleElseIsThere() {
        #expect(select([turn(0, 40), turn(50, 90, confidence: 0.5)]).seconds == 40)
        #expect(select([turn(0, 12), turn(50, 90, confidence: 0.5)]).seconds == 52)
    }

    @Test func theUsersSpeakerCorrectionsWin() {
        #expect(select([turn(0, 40)], rows: [row(10, 20, speaker: "bob")]).seconds == 30)
        #expect(select([turn(0, 40, person: "bob"), turn(60, 80)], rows: [row(10, 20, speaker: "alice")]).seconds == 30)
    }

    @Test func duplicateTurnsCountOnce() {
        #expect(select([turn(0, 18), turn(0, 18), turn(10, 20)]).seconds == 20)
    }

    @Test func explainsTooLittleUsingThePersonAndSeconds() {
        #expect(select([turn(0, 9)]).reason == "Only 9 s of Alice alone; analyze more of their footage or pick a voice.")
        #expect(select([]).reason?.contains("0 s of Alice") == true)
        #expect(select([turn(0, 10)]).reason == nil)
    }

    @Test func aClonesSourceSaysHowMuchFromWhere() {
        #expect(ClonedVoiceSource(videos: ["Interview.mov"], seconds: 108).summary == "1m 48s from Interview.mov")
        #expect(ClonedVoiceSource(videos: ["A.mov", "B.mov"], seconds: 45).summary == "45 s from A.mov +1 more")
        #expect(ClonedVoiceSource(videos: nil, seconds: 120).summary == "2m of speech")
        #expect(ClonedVoiceSource().summary == nil)
    }
}
