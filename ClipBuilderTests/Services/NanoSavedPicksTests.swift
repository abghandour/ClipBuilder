import Foundation
import Testing
@testable import Clip_Builder

/// Passages kept per mood: when they answer in place of the AI.
@Suite("Nano saved picks")
struct NanoSavedPicksTests {
    private func picks(_ mood: NanoMood = .funny, target: Double = 45, transcript: String = "t1",
                       _ ranges: [ClosedRange<Double>]) -> NanoSavedPicks {
        NanoSavedPicks(mood: mood, target: target, transcript: transcript,
                       passages: ranges.map { .init(start: $0.lowerBound, end: $0.upperBound) })
    }

    private func row(_ id: Int64, _ text: String, key: String, created: String, translation: Bool = false) -> TranscriptRow {
        var row = TranscriptRow(id: id, videoID: 1, language: "en", isTranslation: translation, startTime: Double(id), endTime: Double(id) + 1,
                                text: text, originalText: nil, wordsJSON: nil, provider: nil, model: nil)
        row.transcriptionKey = key
        row.transcriptionCreatedAt = created
        return row
    }

    @Test func correctingAWordKeepsThePicksAndTranscribingAgainDoesNot() {
        let first = NanoPickRules.transcriptID([row(1, "helo", key: "a", created: "1"), row(2, "there", key: "a", created: "1")])
        #expect(first != nil)
        #expect(first == NanoPickRules.transcriptID([row(1, "hello", key: "a", created: "1"), row(2, "there", key: "a", created: "1"),
                                                     row(3, "olá", key: "a", created: "9", translation: true)]))
        #expect(first != NanoPickRules.transcriptID([row(1, "hello", key: "a", created: "2")]))
        #expect(first != NanoPickRules.transcriptID([row(1, "hello", key: "b", created: "1")]))
        #expect(NanoPickRules.transcriptID([row(1, "olá", key: "a", created: "1", translation: true)]) == nil)
    }

    @Test func picksServeLengthsCloseToTheirsAndTheClosestWins() {
        let all = [picks(target: 45, [0...40]), picks(target: 60, [100...155]), picks(.emotional, target: 45, [200...240])]
        func saved(_ target: Double, transcript: String = "t1") -> Double? {
            NanoPickRules.saved(all, mood: .funny, transcript: transcript, target: target)?.target
        }
        #expect(saved(45) == 45 && saved(50) == 45 && saved(58) == 60 && saved(35) == 45)
        #expect(saved(30) == nil && saved(120) == nil && saved(45, transcript: "t2") == nil)
        #expect(NanoPickRules.saved(all, mood: .uplifting, transcript: "t1", target: 45) == nil)
    }

    @Test func suggestAgainGoesRoundWhatWasFound() {
        let saved = picks(target: 30, [0...10, 100...110, 200...210, 300...310, 400...410, 500...510])
        let first = NanoPickRules.best(saved, target: 30)
        #expect(first == [0...10, 100...110, 200...210])
        let second = NanoPickRules.again(saved, target: 30, inReel: first ?? [], shown: first ?? [])
        #expect(second?.ranges == [300...310, 400...410, 500...510] && second?.shown.count == 6)
        // All shown: from the best again, and round once more.
        let third = NanoPickRules.again(saved, target: 30, inReel: second?.ranges ?? [], shown: second?.shown ?? [])
        #expect(third?.ranges == first && third?.shown == first)
        let fourth = NanoPickRules.again(saved, target: 30, inReel: third?.ranges ?? [], shown: third?.shown ?? [])
        #expect(fourth?.ranges == second?.ranges)
    }

    @Test func aShortRestIsFilledFromTheBestAgain() {
        let saved = picks(target: 30, [0...15, 100...115, 200...210])
        let next = NanoPickRules.again(saved, target: 30, inReel: [100...115], shown: [0...15, 100...115])
        #expect(next?.ranges == [0...15, 200...210] && next?.shown == [0...15, 100...115, 200...210])
        // Everything found is in the reel: nothing to swap in.
        #expect(NanoPickRules.again(saved, target: 30, inReel: saved.ranges, shown: []) == nil)
        #expect(NanoPickRules.others(saved, inReel: [105...108]) == [0...15, 200...210])
        #expect(NanoPickRules.best(picks(.funny, []), target: 45) == nil)
        #expect(NanoPickRules.best(picks(.funny, [5...9]), target: 45) == [5...9])
    }

    @Test func passagesThatOnlyTouchAreTwo() {
        let saved = picks(.funny, target: 12, [0...12.4, 12.4...25.8])
        #expect(NanoPickRules.others(saved, inReel: [0...12.4]) == [12.4...25.8])
        #expect(NanoPickRules.again(saved, target: 12, inReel: [0...12.4], shown: [0...12.4])?.ranges == [12.4...25.8])
        #expect(NanoPickRules.merged(picks(.funny, [0...12.4]), with: [.init(start: 12.4, end: 25.8)]).passages.count == 2)
    }

    @Test func touchingPassagesFillAReelTogether() {
        #expect(NanoPickRules.best(picks(.funny, target: 30, [0...12.4, 12.4...25.8]), target: 30) == [0...12.4, 12.4...25.8])
    }

    @Test func everyPassageGetsItsTurnBeforeTheRoundStartsOver() {
        // A real answer for a 12 s reel: the last two never fit beside another.
        let saved = picks(.emotional, target: 12, [112.7...119.5, 127.5...140.4, 167.8...174.2, 146.7...152.2, 397.2...409.2, 1652.6...1677.2])
        let best = NanoPickRules.best(saved, target: 12) ?? []
        var reel = best, shown = best, seen = Set(best), presses = 0
        while presses < 10 {
            guard let next = NanoPickRules.again(saved, target: 12, inReel: reel, shown: shown) else { break }
            presses += 1
            #expect(next.ranges.allSatisfy { !reel.contains($0) }, "never what the reel holds")
            if next.shown == next.ranges { break }
            (reel, shown) = next
            seen.formUnion(next.ranges)
        }
        #expect(seen == Set(saved.ranges) && presses == 5)
    }

    @Test func aPassageFarOverTheLengthWaitsBehindThoseThatFit() {
        #expect(NanoPickRules.best(picks(.funny, [0...60, 100...130]), target: 34) == [100...130])
        // A little over is the AI's best still.
        #expect(NanoPickRules.best(picks(.funny, [0...60, 100...140]), target: 45) == [0...60])
    }

    @Test func everyMoodIsReadFromOneAnswer() async {
        let reply = #"{"strongest": [{"start": 5, "end": 9, "quote": "a"}], "funny": [], "emotional": [{"start": 90, "end": 80, "quote": "bad"}]}"#
        let found = SoundbiteFinder.parseMoods(reply, duration: 100)
        #expect(found[.strongest]?.map(\.start) == [5] && found[.funny] == [] && found[.emotional] == [])
        #expect(found[.uplifting] == nil, "left out is not the same as none")
        #expect(SoundbiteFinder.parseMoods("sorry", duration: 100).isEmpty)
        let prompt = await SoundbiteFinder.allMoodsPrompt(video: Fixtures.video(), transcript: [row(1, "We trained.", key: "a", created: "1")], target: 45).prompt
        for mood in NanoMood.allCases {
            #expect(prompt.contains("\"\(mood.rawValue)\":") && prompt.contains("- \(mood.rawValue):"))
        }
        #expect(prompt.contains("We trained.") && prompt.contains("about 45 seconds"))
        #expect(AICatalog.unsetModel(task: AITask.moodPassages.rawValue, provider: "claude") == "claude-sonnet-5-5")
    }

    @Test func savedPicksAreAddedToAndDroppedWithTheirTranscript() async throws {
        let temp = try await TempDatabase()
        let video = try await temp.seedVideo()
        let database = temp.database
        // One answer naming a passage twice keeps it once.
        try await database.addNanoPicks(videoID: video, transcript: "t1", [picks(.funny, [0...10, 0...10]), picks(.uplifting, [])])
        // About the same length: added to, repeats left out.
        var all = try await database.addNanoPicks(videoID: video, transcript: "t1", [picks(target: 50, [5...12, 30...40])]).picks
        #expect(all.count == 2)
        #expect(all.first { $0.mood == .funny }?.ranges == [0...10, 30...40])
        #expect(all.first { $0.mood == .uplifting }?.passages.isEmpty == true)
        // Another length is kept beside it.
        all = try await database.addNanoPicks(videoID: video, transcript: "t1", [picks(target: 90, [0...80])]).picks
        #expect(all.filter { $0.mood == .funny }.map(\.target) == [45, 90])
        #expect(try await database.nanoPicks(videoID: video) == all)
        all = try await database.addNanoPicks(videoID: video, transcript: "t2", [picks(transcript: "t2", [1...2])]).picks
        #expect(all == [picks(transcript: "t2", [1...2])])
        try await database.deleteVideos([video])
        #expect(try await database.nanoPicks(videoID: video).isEmpty)
    }
}
