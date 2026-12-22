import Foundation
import Testing
@testable import Clip_Builder

@Suite("Single-camera voices")
struct SingleCameraVoicesTests {
    private let host = [1.0, 0, 0], guest = [0, 1.0, 0]

    /// Two-second windows stepping by half over a range, all one voice.
    private func windows(_ range: ClosedRange<Double>, _ vector: [Double]) -> [SpeakerFeatures.Window] {
        stride(from: range.lowerBound, through: range.upperBound - 2, by: 0.5).map {
            .init(start: $0, end: $0 + 2, vector: vector)
        }
    }

    private func person(_ key: String, ranges: [ClosedRange<Double>] = [0...40]) -> VideoPersonRecord {
        var person = VideoPersonRecord(videoID: 1, personID: 1, key: key, name: key, descriptor: "", portraitAt: 1)
        person.ranges = ranges
        return person
    }

    @Test("a remembered voice names its turns; elimination names the other person")
    func recognizesAndFills() throws {
        let heard = windows(0...10, host) + windows(10...30, guest) + windows(30...40, host)
        let outcome = try #require(SingleCameraVoices.resolve(
            windows: heard, speech: [0...40], candidates: ["marcello": .init(vector: [0.95, 0.1, 0.1], windows: 50)],
            people: 2, videoID: 1))
        #expect(outcome.matches.map(\.personKey) == ["marcello"])
        #expect(outcome.voiceTrust == SpeakerTracker.blindTrust)
        #expect(outcome.turns.map(\.personKey) == ["marcello", nil, "marcello"])
        #expect(outcome.turns.first?.start == 0 && outcome.turns.last?.end == 40)
        #expect(abs(outcome.turns[1].start - 10) <= 1.5 && abs(outcome.turns[1].end - 30) <= 1.5)
        // Both people are on screen all the time: a tie for the visibility
        // rules, settled by the voice.
        let roster = [person("alice"), person("marcello")]
        let named = SpeakerClusterNaming.filling(outcome.turns, roster: roster, layout: .singleCamera)
        #expect(named.map(\.personKey) == ["marcello", "alice", "marcello"])
        // An off-camera second voice stays unnamed.
        let alone = SpeakerClusterNaming.filling(outcome.turns, roster: [person("marcello")], layout: .singleCamera)
        #expect(alone.map(\.personKey) == ["marcello", nil, "marcello"])
    }

    @Test("a stranger, or a voice as close to both speakers, changes nothing")
    func refuses() {
        let heard = windows(0...10, host) + windows(10...30, guest)
        #expect(SingleCameraVoices.resolve(windows: heard, speech: [0...30],
                                           candidates: ["x": .init(vector: [0, 0, 1], windows: 50)], people: 2, videoID: 1) == nil)
        #expect(SingleCameraVoices.resolve(windows: heard, speech: [0...30],
                                           candidates: ["x": .init(vector: [1, 1, 0], windows: 50)], people: 2, videoID: 1) == nil)
        #expect(SingleCameraVoices.resolve(windows: [], speech: [0...30],
                                           candidates: ["x": .init(vector: host, windows: 50)], people: 2, videoID: 1) == nil)
    }

    @Test("only people on the video are candidates")
    func candidates() {
        let voices: [String: VoiceProfiles.Voice] = ["marcello": .init(vector: host, windows: 9), "thiago": .init(vector: guest, windows: 9)]
        #expect(SingleCameraVoices.candidates(roster: [person("marcello"), person("alice")], voices: voices).keys.sorted() == ["marcello"])
        #expect(SingleCameraVoices.candidates(roster: [], voices: voices).isEmpty)
    }

    @Test("speech joins the turns of both voices, and a reply too short for a window keeps a turn")
    func shortSpeech() throws {
        let turns = [SpeakerTurn(videoID: 1, start: 0, end: 5, cluster: 0, confidence: 1),
                     SpeakerTurn(videoID: 1, start: 5.5, end: 10, cluster: 1, confidence: 1),
                     SpeakerTurn(videoID: 1, start: 14, end: 14.6, cluster: 0, confidence: 1)]
        let speech = SingleCameraVoices.speech(turns)
        #expect(speech == [0...10, 14...14.6])
        let outcome = try #require(SingleCameraVoices.resolve(
            windows: windows(0...10, host), speech: speech, candidates: ["marcello": .init(vector: host, windows: 9)],
            people: 1, videoID: 1))
        #expect(outcome.turns.map(\.start) == [0, 14] && outcome.turns.map(\.end) == [10, 14.6])
        #expect(outcome.turns.last?.confidence == 0)
    }

    @Test("a new transcript is mapped unless its voices already have names")
    func whenToMap() {
        func summary(_ named: Int, _ keys: Set<String>) -> SpeakerClusterNaming.Summary {
            .init(clusters: 2, namedClusters: named, namedKeys: keys, rosterKeys: ["a", "b"], layout: .singleCamera)
        }
        #expect(SpeakerClusterNaming.transcriptNeedsMap(remade: false, summary: nil))
        #expect(SpeakerClusterNaming.transcriptNeedsMap(remade: false, summary: summary(0, [])))
        #expect(SpeakerClusterNaming.transcriptNeedsMap(remade: false, summary: summary(2, ["a"])))
        #expect(!SpeakerClusterNaming.transcriptNeedsMap(remade: false, summary: summary(2, ["a", "b"])))
        #expect(SpeakerClusterNaming.transcriptNeedsMap(remade: true, summary: summary(2, ["a", "b"])))
    }

    @Test("the People pass runs once: never over a roster, nor after a pass that found nobody")
    func whenToFindPeople() {
        #expect(SpeakerClusterNaming.needsPeople(rosterCount: 0, peopleDetectedAt: nil))
        #expect(!SpeakerClusterNaming.needsPeople(rosterCount: 2, peopleDetectedAt: nil))
        #expect(!SpeakerClusterNaming.needsPeople(rosterCount: 0, peopleDetectedAt: "2026-12-21 10:00:00"))
    }
}
