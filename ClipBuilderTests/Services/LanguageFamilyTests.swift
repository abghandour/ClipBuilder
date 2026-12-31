import Foundation
import Testing
@testable import Clip_Builder

@Suite("One version per language")
struct LanguageFamilyTests {
    private func row(_ id: Int64, _ start: Double, _ end: Double, _ language: String, _ text: String,
                     edited: Bool = false, translation: Bool = true) -> TranscriptRow {
        TranscriptRow(id: id, videoID: 1, language: language, isTranslation: translation, startTime: start, endTime: end,
                      text: text, originalText: edited ? "machine" : nil, wordsJSON: nil, provider: "apple", model: nil)
    }

    @Test func sameLanguageInAnyRegion() {
        #expect(LanguageFamily.same("en", "en_US") && LanguageFamily.same("PT-br", "pt"))
        #expect(!LanguageFamily.same("en", "pt") && !LanguageFamily.same("", ""))
        #expect(LanguageFamily.onePerLanguage(["es-MX", "en", "es-ES", "en-GB", "en-US", ""]) == ["es-ES", "en-US"])
        #expect(LanguageFamily.onePerLanguage(["es-ES", "es-MX"], keeping: ["es_MX"]) == ["es-MX"], "what is selected stays selected")
        #expect(LanguageTarget.cleaned(["en", "en-US", "pt_BR", "pt"]) == ["en", "pt-BR"])
    }

    @Test func namesAndMenusHaveNoRegions() {
        #expect(DubLanguageChoices.name("pt-BR") == DubLanguageChoices.name("pt"))
        let choices = VideoLanguage.choices(including: "pt-PT", project: ["es-MX"])
        #expect(choices.contains("pt-PT") && !choices.contains("pt-BR"))
        #expect(Set(choices.map(LanguageFamily.base)).count == choices.count)
        let dubs = DubLanguageChoices.languages(voices: [], selected: "en-GB", engine: .elevenLabs)
        #expect(dubs.contains("en-GB") && !dubs.contains("en-US") && !dubs.contains("en"))
        #expect(Set(dubs.map(LanguageFamily.base)).count == dubs.count)
    }

    @Test("EN and EN-US become one: a corrected line wins, then the dub's, and nothing shows twice")
    func merging() {
        let rows = [row(1, 0, 10, "pt", "olá", translation: false),
                    row(2, 0, 2, "en", "same"), row(3, 2, 4, "en", "typed", edited: true), row(4, 4, 6, "en", "only here"),
                    row(5, 0, 2, "en-US", "same, dub"), row(6, 2, 4, "en-US", "machine"), row(7, 6, 8, "en-US", "only dub"),
                    row(8, 6, 7.5, "en", "older cut"), row(9, 0, 2, "fr", "bonjour")]
        let merged = LanguageFamily.merged(rows)
        #expect(merged.map(\.id) == [1, 3, 4, 5, 7, 9])
        #expect(TranscriptTranslationRows.languages(merged).map(\.code) == ["pt", "en-US", "fr"])
        #expect(LanguageFamily.merged([rows[1], rows[8]]) == [rows[1], rows[8]])
        // A dub finds them under the code its paid voices are filed under.
        #expect([rows[1]].translations(into: "en-US").map(\.language) == ["en-US"])
    }

    @Test("Two people talking at once keep both their lines")
    func overlappingLines() {
        let rows = [row(1, 10, 14, "pt", "a", translation: false), row(2, 12, 13, "pt", "b", translation: false),
                    row(3, 10, 14, "en", "typed", edited: true), row(4, 12, 13, "en-US", "b")]
        #expect(LanguageFamily.merged(rows).map(\.id) == [1, 2, 3, 4])
    }

    @Test func aVoiceOfAnotherRegionIsUsedWhenThereIsNoOther() {
        func voice(_ id: String, _ language: String) -> DubSynthesizer.Voice { .init(identifier: id, language: language, name: id, quality: 1) }
        let british = voice("gb", "en-GB"), american = voice("us", "en-US"), portuguese = voice("pt", "pt-PT")
        #expect(DubLanguageChoices.speaking("en-US", in: [british, portuguese]) == [british])
        #expect(DubLanguageChoices.speaking("en-US", in: [british, american]) == [american])
        #expect(WizardDubLanguagesStorage.resolved(json: #"["pt","es-ES"]"#, single: "pt-BR").count == 2)
    }

    @Test("A dub adds to the translation that is there, and a review under either code counts")
    func storing() async throws {
        let temp = try await TempDatabase()
        let database = temp.database
        let video = try await temp.seedVideo()
        func segment(_ start: Double, _ text: String) -> TranscriptSegment { .init(start: start, end: start + 1, text: text, words: nil) }
        try await database.replaceTranscripts(videoID: video, transcriptionKey: "k", language: "pt", isTranslation: false,
                                              segments: [segment(0, "um"), segment(1, "dois")], provider: nil, model: nil)
        try await database.replaceTranscripts(videoID: video, transcriptionKey: "k", language: "en", isTranslation: true,
                                              segments: [segment(0, "one")], provider: nil, model: nil)
        let originals = try await database.fetchTranscripts(videoID: video).filter { !$0.isTranslation }
        try await database.storeDubTranslations(videoID: video, transcriptionKey: "k", originals: originals, target: "en-US",
            answered: Dictionary(uniqueKeysWithValues: originals.map { ($0.id, "dub " + $0.text) }), provider: nil, model: nil)
        let rows = try await database.fetchTranscripts(videoID: video).filter(\.isTranslation)
        #expect(rows.map(\.text) == ["dub um", "dub dois"] && Set(rows.map(\.language)) == ["en"])
        #expect(try await database.hasTranscriptTranslation(videoID: video, language: "en-GB", start: 1, end: 2))
        #expect(try await database.transcriptSegments(videoID: video, start: 0, end: 2, language: "en-US").map(\.text) == ["dub um", "dub dois"])
        let english = TranscriptReview.Language(code: "en-US", isTranslation: true)
        #expect(try await database.markTranscriptReviewed(videoID: video, transcriptionKey: "k", language: english, reviewedBy: nil))
        #expect(try await database.transcriptReviewStates(videoID: video, languages: ["en-US"])[.init(code: "en", isTranslation: true)] == .reviewed)
        try await database.unmarkTranscriptReview(videoID: video, transcriptionKey: "k", language: english)
        #expect(try await database.transcriptReviewStates(videoID: video)[.init(code: "en", isTranslation: true)] == .notReviewed)
    }
}
