import Foundation

/// Which profile items still are what Clip Builder shipped: a starter recipe
/// under its own name, never saved as a new version, or a caption or name tag
/// look that matches a preset by name and content. Editing one makes it the
/// profile's own. A default counts while it is any shipped look.
nonisolated enum BuiltInItems {
    static let symbol = "shippingbox"
    static let help = "Comes with Clip Builder"

    static func isBuiltIn(_ recipe: VideoRecipe) -> Bool {
        guard recipe.id.hasPrefix("starter-"), recipe.version == 1 else { return false }
        return RecipeStarters.names.contains { RecipeStarters.id($0) == recipe.id && $0 == recipe.name }
    }

    static func isBuiltIn(_ caption: NamedCaptionStyle) -> Bool {
        isBuiltIn(captionNamed: caption.name, style: caption.style)
    }

    static func isBuiltIn(captionNamed name: String, style: CaptionStyle) -> Bool {
        CaptionPresets.styles.contains { $0.name == name && $0.style == style }
    }

    static func isBuiltIn(_ tag: NamedTagStyle) -> Bool {
        TextLookPresets.tags.contains { $0.name == tag.name && $0.style == tag.style }
    }

    /// A default caption look that is still a shipped one.
    static func isBuiltInDefault(captions: CaptionStyle) -> Bool {
        captions == CaptionPresets.profileDefault || CaptionPresets.styles.contains { $0.style == captions }
    }

    /// A default name tag that is still one of the presets.
    static func isBuiltInDefault(tag: TagStyle) -> Bool {
        TextLookPresets.tags.contains { $0.style == tag }
    }
}
