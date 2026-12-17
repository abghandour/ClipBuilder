import Foundation

/// Starter recipes (decision 3 of docs/Video-Recipes-Plan.md). They are
/// ordinary, editable, deletable recipes; fixed ids keep two Macs that seed
/// at once from duplicating them. Every profile gets its domain's set once
/// per `version`, presets or not; a newer version adds only the starters
/// that set did not have, so a deleted starter stays deleted.
nonisolated enum RecipeStarters {
    enum Domain: Equatable, Sendable { case fight, interview, other }

    /// Raise when a starter is added to a domain's set.
    static let version = 2

    static func domain(_ contentDomain: String) -> Domain {
        let text = contentDomain.lowercased()
        let fight = ["mma", "fight", "ufc", "bjj", "jiu", "grappl", "box", "kick", "muay", "wrestl", "martial", "judo", "karate", "combat"]
        if fight.contains(where: text.contains) { return .fight }
        if ["podcast", "interview", "talk", "conversation"].contains(where: text.contains) { return .interview }
        return .other
    }

    /// Every starter, for the gallery's Add Starter menu.
    static let names = ["Fight Highlights", "Fight Analysis", "Podcast · Rotating Talker", "Podcast · Split Screen",
                        "Training Cut", "Quote Card", "Dubbed to English", "Fighter Hype", "Teaser",
                        "Press Conference", "Clean Interview Cut", "Square Feed Post", "Landscape YouTube Clip",
                        talkingHeadName]

    /// The Talking Head starter: added only by hand (Add Starter, or Add
    /// Talking Head Recipe for a Talking Head video), never seeded.
    static let talkingHeadName = "Talking Head · Captions + Title"

    /// The Add Starter menu: starters grouped by kind, in this order.
    static var menuSections: [(kind: String, names: [String])] {
        let kinds = ["Fight", "Training", "Podcast", "Interview", VideoRecipes.talkingHeadKind]
        let all = names.compactMap { recipe(named: $0) }
        return kinds.compactMap { kind in
            let inKind = all.filter { $0.matches(kind: kind) }.map(\.name)
            return inKind.isEmpty ? nil : (kind, inKind)
        }
    }

    /// The starters made for videos of `type`, in menu order.
    static func names(for type: VideoType) -> [String] {
        let kind = VideoRecipes.kind(for: type)
        return names.filter { recipe(named: $0)?.matches(kind: kind) == true }
    }

    /// The starters the current set gives a domain.
    static func names(for domain: Domain) -> [String] {
        switch domain {
        case .fight: ["Fight Highlights", "Fight Analysis", "Podcast · Rotating Talker", "Podcast · Split Screen"]
        case .interview: ["Podcast · Rotating Talker", "Podcast · Split Screen", "Quote Card"]
        case .other: ["Podcast · Rotating Talker", "Quote Card"]
        }
    }

    static func recipes(contentDomain: String, now: Date = Date()) -> [VideoRecipe] {
        VideoRecipes.sorted(names(for: domain(contentDomain)).compactMap { recipe(named: $0, now: now) })
    }

    /// The domain's starters a profile lacks, by id: what a newer set adds.
    static func missing(contentDomain: String, in recipes: [VideoRecipe], now: Date = Date()) -> [VideoRecipe] {
        let have = Set(recipes.map(\.id))
        return self.recipes(contentDomain: contentDomain, now: now).filter { !have.contains($0.id) }
    }

    static func id(_ name: String) -> String {
        "starter-" + name.lowercased().replacingOccurrences(of: "·", with: "").split(whereSeparator: { $0 == " " }).joined(separator: "-")
    }

    static func render(_ preset: RenderPreset) -> JSONSetting {
        JSONSetting.dictionaryValue(RenderSettings(preset: preset))
    }

    static func framing(_ framing: Framing) -> JSONSetting { .string(framing.joined) }

    /// What every starter sets off unless it turns it on: switching from one
    /// starter to another never leaves the first one's dub, intro, strike
    /// effects, name tags or framing behind.
    /// Every starter's text avoids other text and faces, with 1 s of overlap
    /// allowed (docs/Text-Avoidance-Plan.md), stated so the recipe shows it.
    static let baseline: [String: JSONSetting] = TextAvoidanceValues().fields.merging([
        "framing": framing(Framing()), "dubLanguage": .string(""),
        "nameTags": .bool(false), "includeIntroBumper": .bool(false), "removeFillerWords": .bool(false),
        "strikeHighlights": .bool(false), "strikeImpactFreeze": .null, "strikeSlowMotion": .null,
        "strikeFlash": .bool(false), "drawnPauses": .bool(false), "captionPosition": .null,
        "fixedOverlayEnabled": .bool(false), "captionStyleID": .null,
        "trimEdges": .null, "overlayTextLanguage": .null, "dubLanguages": .null,
    ]) { _, own in own }

    /// Every starter dubs into the project's languages with lip sync
    /// (docs/Dub-All-Recipes-Plan.md), except one that mutes the source. `dubSnapshot` is the list written
    /// for older builds, which do not follow the project: the profile's dub
    /// languages when a profile adds it. A starter that names its own
    /// language (Dubbed to English) keeps it as the snapshot.
    static func recipe(named name: String, now: Date = Date(),
                       dubSnapshot: [String] = [DubLanguageChoices.defaultLanguage]) -> VideoRecipe? {
        guard var recipe = ownSettings(named: name, now: now) else { return nil }
        let settings = baseline.merging(recipe.settings) { _, own in own }
        // A music-only starter (Fighter Hype) mutes the speech: nothing to dub.
        recipe.settings = RecipeDubAll.mutesSource(settings) ? settings
            : RecipeDubAll.applying(settings, snapshot: dubSnapshot)
        return recipe
    }

    private static func ownSettings(named name: String, now: Date) -> VideoRecipe? {
        let id = id(name)
        let portrait = render(.portrait1080)
        switch name {
        case "Fight Highlights":
            return VideoRecipe(id: id, name: name, kind: "Fight",
                description: "The exchanges that land: strike highlights that freeze on impact and flash on contact, captions on the words, over music.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("mma-exchange"),
                    "framing": framing(Framing(subject: .vipFocus)),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false),
                    "strikeHighlights": .bool(true), "strikeImpactFreeze": .number(0.6), "strikeFlash": .bool(true),
                    "useMusic": .bool(true), "muteSource": .bool(false), "targetDurationSeconds": .number(30),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Fight Analysis":
            return VideoRecipe(id: id, name: name, kind: "Fight",
                description: "A breakdown of the technique: slowed into contact, paused with drawn lines on the key moments, captions and the fight's own sound.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("mma-technique"),
                    "framing": framing(Framing(subject: .vipFocus)),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(true),
                    "strikeHighlights": .bool(true), "strikeSlowMotion": .string("strong"), "drawnPauses": .bool(true),
                    "useMusic": .bool(false), "muteSource": .bool(false), "targetDurationSeconds": .number(45),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Podcast · Rotating Talker":
            return VideoRecipe(id: id, name: name, kind: "Podcast",
                description: "Whoever talks fills the screen, with the others rotating in, word-by-word captions and name tags.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("podcast"),
                    "framing": framing(Framing(subject: .speakerFocus, speakerShot: .talkerAndRotation)),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false), "nameTags": .bool(true),
                    "useMusic": .bool(false), "muteSource": .bool(false), "targetDurationSeconds": .number(45),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Podcast · Split Screen":
            return VideoRecipe(id: id, name: name, kind: "Podcast",
                description: "The speakers stacked in a split screen, word-by-word captions and name tags, no music.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("podcast"),
                    "framing": framing(Framing(subject: .layout, layout: "Split")),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false), "nameTags": .bool(true),
                    "useMusic": .bool(false), "muteSource": .bool(false), "targetDurationSeconds": .number(45),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Training Cut":
            return VideoRecipe(id: id, name: name, kind: "Training",
                description: "A technique from training, framed on the action, with captions and music.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("mma-technique"),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false),
                    "useMusic": .bool(true), "muteSource": .bool(false), "targetDurationSeconds": .number(45),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Quote Card":
            return VideoRecipe(id: id, name: name, kind: "Podcast",
                description: "A square card for the feed: one strong line, captions low in the frame.",
                settings: [
                    "renderSettings": render(.square1080), "formatPreset": .string("interview"),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false), "captionPosition": .string("bottom"),
                    "useMusic": .bool(false), "muteSource": .bool(false), "targetDurationSeconds": .number(20),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Dubbed to English":
            return VideoRecipe(id: id, name: name, kind: "Podcast",
                description: "Dubbed into English for a wider audience, with English captions and the speaker in focus.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("podcast"),
                    "framing": framing(Framing(subject: .speakerFocus)),
                    "dubLanguage": .string("en-US"),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false),
                    "useMusic": .bool(false), "muteSource": .bool(false), "targetDurationSeconds": .number(45),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Fighter Hype":
            return VideoRecipe(id: id, name: name, kind: "Fight",
                description: "A walkout-style hype reel: the intro video, the biggest moments frozen on impact, a bold headline, over music.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("compilation"),
                    "framing": framing(Framing(subject: .vipFocus)),
                    "addCaptions": .bool(false), "enableTextOverlays": .bool(true), "includeIntroBumper": .bool(true),
                    "strikeHighlights": .bool(true), "strikeImpactFreeze": .number(0.8), "strikeFlash": .bool(true),
                    "useMusic": .bool(true), "muteSource": .bool(true), "targetDurationSeconds": .number(20),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Teaser":
            return VideoRecipe(id: id, name: name, kind: "Fight",
                description: "About 15 seconds for Stories: the single strongest moment with a headline hook and captions, over music.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("mma-finish"),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(true),
                    "useMusic": .bool(true), "muteSource": .bool(false), "targetDurationSeconds": .number(15),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Press Conference":
            return VideoRecipe(id: id, name: name, kind: "Interview",
                description: "Press conferences and weigh-ins: the fighter in focus, name tags, captions on every word, the room's own sound.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("interview"),
                    "framing": framing(Framing(subject: .vipFocus)),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false), "nameTags": .bool(true),
                    "useMusic": .bool(false), "muteSource": .bool(false), "targetDurationSeconds": .number(30),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Clean Interview Cut":
            return VideoRecipe(id: id, name: name, kind: "Interview",
                description: "A clean cut of the conversation: filler words removed, captions low in the frame, no music.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("interview"),
                    "framing": framing(Framing(subject: .speakerFocus)),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false), "captionPosition": .string("bottom"),
                    "removeFillerWords": .bool(true),
                    "useMusic": .bool(false), "muteSource": .bool(false), "targetDurationSeconds": .number(60),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case "Square Feed Post":
            return VideoRecipe(id: id, name: name, kind: "Podcast",
                description: "A square reel for the profile grid: the speaker in focus, captions and name tags.",
                settings: [
                    "renderSettings": render(.square1080), "formatPreset": .string("podcast"),
                    "framing": framing(Framing(subject: .speakerFocus)),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false), "nameTags": .bool(true),
                    "useMusic": .bool(false), "muteSource": .bool(false), "targetDurationSeconds": .number(45),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        case talkingHeadName:
            return VideoRecipe(id: id, name: name, kind: VideoRecipes.talkingHeadKind,
                description: "One person to camera, the whole clip: word-by-word captions with the spoken word in red, small connecting words, each phrase in its own place, and an AI title for the first seconds.",
                settings: [
                    "renderSettings": portrait, "formatPreset": .string("podcast"),
                    "framing": framing(Framing(subject: .centerStage)),
                    "targetDurationSeconds": .null, "trimEdges": .bool(true), "removeFillerWords": .bool(false),
                    "useBRoll": .bool(false), "useMusic": .bool(false), "muteSource": .bool(false),
                    "nameTags": .bool(false), "includeWatermark": .bool(false), "transitionChoice": .string("cut"),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false),
                    "captionStyleID": .string(CaptionPresets.talkingHeadID.uuidString),
                    "fixedOverlayEnabled": .bool(true),
                    "fixedOverlayTemplate": .string(OverlayTemplateStore.talkingHeadTitleName),
                    "fixedOverlayStart": .number(0), "fixedOverlayDuration": .number(3.5),
                    // Captions move clear of the title: it is up first, so it never yields to them.
                ],
                createdAt: now)
        case "Landscape YouTube Clip":
            return VideoRecipe(id: id, name: name, kind: "Podcast",
                description: "A 16:9 clip for YouTube: the original framing, captions and name tags, a longer cut.",
                settings: [
                    "renderSettings": render(.landscape1080), "formatPreset": .string("podcast"),
                    "framing": framing(Framing(subject: .original)),
                    "addCaptions": .bool(true), "enableTextOverlays": .bool(false), "nameTags": .bool(true),
                    "useMusic": .bool(false), "muteSource": .bool(false), "targetDurationSeconds": .number(90),
                ],
                asks: ["targetDurationSeconds"], createdAt: now)
        default:
            return nil
        }
    }
}
