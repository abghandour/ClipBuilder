import Foundation
import Testing
@testable import Clip_Builder

struct TalkingHeadRecipeTests {
    private func words(_ spans: [(Double, Double)]) -> [TranscriptWord] {
        spans.map { TranscriptWord(word: "w", start: $0.0, end: $0.1) }
    }

    @Test func trimKeepsAPadAndCutsAtMostSixTenthsEachSide() {
        // Silence of 0.3 s at the start and 0.4 s at the end: 0.15 s kept each side.
        let short = TalkingHeadRange.trimmed(duration: 10, words: words([(0.3, 1), (2, 9.6)]))
        #expect(abs(short.lowerBound - 0.15) < 1e-9)
        #expect(abs(short.upperBound - 9.75) < 1e-9)
        // Long silences: never more than 0.6 s comes off an end.
        let long = TalkingHeadRange.trimmed(duration: 10, words: words([(2, 3), (4, 6)]))
        #expect(abs(long.lowerBound - 0.6) < 1e-9)
        #expect(abs(long.upperBound - 9.4) < 1e-9)
        // Speech from the first frame to the last keeps the whole clip.
        #expect(TalkingHeadRange.trimmed(duration: 5, words: words([(0, 5)])) == 0...5)
    }

    private func row(_ id: Int64, _ start: Double, _ end: Double, words: [(Double, Double)]? = nil,
                     translation: Bool = false) -> TranscriptRow {
        let json = words.flatMap { spans -> String? in
            guard let data = try? JSONEncoder().encode(self.words(spans)) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        return TranscriptRow(id: id, videoID: 1, language: "en", isTranslation: translation, startTime: start, endTime: end,
                             text: "w", originalText: nil, wordsJSON: json, provider: nil, model: nil)
    }

    @Test func seedIsTheWholeClipTrimmedOnlyWhenAsked() {
        let rows = [row(1, 0.2, 3, words: [(1, 2), (2.2, 2.9)]), row(2, 3, 8), row(3, 0, 10, translation: true)]
        // Off: the whole recording.
        #expect(TalkingHeadRange.seed(duration: 10, rows: rows, trimEdges: false) == 0...10)
        // On: the first stored word (1 s) and the last row without words (8 s) bound it.
        let trimmed = TalkingHeadRange.seed(duration: 10, rows: rows, trimEdges: true)
        #expect(abs(trimmed.lowerBound - 0.6) < 1e-9)
        #expect(abs(trimmed.upperBound - 9.4) < 1e-9)
        // Translations do not count.
        #expect(TalkingHeadRange.words(rows: rows).count == 3)
        #expect(TalkingHeadRange.seed(duration: 10, rows: [], trimEdges: true) == 0...10)
    }

    @Test func noWordsKeepTheWholeClip() {
        #expect(TalkingHeadRange.trimmed(duration: 8, words: []) == 0...8)
        #expect(TalkingHeadRange.trimmed(duration: 8, words: words([(9, 10)])) == 0...8)
        #expect(TalkingHeadRange.trimmed(duration: 0, words: words([(0, 1)])) == 0...0)
    }

    @Test func starterRecipeUsesTheBuiltInLookAndTitle() throws {
        let recipe = try #require(RecipeStarters.recipe(named: RecipeStarters.talkingHeadName))
        #expect(recipe.kind == VideoRecipes.talkingHeadKind)
        #expect(recipe.settings["captionStyleID"] == .string(CaptionPresets.talkingHeadID.uuidString))
        #expect(recipe.settings["fixedOverlayTemplate"] == .string(OverlayTemplateStore.talkingHeadTitleName))
        // "Avoid overlaps" is retired: avoidance decides who moves.
        #expect(recipe.settings["fixedOverlayAvoidOverlap"] == nil)
        #expect(recipe.settings["trimEdges"] == .bool(true))
        #expect(BuiltInItems.isBuiltIn(recipe))
        // Never seeded on its own.
        for domain in [RecipeStarters.Domain.fight, .interview, .other] {
            #expect(!RecipeStarters.names(for: domain).contains(RecipeStarters.talkingHeadName))
        }
        let options = RecipeOptions.options(recipe.settings, profile: BrandProfile(name: "Test"))
        #expect(options.trimEdges == true)
        #expect(options.fixedOverlayTemplate == OverlayTemplateStore.talkingHeadTitleName)
        #expect(options.captionStyleID == CaptionPresets.talkingHeadID.uuidString)
    }

    @Test func theBuiltInLookResolvesBeforeTheProfileHasIt() {
        let profile = BrandProfile(name: "Test")
        let id = CaptionPresets.talkingHeadID.uuidString
        #expect(profile.captionStyle(id: id) == CaptionPresets.talkingHeadPreset.style)
        #expect(profile.captionStyle(id: id).resolvedVariedPhrases)
        #expect(profile.captionStyle(id: id).resolvedMinorWordScale == 0.6)
        #expect(RecipeFields.names(profile: profile)["captionStyleID=\(id)"] == CaptionPresets.talkingHeadName)
        #expect(CaptionPresets.styles.first { $0.name == CaptionPresets.talkingHeadName }?.id == CaptionPresets.talkingHeadID)
    }

    @Test func builtInTitleTemplateIsMergedByName() throws {
        let builtIn = OverlayTemplateStore.builtIn
        #expect(builtIn.map(\.name) == [OverlayTemplateStore.talkingHeadTitleName])
        let title = try #require(builtIn.first?.composition.texts.first)
        #expect(title.isDynamic && title.hint != nil && title.yFrac == 0.67)
        #expect(WizardFixedOverlay.dynamicHints(in: builtIn[0].composition) == [title.hint])
        let merged = OverlayTemplateStore.withBuiltIns([OverlayTemplate(name: "Banner", composition: OverlayComposition())])
        #expect(merged.map(\.name) == ["Banner", OverlayTemplateStore.talkingHeadTitleName])
        // A saved template of the same name, in any case, replaces it.
        let own = OverlayTemplate(name: "talking head title", composition: OverlayComposition())
        #expect(OverlayTemplateStore.withBuiltIns([own]).map(\.name) == ["talking head title"])
    }

    @Test func slotHintsReachThePrompt() {
        let prompt = OverlayTextFill.prompt(template: "Talking Head Title", design: ["OLD TITLE"], hints: [],
                                            slotHints: ["a 3–7 word all-caps hook"], footage: [])
        #expect(prompt.contains("a 3–7 word all-caps hook"))
        let none = OverlayTextFill.prompt(template: "Talking Head Title", design: ["OLD TITLE"], hints: [], footage: [])
        #expect(!none.contains("(write"))
    }

    @Test func recipesForAVideoListItsKindFirst() {
        let now = Date()
        let head = VideoRecipe(id: "a", name: "Head", kind: "Talking head", settings: [:], createdAt: now)
        let newer = VideoRecipe(id: "b", name: "Newer", kind: "talking head", settings: [:], createdAt: now.addingTimeInterval(10))
        let fight = VideoRecipe(id: "c", name: "Fight", kind: "Fight", settings: [:], createdAt: now)
        let split = VideoRecipes.forVideo([head, fight, newer], type: .talkingHead)
        #expect(split.matching.map(\.id) == ["b", "a"])
        #expect(split.others.map(\.id) == ["c"])
        #expect(VideoRecipes.forVideo([head, fight], type: nil).matching.isEmpty)
        #expect(VideoRecipes.kind(for: .talkingHead) == "Talking head")
        #expect(VideoRecipes.kind(for: .recap) == "Fight")
        #expect(VideoRecipes.offersTalkingHeadStarter(type: .talkingHead, recipes: [fight]))
        #expect(!VideoRecipes.offersTalkingHeadStarter(type: .talkingHead, recipes: [head]))
        #expect(!VideoRecipes.offersTalkingHeadStarter(type: .fight, recipes: [fight]))
    }
}
