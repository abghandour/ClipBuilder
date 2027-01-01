import Foundation

/// How Nano's reel looks: a recipe's fields (the Full wizard's shape, as
/// recipes store them) with the user's changes on top. Read straight into
/// `WizardOptions`, so a recipe's music and headline survive. Kept under
/// `neo.<profile>.*`; Express and Full never read or write it.
nonisolated struct NanoSettings: Codable, Equatable, Sendable {
    var fields: [String: JSONSetting] = [:]
    var recipeID: String?
    var recipeVersion: Int?
    /// Typed for this reel, not part of the recipe.
    var headline: String?

    /// The title's words as they are translated: the overlay's slots, blank
    /// where the example still stands, else the headline.
    func titleOriginals(design: [String]) -> [String] {
        if design.isEmpty { return [headline ?? ""] }
        let words = overlayWords
        return design.indices.map { index in
            let text = words.indices.contains(index) ? words[index] : ""
            return text == design[index] ? "" : text
        }
    }

    static func key(profileName: String) -> String { "neo.\(profileName).settings" }
    static func videoKey(profileName: String, projectID: Int64) -> String { "neo.\(profileName).video.\(projectID)" }

    // MARK: The video's own length

    /// The lengths picked for videos in place of their recipe's, per project
    /// (video id to seconds). Never part of a recipe.
    static func lengthsKey(profileName: String, projectID: Int64) -> String { "neo.\(profileName).lengths.\(projectID)" }

    /// The length picked for one video; nil follows the recipe.
    static func rememberedLength(profileName: String, projectID: Int64, videoID: Int64,
                                 defaults: UserDefaults = .standard) -> Double? {
        let lengths = defaults.dictionary(forKey: lengthsKey(profileName: profileName, projectID: projectID))
        return (lengths?[String(videoID)] as? NSNumber)?.doubleValue
    }

    static func rememberLength(_ seconds: Double?, profileName: String, projectID: Int64, videoID: Int64,
                               defaults: UserDefaults = .standard) {
        let key = lengthsKey(profileName: profileName, projectID: projectID)
        var lengths = defaults.dictionary(forKey: key) ?? [:]
        lengths[String(videoID)] = seconds
        if lengths.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(lengths, forKey: key) }
    }

    /// The profile's plain look: no recipe, nothing switched on.
    static func plain(profile: BrandProfile) -> Self {
        Self(fields: WizardPresetBridge.wizardFields(from: MiniWizardSettings.defaults(profile: profile)))
    }

    static func remembered(profile: BrandProfile, defaults: UserDefaults = .standard) -> Self {
        AISettingsJSON.decode(Self.self, defaults.string(forKey: key(profileName: profile.profileName))) ?? plain(profile: profile)
    }

    func remember(profileName: String, defaults: UserDefaults = .standard) {
        defaults.setIfChanged(AISettingsJSON.encode(self), forKey: Self.key(profileName: profileName))
    }

    func applying(_ recipe: VideoRecipe, profile: BrandProfile) -> Self {
        // Over the plain look, not the last recipe's: nothing is left behind.
        var next = Self.plain(profile: profile)
        next.fields = VideoRecipes.applied(recipe, over: next.fields, keepingAsks: false)
        next.recipeID = recipe.id
        next.recipeVersion = recipe.version
        next.headline = headline
        return next
    }

    func changes(from recipe: VideoRecipe) -> [RecipeDiff.Row] {
        // The overlay's words belong to the video, unless the recipe writes its own.
        let ownWords = recipe.settings[OverlayTextFill.textsKey]?.string?.isEmpty == false
        return RecipeDiff.rows(recipe: recipe, current: fields).filter { ownWords || $0.key != OverlayTextFill.textsKey }
    }

    func bool(_ key: String) -> Bool { fields[key]?.bool ?? false }
    func string(_ key: String) -> String? { fields[key]?.string.flatMap { $0.isEmpty ? nil : $0 } }

    mutating func set(_ key: String, _ value: JSONSetting) {
        fields = WizardPresetBridge.overlaying([key: value], on: fields)
    }

    // MARK: Headline and overlay words

    /// The fixed overlay's words, as typed or filled in from the video.
    var overlayWords: [String] { WizardExpressExtras.splitTexts(fields[OverlayTextFill.textsKey]?.string) }

    /// The reel's headline. With a fixed overlay whose design has words to
    /// fill (`overlayDesign` not empty), it is that overlay's first text:
    /// the Headline row and the overlay's slot 1 are one value.
    func headline(overlayDesign: [String]) -> String? {
        let text = (overlayDesign.isEmpty ? headline : overlayWords.first)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // The design's example words are not a headline.
        guard !text.isEmpty, overlayDesign.isEmpty || text != overlayDesign.first else { return nil }
        return text
    }

    /// The Headline row's edit: the overlay's first text when the design
    /// has words, else the headline card's text.
    mutating func setHeadline(_ text: String, overlayDesign: [String]) {
        guard !overlayDesign.isEmpty else {
            headline = text.isEmpty ? nil : text
            // A headline typed is a headline wanted.
            if !text.isEmpty, !bool("fixedOverlayEnabled") { set("includeHeadline", .bool(true)) }
            return
        }
        var words = overlayWords
        while words.count < overlayDesign.count { words.append(overlayDesign[words.count]) }
        words[0] = text
        headline = nil
        set(OverlayTextFill.textsKey, .string(WizardExpressExtras.joinedTexts(words)))
    }

    /// What a rough cut is made from: everything but the title's words and the
    /// switch that typing one turns on.
    var withoutTitle: Self {
        var next = self
        next.headline = nil
        next.fields[OverlayTextFill.textsKey] = nil
        next.fields["includeHeadline"] = nil
        return next
    }

    /// The recipe's length; nil is automatic.
    var targetSeconds: Double? {
        fields["targetDurationSeconds"]?.number.flatMap { $0 > 0 ? $0 : nil }
    }

    func options(profile: BrandProfile, conversational: Bool, bumpers: [BumperAsset] = []) -> WizardOptions {
        var settings = fields
        // The reel is already chosen: fields that steer planning have no say.
        for key in ["targetDurationSeconds", "aiInstructions", "outputMode", "formatPreset"] { settings[key] = nil }
        if settings["dub"]?.bool == false || settings["dubLanguage"]?.string?.isEmpty == true {
            settings["dubLanguage"] = .null
            settings["dubLanguages"] = .null
            settings[WizardPresetBridge.dubLanguagesFromKey] = .null
        }
        var options = RecipeOptions.options(settings, profile: profile)
        options.formatPreset = conversational ? "podcast" : "custom"
        options.workflow = .automatic
        options.critiqueLoop = false
        options.manualBRoll = true
        // Nano adds no B-roll of any kind, so VIP focus keeps the VIP on
        // screen (`requestsBRollBreaks`), whatever the recipe's switch says.
        options.useBRoll = false
        options.enableTextOverlays = bool("nameTags")
        options.nameTagsOnly = true
        options.nameTags = bool("nameTags")
        options.includeHeadline = bool("includeHeadline")
        options.includeOutro = bool("includeOutro")
        options.useMusic = bool("useMusic")
        func bumper(_ key: String, _ placement: BumperPlacement) -> String? {
            guard let path = string(key) else { return nil }
            return bumpers.first { $0.libraryPath == path && $0.placements.contains(placement) }?.path
        }
        options.introBumperPath = options.includeIntroBumper ? bumper("introBumperLibraryPath", .intro) : nil
        options.outroBumperPath = options.includeOutroBumper ? bumper("outroBumperLibraryPath", .outro) : nil
        // With a fixed overlay the Headline row writes the overlay's first
        // text itself (`setHeadline`); a headline typed before the overlay
        // was turned on only fills an overlay that has no words yet.
        let typed = headline?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !typed.isEmpty, options.fixedOverlayTemplate != nil,
           (options.fixedOverlayTexts ?? []).allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            options.fixedOverlayTexts = [typed]
        }
        options.recipeID = recipeID
        options.recipeVersion = recipeVersion
        return options
    }
}

/// The plain headline (a recipe with no overlay words) written by AI from
/// the reel's passages: its own prompt, so the model never treats an
/// example as something to copy or to leave blank.
nonisolated enum NanoTitleWriting {
    static let maxWords = 8

    /// `language`: the name of the language spoken ("Portuguese"); the title
    /// is written in it, and each dub gets a translation.
    static func prompt(footage: [OverlayTextFill.Footage], language: String?, direction: String?, rules: [String] = []) -> String {
        var lines = [
            "Write the on-screen title for a short vertical video (a reel) made from the passages below.",
            "It is a hook: at most \(maxWords) words, specific to what is said, no hashtags, no emoji, no quotes around it.",
            "Use only names and facts the passages give.",
        ]
        if let language { lines.append("Write it in \(language), the language spoken in the video.") }
        if let direction { lines.append(direction) }
        if let line = PostRules.titleLine(rules) { lines.append(line) }
        for item in footage {
            lines.append("Video: \(item.title)")
            if let subject = item.subject { lines.append("The person this video is about: \(subject)") }
            if !item.people.isEmpty { lines.append("People in it: " + item.people.joined(separator: "; ")) }
            if !item.transcript.isEmpty { lines.append("What is said in the passages: \(item.transcript)") }
        }
        lines.append("Reply with JSON only: {\"title\": \"…\"}")
        return lines.joined(separator: "\n")
    }

    /// The title, or nil with why it could not be used.
    static func parse(_ reply: String) -> Result<String, Problem> {
        let raw: String
        if let object = AIResponseParser.jsonObject(from: reply) {
            guard let title = object["title"] as? String else { return .failure(.noTitleField) }
            raw = title
        } else {
            // A bare line is a title too.
            let lines = reply.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard lines.count == 1, !lines[0].hasPrefix("{") else { return .failure(.notJSON) }
            raw = lines[0]
        }
        let title = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'‘’ ").union(.whitespacesAndNewlines))
        guard !title.isEmpty else { return .failure(.empty) }
        return .success(title)
    }

    enum Problem: Error, Equatable {
        case notJSON, noTitleField, empty
        var message: String {
            switch self {
            case .notJSON: "the reply was not the JSON asked for"
            case .noTitleField: "the reply had no title"
            case .empty: "the title came back empty"
            }
        }
    }
}
