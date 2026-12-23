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

    @Test("commentary: every voice is off camera, known ones are named and the rest stay unnamed")
    func commentary() throws {
        let heard = windows(0...10, host) + windows(10...30, guest)
        let outcome = try #require(SingleCameraVoices.resolve(
            windows: heard, speech: [0...30], candidates: [:], library: ["joe": .init(vector: [0.95, 0.1, 0.1], windows: 50)],
            people: 0, commentary: true, videoID: 1))
        #expect(outcome.turns.map(\.personKey) == ["joe", nil])
        #expect(outcome.turns.allSatisfy { $0.resolvedSide == .offCamera })
        #expect(outcome.matches.map(\.offCamera) == [true])
        #expect(outcome.windows.count == 2)
        // The fighters on screen are never credited with the talking.
        let fighters = [person("alice"), person("bob")]
        #expect(SpeakerClusterNaming.filling(outcome.turns, roster: fighters, layout: .singleCamera).map(\.personKey) == ["joe", nil])
        // Nobody known: still told apart.
        let strangers = try #require(SingleCameraVoices.resolve(
            windows: heard, speech: [0...30], candidates: [:], people: 0, commentary: true, videoID: 1))
        #expect(strangers.turns.map(\.personKey) == [nil, nil] && Set(strangers.turns.map(\.cluster)).count == 2)
    }

    @Test("someone nobody saw needs a close voice, clearly ahead of the next person")
    func offCameraMatches() {
        func keys(_ voices: [String: [Double]], taken: Set<Int> = [], excluding: Set<String> = []) -> [String] {
            SingleCameraVoices.offCameraMatches(centroids: [host, guest], taken: taken,
                                                voices: voices.mapValues { .init(vector: $0, windows: 50) }, excluding: excluding).map(\.personKey)
        }
        #expect(keys(["joe": host]) == ["joe"])
        #expect(keys(["joe": [0.5, 0, 0.87]]).isEmpty, "0.5 is enough for someone on screen, not for someone unseen")
        #expect(keys(["joe": [1, 0, 0], "jon": [0.99, 0, 0.14]]).isEmpty, "two people sound alike")
        #expect(keys(["joe": host], taken: [0]).isEmpty)
        #expect(keys(["joe": host], excluding: ["joe"]).isEmpty)
        #expect(keys(["joe": [0.75, 0.66, 0]]) == ["joe", "joe"], "one person heard as two voices keeps both")
    }

    @Test("the voices offered for naming: unnamed ones first, then those heard off camera")
    func unseenVoices() {
        func turn(_ start: Double, _ end: Double, _ cluster: Int, _ key: String?, off: Bool = true) -> SpeakerTurn {
            var turn = SpeakerTurn(videoID: 1, start: start, end: end, cluster: cluster, confidence: 1)
            turn.personKey = key
            turn.resolvedSide = off ? .offCamera : .unknown
            if off, key != nil { turn.personName = "Joe" }
            return turn
        }
        let voices = UnseenVoices.list(turns: [turn(0, 20, 0, "joe"), turn(20, 24, 1, nil), turn(24, 25, 2, nil),
                                               turn(30, 40, 3, "alice", off: false), turn(40, 45, 1, nil)],
                                       roster: [person("alice")])
        #expect(voices.map(\.label) == ["Speaker 2", "Joe"])
        #expect(voices.first?.seconds == 9 && voices.first?.sample == 40...45)
        #expect(voices.last?.sample == 0...8)
    }

    @Test("the only voice of a video whose one person is on screen is learned; two voices, or a face seen briefly, are not")
    func aloneIsLearned() throws {
        let monologue = windows(0...30, host)
        let lone = try #require(SingleCameraVoices.loneVoice(monologue))
        #expect(lone.count == monologue.count)
        #expect(SingleCameraVoices.loneVoice(windows(0...10, host) + windows(10...30, guest)) == nil)
        var turn = SpeakerTurn(videoID: 1, start: 0, end: 30, cluster: 3, confidence: 1)
        turn.personKey = "alice"
        var resolution = PodcastAnalysisService.Resolution(turns: [turn], audioTrust: 0)
        resolution.clusterWindows = [0: lone]
        var alice = person("alice")
        alice.ranges = [0...20]
        func learned(_ duration: Double) -> [String] {
            PodcastAnalysisService.sureSingleCameraVoices(resolution: resolution, turns: [turn], roster: [alice], duration: duration).map(\.key)
        }
        #expect(learned(30) == ["alice"])
        #expect(learned(100).isEmpty)
        // Recognized, but not closely: still their only voice.
        resolution.matches = [.init(cluster: 0, personKey: "alice", cosine: 0.5)]
        #expect(learned(30) == ["alice"])
        // Overlapping sightings count once.
        alice.ranges = [0...10, 0...10]
        #expect(learned(30).isEmpty)
    }

    @Test("one person heard as two voices is learned once, from both")
    func splitVoice() {
        var resolution = PodcastAnalysisService.Resolution(turns: [], audioTrust: 1)
        resolution.clusterWindows = [0: windows(0...10, host), 1: windows(10...30, guest)]
        resolution.matches = [0, 1].map { .init(cluster: $0, personKey: "joe", cosine: 0.9, offCamera: true) }
        var turn = SpeakerTurn(videoID: 1, start: 0, end: 30, cluster: 0, confidence: 1)
        turn.resolvedSide = .offCamera
        let sure = PodcastAnalysisService.sureSingleCameraVoices(resolution: resolution, turns: [turn], roster: [], duration: 30)
        #expect(sure.count == 1 && sure.first?.windows.count == resolution.clusterWindows.values.reduce(0) { $0 + $1.count })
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
