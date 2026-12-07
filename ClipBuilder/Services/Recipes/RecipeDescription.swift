import Foundation

/// The sentence and chips a recipe shows when nobody wrote one, built from
/// its settings so a recipe is never blank.
nonisolated enum RecipeDescription {
    /// "A 9:16 reel with split-screen framing, word captions and strike
    /// highlights, over music, 30 s long, ending on the outro video."
    static func sentence(_ settings: [String: JSONSetting]) -> String {
        var subject = "A \(aspectWord(settings)) reel"
        if let type = settings["formatPreset"]?.string, type != ReelRecipe.customID,
           let title = ReelRecipe.recipe(id: type)?.title {
            subject += " (\(title.lowercased()))"
        }
        var traits: [String] = []
        if let framing = framingWord(settings) { traits.append("\(framing) framing") }
        if settings["addCaptions"]?.bool == true {
            traits.append(settings["captionPosition"]?.string == "top" ? "captions on top" : "word captions")
        }
        if settings["nameTags"]?.bool == true { traits.append("name tags") }
        if settings["strikeHighlights"]?.bool == true { traits.append("strike highlights") }
        if (settings["strikeImpactFreeze"]?.number ?? 0) > 0 || settings["pauseOnContact"]?.bool == true {
            traits.append("an impact freeze")
        }
        if let look = settings["lookPreset"]?.string, !look.isEmpty, look != "none" {
            traits.append("the \(EffectCatalog.preset(for: look)?.name ?? look) look")
        }
        var sentence = subject
        if !traits.isEmpty { sentence += " with " + list(traits) }
        var tail: [String] = []
        if let dub = dubLanguage(settings) {
            tail.append("dubbed into \(Locale.current.localizedString(forLanguageCode: dub) ?? dub)")
        }
        if settings["useMusic"]?.bool == true { tail.append("over music") }
        if let seconds = settings["targetDurationSeconds"]?.number, seconds > 0 { tail.append("\(Int(seconds)) s long") }
        if settings["includeOutroBumper"]?.bool == true { tail.append("ending on the outro video") }
        else if settings["includeOutro"]?.bool == true { tail.append("ending on an end card") }
        if !tail.isEmpty { sentence += ", " + tail.joined(separator: ", ") }
        return sentence + "."
    }

    /// The ingredient chips in a fixed order: format, framing, captions,
    /// highlights, dub, music, length.
    static func chips(_ settings: [String: JSONSetting]) -> [String] {
        var chips = [aspectWord(settings)]
        if let framing = framingWord(settings) { chips.append(framing.capitalizedFirst) }
        if settings["addCaptions"]?.bool == true { chips.append("Captions") }
        if settings["nameTags"]?.bool == true { chips.append("Name tags") }
        if settings["strikeHighlights"]?.bool == true { chips.append("Highlights") }
        if let dub = dubLanguage(settings) { chips.append("Dub \(dub.uppercased())") }
        if settings["useMusic"]?.bool == true { chips.append("Music") }
        if let seconds = settings["targetDurationSeconds"]?.number, seconds > 0 { chips.append("\(Int(seconds)) s") }
        if settings["aiInstructions"]?.string?.isEmpty == false { chips.append("AI notes") }
        return chips
    }

    static func aspectWord(_ settings: [String: JSONSetting]) -> String {
        let render: RenderSettings = settings["renderSettings"]?.decodeValue() ?? RenderSettings()
        switch render.preset {
        case .portrait1080, .portrait4K: return "9:16"
        case .landscape1080, .landscape4K: return "16:9"
        case .square1080: return "1:1"
        case .feedPortrait1080: return "4:5"
        case .custom: return "\(render.width)×\(render.height)"
        }
    }

    static func framingWord(_ settings: [String: JSONSetting]) -> String? {
        if let mode = settings["podcastFraming"]?.string {
            switch PodcastFramingMode(rawValue: mode) {
            case .splitZoom: return "split-screen"
            case .followSpeaker: return "speaker-focus"
            case .original: return "original"
            case nil: break
            }
        }
        if let framing = Framing.split(settings["framing"]?.string) ?? settings["framing"]?.decodeValue() {
            switch framing.subject {
            case .layout: return "split-screen"
            case .speakerFocus: return "speaker-focus"
            case .vipFocus: return "VIP-focus"
            case .centerStage: return "centre-stage"
            case .original: return "original"
            case .auto: break
            }
        }
        if let kind = settings["highlightFraming"]?.string, let value = CropRecipe.Kind(rawValue: kind) {
            return value == .grid ? "split-screen" : "\(kind)"
        }
        return nil
    }

    static func dubLanguage(_ settings: [String: JSONSetting]) -> String? {
        guard settings["dub"]?.bool != false,
              let language = settings["dubLanguage"]?.string, !language.isEmpty else { return nil }
        return language
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        default: return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
