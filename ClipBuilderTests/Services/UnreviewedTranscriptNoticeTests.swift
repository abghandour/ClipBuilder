import Foundation
import Testing
@testable import Clip_Builder

struct UnreviewedTranscriptNoticeTests {
    private let english = TranscriptReview.Language(code: "en-US", isTranslation: false)
    private let spanish = TranscriptReview.Language(code: "es", isTranslation: true)

    @Test func countsTheSpokenLanguageOnlyWhenItReachesTheOutput() {
        let states: [TranscriptReview.Language: TranscriptReview.State] = [english: .notReviewed]
        #expect(UnreviewedTranscriptNotice.lines(states: states, captions: false, dubLanguages: []).isEmpty)
        let lines = UnreviewedTranscriptNotice.lines(states: states, captions: true, dubLanguages: [])
        #expect(lines == [.init(code: "en-US", isOriginal: true, state: .notReviewed)])
        #expect(UnreviewedTranscriptNotice.shouldWarn(lines, enabled: true))
        #expect(!UnreviewedTranscriptNotice.shouldWarn(lines, enabled: false))
    }

    @Test func dubLanguagesResolveToTheirTranslation() {
        let states: [TranscriptReview.Language: TranscriptReview.State] = [english: .reviewed, spanish: .changedSinceReview]
        let lines = UnreviewedTranscriptNotice.lines(states: states, captions: false, dubLanguages: ["es", "ar", "en"])
        // English dubbed into English needs no translation and is listed once.
        #expect(lines.map(\.code) == ["en-US", "es", "ar"])
        #expect(lines.map(\.state) == [.reviewed, .changedSinceReview, .missing])
        #expect(UnreviewedTranscriptNotice.stateText(lines[2]) == "not translated yet")
        #expect(UnreviewedTranscriptNotice.focusLanguages(lines) == ["es", "ar"])
        #expect(UnreviewedTranscriptNotice.summary(lines).contains(" · "))
    }

    @Test func everythingReviewedDoesNotWarn() {
        let states: [TranscriptReview.Language: TranscriptReview.State] = [english: .reviewed]
        let lines = UnreviewedTranscriptNotice.lines(states: states, captions: true, dubLanguages: [])
        #expect(!UnreviewedTranscriptNotice.shouldWarn(lines, enabled: true))
    }

    @Test func noTranscriptIsMissing() {
        let lines = UnreviewedTranscriptNotice.lines(states: [:], captions: true, dubLanguages: [])
        #expect(lines == [.init(code: "", isOriginal: true, state: .missing)])
        #expect(UnreviewedTranscriptNotice.stateText(lines[0]) == "not transcribed yet")
        #expect(UnreviewedTranscriptNotice.focusLanguages(lines).isEmpty)
    }

    // MARK: Several videos

    private func entry(_ id: Int64, _ name: String, _ lines: [UnreviewedTranscriptNotice.Line]) -> UnreviewedTranscriptNotice.Entry {
        .init(videoID: id, name: name, lines: lines)
    }

    @Test func oneVideoListsEachLanguage() {
        let lines: [UnreviewedTranscriptNotice.Line] = [.init(code: "en-US", isOriginal: true, state: .reviewed),
                                                       .init(code: "es", isOriginal: false, state: .notReviewed)]
        let summary = UnreviewedTranscriptNotice.summary([entry(1, "a.mov", lines)])
        #expect(summary.hasPrefix("a.mov: "))
        #expect(summary.contains("not reviewed"))
    }

    @Test func severalVideosGroupByLanguageAndCapNames() {
        let entries = (1...7).map { id in
            entry(Int64(id), "v\(id).mov", [.init(code: "en-US", isOriginal: true, state: .reviewed),
                                            .init(code: "es", isOriginal: false, state: id == 7 ? .reviewed : .missing)])
        }
        let summary = UnreviewedTranscriptNotice.summary(entries)
        let lines = summary.split(separator: "\n")
        // Every original is reviewed, so only the Spanish group is listed.
        #expect(lines.count == 1)
        #expect(lines[0].contains("v1.mov (not translated yet)"))
        #expect(lines[0].contains("v5.mov"))
        #expect(!lines[0].contains("v6.mov"))
        #expect(lines[0].hasSuffix("and 1 more"))
        #expect(UnreviewedTranscriptNotice.shouldWarn(entries, enabled: true))
        #expect(!UnreviewedTranscriptNotice.shouldWarn(entries, enabled: false))
    }

    @Test func originalsInDifferentLanguagesShareOneGroup() {
        let entries = [entry(1, "a.mov", [.init(code: "en-US", isOriginal: true, state: .notReviewed)]),
                       entry(2, "b.mov", [.init(code: "pt-BR", isOriginal: true, state: .changedSinceReview)])]
        let summary = UnreviewedTranscriptNotice.summary(entries)
        #expect(summary.split(separator: "\n").count == 1)
        #expect(summary.hasPrefix("Original: a.mov (not reviewed), b.mov (changed since review)"))
    }

    @Test func reviewOpensOnTheFirstVideoWithSomethingOpen() {
        let entries = [entry(1, "a.mov", [.init(code: "en-US", isOriginal: true, state: .reviewed)]),
                       entry(2, "b.mov", [.init(code: "en-US", isOriginal: true, state: .reviewed),
                                          .init(code: "ar", isOriginal: false, state: .missing)])]
        let first = UnreviewedTranscriptNotice.firstUnreviewed(entries)
        #expect(first?.videoID == 2)
        #expect(first.map { UnreviewedTranscriptNotice.focusLanguages($0.lines) } == ["ar"])
        #expect(UnreviewedTranscriptNotice.firstUnreviewed([entries[0]]) == nil)
    }
}
