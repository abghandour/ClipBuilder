import Foundation
import Testing
@testable import Clip_Builder

struct GenerateLanguageMenuTests {
    private let english = TranscriptReview.Language(code: "en-US", isTranslation: false)
    private let spanish = TranscriptReview.Language(code: "es", isTranslation: true)

    @Test func mainTitleCountsLanguagesAndReels() {
        #expect(GenerateLanguageMenu.mainTitle(reelCount: 1, languageCount: 3) == "Generate · 3 languages")
        #expect(GenerateLanguageMenu.mainTitle(reelCount: 6, languageCount: 3) == "Generate 6 Videos · 3 languages")
        #expect(GenerateLanguageMenu.mainTitle(base: "Generate Next", reelCount: 1, languageCount: 2) == "Generate Next · 2 languages")
    }

    @Test func itemsCarryTheReviewState() {
        let states: GenerateLanguageMenu.States = [1: [english: .reviewed, spanish: .notReviewed]]
        let items = GenerateLanguageMenu.items(dubLanguages: ["es", "ar"], videoIDs: [1], states: states)
        #expect(items.map(\.target) == [.native, .dub("es"), .dub("ar")])
        #expect(items[0].title.hasSuffix("(original)"))
        #expect(items[0].systemImage == "checkmark.seal.fill")
        #expect(items[1].title.hasSuffix("— not reviewed"))
        #expect(items[2].title.hasSuffix("— not translated yet"))
        #expect(items[2].state == .missing)
    }

    @Test func noStatesYetShowsNamesOnly() {
        let items = GenerateLanguageMenu.items(dubLanguages: ["es"], videoIDs: [1], states: nil)
        #expect(items.map(\.title) == ["Original", LanguageTarget.dub("es").label])
        #expect(items.allSatisfy { $0.state == nil })
    }

    @Test func aLanguageAlreadyMadeSaysSo() {
        let states: GenerateLanguageMenu.States = [1: [english: .reviewed, spanish: .notReviewed]]
        let items = GenerateLanguageMenu.items(dubLanguages: ["es"], videoIDs: [1], states: states, made: [.native, .dub("es")])
        #expect(items[0].title.hasSuffix("(original) — already generated"))
        #expect(items[1].title.hasSuffix("— already generated, not reviewed"))
    }

    @Test func severalVideosTakeTheLeastReadyState() {
        let states: GenerateLanguageMenu.States = [1: [english: .reviewed, spanish: .reviewed],
                                                   2: [english: .reviewed, spanish: .changedSinceReview]]
        let items = GenerateLanguageMenu.items(dubLanguages: ["es"], videoIDs: [1, 2], states: states)
        #expect(items[0].state == .reviewed)
        #expect(items[1].state == .changedSinceReview)
        #expect(items[1].title.hasSuffix("changed since review in 1 of 2 videos"))
    }

    @Test func aDubIntoTheSpokenLanguageReadsTheOriginal() {
        let states: [TranscriptReview.Language: TranscriptReview.State] = [english: .notReviewed]
        #expect(GenerateLanguageMenu.state(of: .dub("en"), in: states) == .notReviewed)
        #expect(GenerateLanguageMenu.state(of: .native, in: [:]) == .missing)
    }
}
