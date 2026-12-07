import Foundation
import Testing
@testable import Clip_Builder

@Suite("Built-in items")
struct BuiltInItemsTests {
    @Test("a starter recipe is built in until it is renamed or saved as a new version")
    func starterRecipe() throws {
        var recipe = try #require(RecipeStarters.recipe(named: RecipeStarters.names[0]))
        #expect(BuiltInItems.isBuiltIn(recipe))
        recipe.version = 2
        #expect(!BuiltInItems.isBuiltIn(recipe))
        recipe.version = 1
        recipe.name += " Mine"
        #expect(!BuiltInItems.isBuiltIn(recipe))
        #expect(!BuiltInItems.isBuiltIn(VideoRecipe(id: "starter-made-up", name: "Made Up", settings: [:])))
        #expect(!BuiltInItems.isBuiltIn(VideoRecipe(name: "Mine", settings: [:])))
    }

    @Test("a caption copy is built in while its name and look match the preset")
    func captionCopy() throws {
        let preset = try #require(CaptionPresets.styles.first)
        var copy = NamedCaptionStyle(name: preset.name, style: preset.style, family: preset.family)
        #expect(BuiltInItems.isBuiltIn(copy))
        copy.name += " 2"
        #expect(!BuiltInItems.isBuiltIn(copy))
        copy.name = preset.name
        copy.style.uppercase = !(copy.style.uppercase ?? false)
        #expect(!BuiltInItems.isBuiltIn(copy))
    }

    @Test("a name tag copy is built in while it matches the preset")
    func tagCopy() throws {
        let preset = try #require(TextLookPresets.tags.first)
        var copy = NamedTagStyle(name: preset.name, style: preset.style)
        #expect(BuiltInItems.isBuiltIn(copy))
        copy.style.bgColor = "#123456"
        #expect(!BuiltInItems.isBuiltIn(copy))
    }

    @Test("a default counts as built in while it is any shipped look")
    func defaults() throws {
        #expect(BuiltInItems.isBuiltInDefault(captions: CaptionPresets.profileDefault))
        var captions = CaptionPresets.profileDefault
        captions.uppercase = !(captions.uppercase ?? false)
        #expect(!BuiltInItems.isBuiltInDefault(captions: captions))
        let other = try #require(CaptionPresets.styles.first { $0.style != CaptionPresets.profileDefault })
        #expect(BuiltInItems.isBuiltInDefault(captions: other.style))
        var tag = TagStyle()
        #expect(BuiltInItems.isBuiltInDefault(tag: tag))
        tag.bgColor = "#123456"
        #expect(!BuiltInItems.isBuiltInDefault(tag: tag))
    }
}
