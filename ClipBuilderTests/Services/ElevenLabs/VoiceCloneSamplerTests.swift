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
        #expect(select(turns).ranges.map(\.videoID) == [2, 1])
        #expect(select(turns).ranges.map(\.duration) == [100, 20])
        #expect(select(turns, preferred: 1).ranges.map(\.duration) == [50, 70])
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
}
