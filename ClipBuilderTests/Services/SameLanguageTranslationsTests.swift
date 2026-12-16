import Foundation
import Testing
@testable import Clip_Builder

struct SameLanguageTranslationsTests {
    private func row(_ id: Int64, _ language: String, translation: Bool, key: String? = "k", start: Double = 0) -> TranscriptRow {
        TranscriptRow(id: id, videoID: 1, language: language, isTranslation: translation, startTime: start, endTime: start + 2,
                      text: "line \(id)", originalText: nil, wordsJSON: nil, provider: nil, model: nil, transcriptionKey: key)
    }

    @Test func comparesBaseCodesCaseInsensitively() {
        #expect(SameLanguageTranslations.isSame("pt-BR", spoken: "pt"))
        #expect(SameLanguageTranslations.isSame("en-US", spoken: "en"))
        #expect(SameLanguageTranslations.isSame("EN_us", spoken: "en-GB"))
        #expect(SameLanguageTranslations.isSame("PT-br", spoken: "pt_PT"))
        #expect(!SameLanguageTranslations.isSame("en", spoken: "pt"))
        #expect(!SameLanguageTranslations.isSame("es-MX", spoken: "pt-BR"))
        // Unknown on either side is never the same.
        #expect(!SameLanguageTranslations.isSame("", spoken: ""))
        #expect(!SameLanguageTranslations.isSame("pt-BR", spoken: nil))
        #expect(!SameLanguageTranslations.isSame("pt-BR", spoken: "  "))
    }

    @Test func filteredDropsOnlyTheSpokenLanguagesOwnVariants() {
        let rows = [row(1, "pt", translation: false), row(2, "pt", translation: false, start: 2),
                    row(3, "en", translation: true), row(4, "pt-BR", translation: true), row(5, "PT", translation: true)]
        #expect(SameLanguageTranslations.filtered(rows).map(\.id) == [1, 2, 3])
        // The languages the sheet lists, its header and its review count follow.
        let languages = TranscriptTranslationRows.languages(SameLanguageTranslations.filtered(rows))
        #expect(languages == [.init(code: "pt", isTranslation: false), .init(code: "en", isTranslation: true)])
        #expect(TranscriptReview.menuTitle(TranscriptReview.states(rows: SameLanguageTranslations.filtered(rows), stamps: []))
                == "Reviewed 0 of 2")
    }

    @Test func filteredReadsEachSetsOwnSpokenLanguage() {
        let rows = [row(1, "pt", translation: false, key: "a"), row(2, "pt-BR", translation: true, key: "a"),
                    row(3, "en", translation: false, key: "b"), row(4, "pt-BR", translation: true, key: "b"),
                    row(5, "en-US", translation: true, key: "b")]
        #expect(SameLanguageTranslations.filtered(rows).map(\.id) == [1, 3, 4])
    }

    @Test func aSetWithNoOriginalsKeepsItsTranslations() {
        let rows = [row(1, "pt-BR", translation: true), row(2, "en", translation: true)]
        #expect(SameLanguageTranslations.filtered(rows) == rows)
    }

    @Test func translationLanguagesLeaveOutTheSpokenLanguage() {
        #expect(SameLanguageTranslations.translationLanguages(["pt-BR", "en-US", "es"], spoken: "pt") == ["en-US", "es"])
        #expect(SameLanguageTranslations.translationLanguages(["pt-BR", "en-US"], spoken: nil) == ["pt-BR", "en-US"])
    }

    /// The project's dub list (pt-BR, en-US) on a pt video: pt-BR means the
    /// spoken language, so only English counts as a language to review.
    @Test func dubListVariantOfTheSpokenLanguageIsNotCounted() {
        let rows = [row(1, "pt", translation: false)]
        let states = TranscriptReview.states(rows: rows, stamps: [], requested: ["pt-BR", "en-US"])
        #expect(Set(states.keys) == [.init(code: "pt", isTranslation: false), .init(code: "en-US", isTranslation: true)])
        #expect(states[.init(code: "en-US", isTranslation: true)] == .missing)
        #expect(TranscriptReview.menuTitle(states) == "Not Reviewed")
        let lines = UnreviewedTranscriptNotice.lines(states: states, captions: true, dubLanguages: ["pt-BR", "en-US"])
        #expect(lines.map(\.code) == ["pt", "en-US"])
    }
}
