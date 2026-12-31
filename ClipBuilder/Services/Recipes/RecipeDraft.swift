import Foundation

/// Whether a recipe sets a setting, asks for it each run, or leaves it out.
nonisolated enum RecipeChoice: String, CaseIterable, Identifiable, Sendable {
    case set, ask, omit
    var id: String { rawValue }
    var label: String {
        switch self {
        case .set: "Set"
        case .ask: "Ask"
        case .omit: "Leave out"
        }
    }
}

/// Everything the recipe editor changes, as one value: the details (name,
/// kinds, description), the settings, and which of them the recipe asks or
/// leaves out. Undo keeps whole drafts and Save writes one
/// (`RecipeEditorEdits.save`).
nonisolated struct RecipeDraft: Equatable, Sendable {
    var name: String
    var kinds: [String]
    /// The user's own words; nil follows the settings with a written
    /// sentence. Blank stays blank while editing, and saves as nil.
    var description: String?
    /// Every setting listed, left-out ones included, so Set brings their value back.
    private(set) var fields: [String: JSONSetting]
    private(set) var omitted: Set<String> = []
    /// Settings marked Ask. One whose value cannot be asked now (a length
    /// set to the whole video) keeps its mark for when it can again.
    private var marked: Set<String>

    init(_ recipe: VideoRecipe) {
        name = recipe.name
        kinds = recipe.kindList
        description = Self.own(recipe.description, settings: recipe.settings)
        let fields = recipe.settings.filter { !RecipeFields.retiredKeys.contains($0.key) }
        self.fields = fields
        // A stale mark (nothing to ask) must not turn on with a later edit.
        marked = recipe.askedKeys.filter { fields[$0] != nil && RecipeFields.askable($0, fields[$0]) }
    }

    /// The settings the recipe asks each run.
    var asked: Set<String> {
        marked.filter { fields[$0] != nil && !omitted.contains($0) && RecipeFields.askable($0, fields[$0]) }
    }

    /// What the recipe would hold: the settings that are not left out.
    var settings: [String: JSONSetting] { fields.filter { !omitted.contains($0.key) } }

    /// The user's words, else the sentence written from the settings.
    var shownDescription: String { description ?? RecipeDescription.sentence(settings) }

    /// A change made with a control or on the picture. A left-out setting it
    /// writes is back in the recipe, with the settings that are set or left
    /// out together with it; the left-out copies of the same answer go, so
    /// an old one cannot undo it.
    mutating func edit(_ body: (inout [String: JSONSetting]) -> Void) {
        let before = settings
        var next = before
        body(&next)
        let changed = Set(before.keys).union(next.keys).filter { before[$0] != next[$0] }
        guard !changed.isEmpty else { return }
        for key in changed {
            fields[key] = next[key]
            omitted.remove(key)
            omitted.subtract(RecipeDiff.linkedKeys[key] ?? [])
        }
        for group in RecipeEditorEdits.linkedGroups where !changed.isDisjoint(with: group) {
            for key in group where omitted.contains(key) {
                fields[key] = nil
                omitted.remove(key)
            }
        }
    }

    /// A change of Express's controls from `old` to `new`. Returns what they
    /// show now: `new`, with the linked settings the change brought back.
    mutating func apply(_ new: MiniWizardSettings, over old: MiniWizardSettings) -> MiniWizardSettings {
        let before = omitted
        edit { $0 = RecipeEditorEdits.applying(new, over: old, to: $0) }
        let restored = before.subtracting(omitted).filter { RecipeDiff.linkedKeys[$0] != nil }
        return restored.isEmpty ? new
            : WizardPresetBridge.miniSettings(from: settings.filter { restored.contains($0.key) }, base: new)
    }

    func choice(_ key: String) -> RecipeChoice {
        omitted.contains(key) ? .omit : asked.contains(key) ? .ask : .set
    }

    /// Set, Ask or Leave out for a row, with every key its one control stands for.
    mutating func choose(_ choice: RecipeChoice, for key: String) {
        for linked in RecipeSaveRules.linkedChoiceKeys(key, fields: fields) {
            omitted.remove(linked)
            marked.remove(linked)
            switch choice {
            case .set: break
            case .ask: if RecipeFields.askable(linked, fields[linked]) { marked.insert(linked) }
            case .omit: omitted.insert(linked)
            }
        }
    }

    /// What differs from the recipe the editor opened.
    struct Changes: Equatable, Sendable {
        var name = false
        var kinds = false
        var description = false
        var settings: Set<String> = []
        /// Settings the recipe had that are now left out.
        var leftOut: Set<String> = []
        var asks: Set<String> = []

        var isEmpty: Bool { !name && !kinds && !description && !bumpsVersion }
        /// What the recipe makes changes, not only how it is listed.
        var bumpsVersion: Bool { !settings.isEmpty || !leftOut.isEmpty || !asks.isEmpty }

        /// Something the Details tab holds changed.
        var touchesDetails: Bool { name || kinds || description || !leftOut.isEmpty || !asks.isEmpty }

        /// "Name, Length asked each run, B-roll left out", one per change.
        func labels(asked: Set<String>) -> [String] {
            func words(_ keys: Set<String>) -> [String] {
                Set(RecipeEditorEdits.shownChanges(keys).map { RecipeFields.field($0).label }).sorted()
            }
            return (name ? ["Name"] : []) + (kinds ? ["Kinds"] : []) + (description ? ["Description"] : [])
                + words(settings) + words(leftOut).map { "\($0) left out" }
                + words(asks.intersection(asked)).map { "\($0) asked each run" }
                + words(asks.subtracting(asked)).map { "\($0) not asked" }
        }
    }

    func changes(from original: VideoRecipe) -> Changes {
        let start = RecipeDraft(original)
        let now = settings
        var changes = Changes()
        changes.name = VideoRecipes.cleaned(name) != VideoRecipes.cleaned(original.name)
        changes.kinds = VideoRecipes.cleanedKinds(kinds) != start.kinds
        // The user's words left alone are no change, even once the written
        // sentence happens to match them.
        changes.description = description != start.description && Self.own(description, settings: now) != start.description
        changes.leftOut = omitted.intersection(start.fields.keys)
        changes.settings = RecipeEditorEdits.changedKeys(from: start.fields, to: now).subtracting(changes.leftOut)
        // Express copies dropped or changed while their Full key still says
        // the same (left out, then switched back on; a value an off switch
        // remembers) are no change.
        for group in RecipeEditorEdits.linkedGroups where !changes.settings.isDisjoint(with: group) {
            guard let full = group.first, now[full] != nil, !changes.settings.contains(full) else { continue }
            // What the group comes to, without the copies: a value an off
            // switch remembers (a pause's length) is not part of it.
            func answer(_ fields: [String: JSONSetting]) -> [String: JSONSetting] {
                WizardPresetBridge.wizardFields(from: WizardPresetBridge.miniSettings(from: fields.filter { group.contains($0.key) }))
                    .filter { group.contains($0.key) && RecipeEditorEdits.fullKey(ofMirror: $0.key) == nil }
            }
            if answer(now) == answer(start.fields) {
                changes.settings.subtract(group.filter {
                    now[$0] == nil || start.fields[$0] == nil || RecipeEditorEdits.fullKey(ofMirror: $0) != nil
                })
            }
        }
        changes.asks = start.asked.symmetricDifference(asked).subtracting(changes.leftOut)
        return changes
    }

    /// A description worth keeping: nil when blank or the written sentence.
    static func own(_ description: String?, settings: [String: JSONSetting]) -> String? {
        let text = description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty || text == RecipeDescription.sentence(settings) ? nil : text
    }

    /// Why the draft cannot be saved under its name; nil when it can. A name
    /// the recipe already had is never refused.
    func nameProblem(original: VideoRecipe, in recipes: [VideoRecipe]) -> String? {
        let wanted = VideoRecipes.cleaned(name)
        if wanted.isEmpty { return "The recipe needs a name." }
        guard wanted != VideoRecipes.cleaned(original.name) else { return nil }
        return recipes.contains { $0.id != original.id && $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
            ? "Another recipe has this name." : nil
    }
}

/// Where the editor's tabs change each setting: behind the Edit links of the
/// Details tab, and the Left out and Asked marks on the rows themselves.
nonisolated enum RecipeEditorRows {
    struct Row: Equatable, Sendable {
        var tab: WizardSettingsTab
        /// The row's label, as the tab shows it.
        var label: String
    }

    /// The rows the video on the preview brings.
    struct Shown: Equatable, Sendable {
        /// Without a video the tabs hold only the reel's own rows.
        var video = true
        var nameTags = true
        var strikes = true
        var audio = true
        var bRoll = true
    }

    static let rows: [String: Row] = {
        var rows: [String: Row] = [:]
        func add(_ tab: WizardSettingsTab, _ entries: [(String, [String])]) {
            for (label, keys) in entries { for key in keys { rows[key] = Row(tab: tab, label: label) } }
        }
        add(.picture, [("Canvas", ["renderSettings"]), ("Framing", ["framing"]), ("Effect", ["lookPreset"]),
                       ("Transition", ["transitionChoice"])])
        add(.audio, [("Cut fillers", ["removeFillerWords"]), ("Mute source audio", ["muteSource"]), ("Music", ["useMusic"]),
                     ("Track", ["musicTrack"]), ("Dub", RecipeDiff.dubSourceKeys), ("Lip sync", ["lipSync"]),
                     ("Keep room sound", ["dubRoomSound"]), ("Match the conversation", ["dubContext"]),
                     ("Expressive voices", ["dubExpressive"]), ("Speed", ["reelSpeed"])])
        add(.overlays, [("Headline", ["includeHeadline"]), ("Headline design", ["headlineOverlayTemplate"]),
                        ("Overlay", ["fixedOverlayEnabled"]), ("Overlay design", ["fixedOverlayTemplate"]),
                        ("Captions", ["addCaptions"]), ("Caption position", ["captionPosition"]),
                        ("Caption style", ["captionStyleID"]), ("Name tags", ["nameTags"]),
                        ("Safe area only", ["safe_area_only"]), ("Watermark", ["includeWatermark"]),
                        ("Watermark design", ["watermarkOverlayTemplate"]), ("Watermark opacity", ["watermarkOpacity"]),
                        ("Action overlays", ["strikeHighlights"]), ("Highlight style", ["strikeHighlightStyle"]),
                        ("Pause on contact", ["strikeImpactFreeze", "strikeSlowMotion", "strikeFlash", "pauseOnContact",
                                              "pauseOnContactSeconds", "slowIntoContact", "slowIntoContactStrength", "flashOnContact"]),
                        ("Drawings", ["drawnPauses"]), ("Allowed overlap", ["avoidToleranceSeconds"])])
        add(.package, [("Length", ["targetDurationSeconds"]), ("End card", ["includeOutro"]),
                       ("Intro video", ["includeIntroBumper"]), ("Outro video", ["includeOutroBumper"]),
                       ("Intro bumper", ["introBumperLibraryPath"]), ("Outro bumper", ["outroBumperLibraryPath"]),
                       ("Include B-roll", ["useBRoll"])])
        return rows
    }()

    /// Settings with a control inside another row's group, for the Edit link only.
    private static let grouped: [String: WizardSettingsTab] = [
        "headlineStart": .overlays, "headlineDuration": .overlays, "fixedOverlayStart": .overlays,
        "fixedOverlayDuration": .overlays, "fixedOverlayTextsJoined": .overlays, "fixedOverlayEdits": .overlays,
        "speakerCaptionStyles": .overlays, "speakerCaptionPositions": .overlays, "nameTagStyleID": .overlays,
        "safe_area_platforms": .overlays, "avoidCaptions": .overlays, "avoidNameTags": .overlays,
        "avoidOverlays": .overlays, "avoidStats": .overlays,
    ]

    /// The reel's own rows, there without a video.
    private static let reelKeys: Set<String> = ["targetDurationSeconds", "includeOutro"]
    private static let nameTagKeys: Set<String> = ["nameTags", "nameTagStyleID", "avoidNameTags"]
    private static let strikeKeys: Set<String> = [
        "strikeHighlights", "strikeHighlightStyle", "strikeImpactFreeze", "strikeSlowMotion", "strikeFlash", "pauseOnContact",
        "pauseOnContactSeconds", "slowIntoContact", "slowIntoContactStrength", "flashOnContact", "avoidStats",
    ]
    private static let audioKeys: Set<String> = ["useMusic", "musicTrack", "muteSource"]

    /// The tab that changes `key`; nil when no tab has a control for it, or
    /// not for the video on the preview.
    static func tab(_ key: String, shown: Shown) -> WizardSettingsTab? {
        if !shown.video, !reelKeys.contains(key) { return nil }
        if !shown.nameTags, nameTagKeys.contains(key) { return nil }
        if !shown.strikes, strikeKeys.contains(key) { return nil }
        if !shown.audio, audioKeys.contains(key) { return nil }
        if !shown.bRoll, key == "useBRoll" { return nil }
        return rows[key]?.tab ?? grouped[key]
    }

    /// The settings tabs holding changed values. A position moved on the
    /// picture has no control in a tab, so it counts for its setting's own.
    static func changedTabs(_ changes: RecipeDraft.Changes) -> Set<WizardSettingsTab> {
        Set(changes.settings.map { tab($0, shown: .init()) ?? RecipeFields.field($0).tab })
    }

    enum Mark: Equatable, Sendable { case leftOut, asked }

    /// The marks the tabs' rows show, by row label. A row that holds several
    /// settings is left out only when all of them are.
    static func marks(_ draft: RecipeDraft) -> [String: Mark] {
        var marks: [String: Mark] = [:]
        let asked = draft.asked
        for (label, keys) in Dictionary(grouping: draft.fields.keys.filter { rows[$0] != nil }, by: { rows[$0]?.label ?? "" }) {
            if keys.allSatisfy(draft.omitted.contains) { marks[label] = .leftOut }
            else if keys.contains(where: asked.contains) { marks[label] = .asked }
        }
        // The render settings are two rows.
        marks["Quality"] = marks["Canvas"]
        return marks
    }
}
