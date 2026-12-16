import Foundation
import Testing
@testable import Clip_Builder

/// docs/Recipe-Kinds-Plan.md: several video types per recipe, and pickers
/// that list only recipes for the run's type.
@Suite("Recipe kinds")
struct RecipeKindsTests {
    static let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func oldJSONWithOneKindDecodes() throws {
        let json = #"{"id":"r","name":"Old","kind":"Interview","version":1,"settings":{},"createdAt":0}"#
        let recipe = try JSONDecoder().decode(VideoRecipe.self, from: Data(json.utf8))
        #expect(recipe.kinds == nil)
        #expect(recipe.kindList == ["Interview"])
        #expect(VideoRecipe(name: "Loose", settings: [:]).kindList.isEmpty)
    }

    @Test func forVideoMatchesAnyKindInAnyCase() {
        let both = VideoRecipe(id: "b", name: "Both", kind: "Interview", kinds: ["Interview", "talking HEAD"],
                               settings: [:], createdAt: Self.date)
        let fight = VideoRecipe(id: "f", name: "Fight", kind: "Fight", settings: [:], createdAt: Self.date)
        #expect(VideoRecipes.forVideo([both, fight], type: .talkingHead).matching.map(\.id) == ["b"])
        #expect(VideoRecipes.forVideo([both, fight], type: .interview).matching.map(\.id) == ["b"])
        #expect(VideoRecipes.forVideo([both, fight], type: .podcast).matching.isEmpty)
        #expect(both.kindsLabel == "Interview · talking HEAD")
    }

    @Test func duplicatesAndBlanksAreDropped() {
        let recipe = VideoRecipe(name: "R", kind: "Podcast", kinds: [" Podcast ", "", "podcast", "Interview"], settings: [:])
        #expect(recipe.kindList == ["Podcast", "Interview"])
    }

    @Test func savingKeepsKindAsTheFirstOfKinds() throws {
        var recipe = VideoRecipe(name: "R", settings: [:])
        recipe.setKinds(["Interview", "Talking head", "interview"])
        #expect(recipe.kinds == ["Interview", "Talking head"])
        #expect(recipe.kind == "Interview")
        recipe.setKinds(["Podcast"])
        #expect(recipe.kinds == nil && recipe.kind == "Podcast")
        recipe.setKinds([])
        #expect(recipe.kinds == nil && recipe.kind == nil)
        recipe.setKinds(["Fight", "Training"])
        let decoded = try JSONDecoder().decode(VideoRecipe.self, from: JSONEncoder().encode(recipe))
        #expect(decoded.kindList == ["Fight", "Training"] && decoded.kind == "Fight")
    }

    @Test func pickingListsOnlyMatchingRecipes() {
        let interview = VideoRecipe(id: "i", name: "Hook", kind: "Interview", settings: [:], createdAt: Self.date)
        let fight = VideoRecipe(id: "f", name: "Strikes", kind: "Fight", settings: [:], createdAt: Self.date)
        let loose = VideoRecipe(id: "l", name: "Loose", settings: [:], createdAt: Self.date)
        let all = [interview, fight, loose]
        #expect(VideoRecipes.picking(all, type: .interview).map(\.id) == ["i"])
        #expect(VideoRecipes.picking(all, type: nil).map(\.id) == ["i", "f", "l"])
        #expect(VideoRecipes.picking(all, type: .podcast).isEmpty)
        #expect(VideoRecipes.pickable(fight, type: nil))
        #expect(!VideoRecipes.pickable(fight, type: .interview))

        // Mixed types have no shared type: nothing is filtered.
        var a = Fixtures.video(id: 1), b = Fixtures.video(id: 2)
        a.videoType = VideoType.interview.rawValue
        b.videoType = VideoType.fight.rawValue
        #expect(VideoRecipes.contextType([a, b]) == nil)
        b.videoType = VideoType.interview.rawValue
        #expect(VideoRecipes.contextType([a, b]) == .interview)
    }

    @Test func startersForAType() {
        #expect(RecipeStarters.names(for: VideoType.talkingHead) == [RecipeStarters.talkingHeadName])
        #expect(RecipeStarters.names(for: VideoType.fight).contains("Fight Highlights"))
    }
}
