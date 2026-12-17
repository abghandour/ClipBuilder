import Foundation

nonisolated struct NamedCaptionStyle: Codable, Identifiable, Sendable, Hashable {
    var id: UUID = UUID()
    var name: String
    var style: CaptionStyle
    var family: CaptionPresets.Family?
}

nonisolated extension BrandProfile {
    func renderCaptionStyle(id: String?) -> CaptionStyle {
        captionStyle(id: id).applyingSharedStyle(textStyles ?? [])
    }

    func withCaptionStyle(id: String?) -> Self {
        var copy = self
        copy.captions = captionStyle(id: id)
        return copy
    }

    func captionStyle(id: String?) -> CaptionStyle {
        namedCaptionStyle(id: id)?.style ?? captions
    }

    /// The profile's look with `id`, else a built-in one a recipe names by
    /// its fixed id (Talking Head) before the profile has a copy.
    func namedCaptionStyle(id: String?) -> NamedCaptionStyle? {
        guard let id, let uuid = UUID(uuidString: id) else { return nil }
        return captionStyles?.first(where: { $0.id == uuid }) ?? CaptionPresets.builtIn(id: uuid)
    }

    func captionStyle(forPerson key: String, runStyleID: String?) -> CaptionStyle {
        guard let id = personCaptionStyles?[key], let uuid = UUID(uuidString: id),
              let named = captionStyles?.first(where: { $0.id == uuid }) else {
            return captionStyle(id: runStyleID)
        }
        return named.style
    }

    /// Keep only valid overrides that change the run's appearance.
    /// `overrides` (person key → style id) are the run's own per-speaker
    /// choices (a recipe's, by speaking order) over the profile's per-person ones.
    func speakerCaptionStyles(runStyleID: String?, overrides: [String: String]? = nil) -> [String: CaptionStyle] {
        let runStyle = captionStyle(id: runStyleID)
        var styles: [String: CaptionStyle] = [:]
        let chosen = (personCaptionStyles ?? [:]).merging(overrides ?? [:]) { _, run in run }
        for (key, id) in chosen {
            guard let uuid = UUID(uuidString: id),
                  let named = captionStyles?.first(where: { $0.id == uuid }) ?? CaptionPresets.builtIn(id: uuid),
                  named.style != runStyle else { continue }
            styles[key] = named.style.applyingSharedStyle(textStyles ?? [])
        }
        return styles
    }
}

nonisolated extension WizardOptions {
    /// Unknown or old values retain the profile's placement and layout
    /// behavior; a dragged `custom:x,y` position passes through.
    var captionPositionOverride: String? {
        guard let captionPosition,
              ["bottom", "middle", "top"].contains(captionPosition) || CustomPosition.isCustom(captionPosition)
        else { return nil }
        return captionPosition
    }
}
