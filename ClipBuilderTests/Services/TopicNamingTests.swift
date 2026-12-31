import Foundation
import Testing
@testable import Clip_Builder

@Suite("Topic naming")
struct TopicNamingTests {
    private let speech = "Dormir não é problema comigo. Na sexta-feira, na minha última luta, eu dormi doze horas."

    private func topic(_ start: Double, _ end: Double, title: String? = nil, summary: String? = nil) -> TopicRange {
        let summary = summary ?? speech
        return TopicRange(id: Int64(start), videoID: 1, title: title ?? TopicSegmenter.keywordTitle(summary) ?? "Topic 1",
                          startTime: start, endTime: end, summary: summary, speakerKeys: [])
    }

    @Test func theSegmentersOwnTitleIsNoName() {
        let feature = TranscriptFeatureSegment(id: 0, videoID: 1, startTime: 0, endTime: 9, text: speech,
                                               speakerKey: "a", energy: 0.5, kind: .speech)
        let found = TopicSegmenter.segment([feature], videoID: 1)
        #expect(found.count == 1 && found.allSatisfy(TopicNaming.isUnnamed))
        #expect(TopicNaming.isUnnamed(topic(0, 9, title: "Topic 12", summary: "Eu.")))
        #expect(!TopicNaming.isUnnamed(topic(0, 9, title: "Sleeping before a fight")))
    }

    @Test func titlesAreReadByNumberAndCleaned() throws {
        let reply = #"{"titles":[{"n":1,"title":"\"First UFC fight.\""},{"n":3,"title":" "},{"n":9,"title":"Nowhere"},{"n":2,"title":"Weight  cut"}]}"#
        #expect(try TopicNaming.parse(reply, count: 3) == [0: "First UFC fight", 1: "Weight cut"])
        #expect(throws: AIError.self) { try TopicNaming.parse("no", count: 3) }
    }

    @Test func foundAgainKeepsNamesOfTheSameStretch() {
        let old = [topic(0, 60, title: "Sleep"), topic(60, 120)]
        let new = TopicNaming.keepingNames([topic(0.4, 60.2), topic(60, 120), topic(130, 200)], from: old)
        #expect(new[0].title == "Sleep")
        #expect(new.dropFirst().allSatisfy(TopicNaming.isUnnamed))
    }

    @Test func menuListsARepeatedSubjectOnceAndQuotesTheUnnamed() {
        let menu = TopicNaming.menu([topic(0, 60, title: "Sleep"), topic(60, 90, title: "sleep"), topic(90, 120), topic(120, 150, title: "Sleep")])
        #expect(menu.map(\.title) == ["Sleep", "Dormir não é problema comigo. Na sexta-feira,…", "Sleep"])
        #expect(menu.map(\.topic.startTime) == [0, 90, 120])
    }

    @Test func namesAreSavedAndSurviveFindingTopicsAgain() async throws {
        let temp = try await TempDatabase()
        let video = try await temp.seedVideo()
        try await temp.database.replaceTopicRanges(videoID: video, transcriptionKey: nil, topics: [topic(0, 60), topic(60, 120)])
        let stored = try await temp.database.fetchTopicRanges(videoID: video)
        #expect(try await temp.database.nameTopics([(stored[0], "Sleep")]) == 1)
        // A topic replaced meanwhile is left alone.
        #expect(try await temp.database.nameTopics([(stored[0], "Late")]) == 0)
        try await temp.database.replaceTopicRanges(videoID: video, transcriptionKey: nil, topics: [topic(0, 60), topic(60, 118)])
        let again = try await temp.database.fetchTopicRanges(videoID: video)
        #expect(again.first?.title == "Sleep" && TopicNaming.isUnnamed(again[1]))
    }
}
