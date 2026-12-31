import Foundation

/// Labels and tabs for the settings a recipe can hold, matching the words
/// the wizards' Settings tabs use. Unknown keys get a readable label from
/// their name, so a field added later still lists sensibly.
nonisolated enum RecipeFields {
    struct Field: Sendable, Equatable {
        var label: String
        var tab: WizardSettingsTab
    }

    static let catalog: [String: Field] = {
        var fields: [String: Field] = [:]
        func add(_ tab: WizardSettingsTab, _ entries: [(String, String)]) {
            for (key, label) in entries { fields[key] = Field(label: label, tab: tab) }
        }
        add(.picture, [
            ("renderSettings", "Format"), ("pacing", "Pacing"), ("renderSettings.preset", "Format"), ("renderSettings.quality", "Quality"),
            ("formatPreset", "Reel type"), ("framing", "Framing"), ("podcastFraming", "Framing"),
            ("highlightFraming", "Framing"), ("cameraFocus", "Camera focus"), ("interviewZoom", "Zoom"),
            ("interviewZoomMoves", "Zoom moves"), ("interviewCuts", "Cuts between speakers"),
            ("interviewPunchIn", "Punch-in"), ("lookPreset", "Look"), ("lookIntensity", "Look strength"),
            ("transitionChoice", "Transitions"), ("aiModels", "AI models"), ("useBRoll", "B-roll"), ("safe_area_only", "Safe area only"),
            ("safe_area_platforms", "Safe area platforms"), ("targetDurationSeconds", "Length"),
            ("strikeHighlights", "Strike highlights"), ("strikeHighlightStyle", "Highlight style"),
            ("strikeImpactFreeze", "Impact freeze"), ("strikeSlowMotion", "Slow into contact"),
            ("strikeFlash", "Flash on contact"), ("slowIntoContact", "Slow into contact"),
            ("slowIntoContactStrength", "Slow-motion strength"), ("flashOnContact", "Flash on contact"),
            ("pauseOnContact", "Pause on contact"), ("pauseOnContactSeconds", "Pause length"),
            ("drawnPauses", "Drawn pauses"), ("removeFillerWords", "Remove filler words"),
            ("trimEdges", "Trim silent edges"),
        ])
        add(.audio, [
            ("useMusic", "Music"), ("musicTrack", "Music track"), ("muteSource", "Mute source audio"),
            ("dub", "Dub"), ("dubLanguage", "Dub language"), ("miniDubLanguage", "Dub language"),
            ("dubLanguages", "Dub languages"), ("dubLanguagesFrom", "Dub languages from"),
            ("lipSync", "Lip sync"), ("dubRoomSound", "Keep room sound"),
            ("dubContext", "Match the conversation"), ("dubExpressive", "Expressive voices"), ("reelSpeed", "Speed"), ("voiceOverBedLevel", "Voice-over bed level"),
            ("voiceOverLevel", "Video sound under voice"), ("voiceOverInclude", "Voice over in the reel"),
            ("overlayTextLanguage", "Overlay text in dubs"),
        ])
        add(.overlays, [
            ("addCaptions", "Captions"), ("captionStyleID", "Caption style"), ("captionPosition", "Caption position"),
            ("speakerCaptionPositions", "Caption position per speaker"),
            ("speakerCaptionStyles", "Caption style per speaker"),
            ("nameTags", "Name tags"), ("nameTagContent", "Name tag text"), ("nameTagStyle", "Name tag style"),
            ("nameTagStyleID", "Name tag style"), ("nameTagPosition", "Name tag position"),
            ("nameTagPlacement", "Name tag position"), ("headlinePosition", "Headline position"),
            ("watermarkPosition", "Watermark position"),
            ("headlineOverlayTemplate", "Headline design"), ("headlineStart", "Headline start"),
            ("headlineDuration", "Headline length"),
            ("enableTextOverlays", "Headlines"), ("includeHeadline", "Headline"),
            ("fixedOverlayEnabled", "Text overlay"), ("fixedOverlayTemplate", "Overlay design"),
            ("fixedOverlayStart", "Overlay start"), ("fixedOverlayDuration", "Overlay length"),
            ("fixedOverlayTextsJoined", "Overlay text"), ("fixedOverlayPosition", "Overlay position"),
            ("fixedOverlayEdits", "Overlay edits"), ("fixedOverlayAvoidOverlap", "Avoid overlaps"),
            ("avoidCaptions", "Captions avoid text and faces"), ("avoidNameTags", "Name tags avoid text and faces"),
            ("avoidOverlays", "Overlay avoids text and faces"), ("avoidTitle", "Title avoids text and faces"),
            ("avoidStats", "Stats avoid text and faces"), ("avoidToleranceSeconds", "Allowed overlap"),
            ("includeWatermark", "Watermark"),
            ("watermarkOverlayTemplate", "Watermark design"), ("watermarkOpacity", "Watermark opacity"),
        ])
        add(.package, [
            ("includeIntroBumper", "Intro video"), ("includeOutroBumper", "Outro video"),
            ("introBumperLibraryPath", "Intro clip"), ("outroBumperLibraryPath", "Outro clip"),
            ("includeOutro", "End card"), ("critiqueLoop", "Critique"), ("critiqueMaxVersions", "Critique attempts"),
            ("critiqueTargetScore", "Critique target"), ("aiInstructions", "AI instructions"),
            ("workflow", "Review"), ("outputMode", "Output"),
        ])
        return fields
    }()

    static func field(_ key: String) -> Field {
        if let field = catalog[key] { return field }
        if key.hasPrefix("pacing.") { return Field(label: "Pacing: " + readable(String(key.dropFirst(7))), tab: .picture) }
        if key.hasPrefix("renderSettings.") { return Field(label: readable(String(key.dropFirst(15))), tab: .picture) }
        return Field(label: readable(key), tab: .package)
    }

    /// "captionStyleID" → "Caption style id", "safe_area_only" → "Safe area only".
    static func readable(_ key: String) -> String {
        var words: [String] = []
        var current = ""
        for character in key {
            if character == "_" || character == "." {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else if character.isUppercase, !current.isEmpty, current.last?.isUppercase == false {
                words.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        let sentence = words.map { $0.lowercased() }.joined(separator: " ")
        return sentence.prefix(1).uppercased() + sentence.dropFirst()
    }

    /// Whether a field can be left open each run: the shelf has a control
    /// for a switch, a number, the length, and a few free texts only.
    static func askable(_ key: String, _ value: JSONSetting?) -> Bool {
        if key == "targetDurationSeconds" { return true }
        // Half of one control (captions and headlines, branding, audio, or an
        // Express copy of a Full answer) cannot be left open.
        if RecipeDiff.choiceGroup(key).count > 1 { return false }
        switch value {
        case .bool?, .number?: return true
        case .string?: return ["aiInstructions", "fixedOverlayTextsJoined"].contains(key)
        default: return false
        }
    }

    /// Every choice inside a recipe's Framing, as label and value, for the
    /// rows listed under it: the ones its kind of framing uses, defaults
    /// shown as the value they stand for.
    static func framingDetails(_ value: JSONSetting?) -> [(label: String, value: String)] {
        guard let value, let framing: Framing = value.decodeValue() ?? value.string.flatMap(Framing.split) else { return [] }
        func seconds(_ number: Double) -> String { number.formatted(.number.precision(.fractionLength(0...1))) + " s" }
        func percent(_ number: Double) -> String { (number * 100).formatted(.number.precision(.fractionLength(0))) + "%" }
        var rows: [(String, String)] = []
        switch framing.subject {
        case .speakerFocus:
            let shot = framing.speakerShot.flatMap { Framing.speakerShots.contains($0) ? $0 : nil }
            rows.append(("Shot", shot?.name ?? "Auto"))
            if shot == nil || shot == .talker {
                rows.append(("Max continuous shot", seconds(framing.talkerMaxShot ?? TalkerShotPlanning.maxShot)))
                rows.append(("Min continuous shot", seconds(framing.talkerMinShot ?? TalkerShotPlanning.minShot)))
            }
        case .vipFocus:
            rows.append(("Cutaway length", seconds(framing.vipShow ?? 2)))
            rows.append(("Talker holds for", seconds(framing.vipStretch ?? 8)))
            rows.append(("Wait for the sentence", framing.vipSentences == true ? "On" : "Off"))
        case .centerStage:
            rows.append(("People", framing.people == .vips ? "VIPs only" : "Everyone"))
        case .layout:
            rows.append(("Layout", framing.layout ?? "Automatic"))
            rows.append(("Full-screen breaks", framing.layoutBreaks == true ? "On" : "Off"))
            if framing.layoutBreaks == true {
                rows.append(("Layout between breaks", seconds(framing.layoutBreakSplit ?? LayoutBreaks.defaultSplit)))
                rows.append(("Full-screen break", seconds(framing.layoutBreakFull ?? LayoutBreaks.defaultFull)))
            }
        case .auto, .original:
            break
        }
        if let vips = framing.vips { rows.append(("VIPs", vips.isEmpty ? "None" : "\(vips.count) chosen")) }
        if framing.pullBack > 0 { rows.append(("Pull back", percent(framing.pullBack))) }
        if framing.moves == .cuts { rows.append(("Moves", "Cuts")) }
        rows.append(("Camera", framing.steady == true ? "Reduce camera motion" : "Fixed crop"))
        rows.append(("Fit", framing.fit == .blurredFill ? "Blurred fill" : "Fill"))
        if framing.fit == .blurredFill { rows.append(("Blur", percent(framing.blur))) }
        if let frame = framing.focusFrame {
            let zoom = 1 / max(0.01, max(frame.wFrac, frame.hFrac))
            rows.append(("Focus frame", "Custom · " + zoom.formatted(.number.precision(.fractionLength(1))) + "×"))
        } else {
            rows.append(("Focus frame", "Full source"))
        }
        return rows
    }

    /// Keys older recipes may still hold that no longer change a reel: never
    /// listed, compared or saved. `captionLanguage`: captions follow the
    /// language spoken in each version (user rule 2026-12-15).
    static let retiredKeys: Set<String> = ["captionLanguage", "fixedOverlayAvoidOverlap"]

    /// Nested objects that hold several independent choices, diffed per entry.
    static let flattenedObjects: Set<String> = ["renderSettings", "pacing"]

    /// One entry per choice: `renderSettings` and `pacing` split into their
    /// fields, everything else as is.
    static func flattened(_ settings: [String: JSONSetting]) -> [String: JSONSetting] {
        var result: [String: JSONSetting] = [:]
        for (key, value) in settings where !retiredKeys.contains(key) {
            // Recipes saved before 1.173's fix stored "no length" as 0.
            if key == "fixedOverlayDuration" || key == "targetDurationSeconds", let number = value.number, number <= 0 {
                result[key] = .null
                continue
            }
            // Framing is stored as joined JSON text or as an object; compare one shape.
            if key == "framing", let text = value.string, let framing = Framing.split(text) {
                result[key] = JSONSetting.dictionaryValue(framing)
                continue
            }
            if flattenedObjects.contains(key), case .object(let fields) = value {
                for (field, inner) in fields { result["\(key).\(field)"] = inner }
            } else {
                result[key] = value
            }
        }
        // Only the render size and quality describe a recipe (with the custom
        // size or CRF when they are Custom); the rest of RenderSettings
        // follows them or is per-Mac.
        var kept: Set<String> = ["renderSettings.preset", "renderSettings.quality"]
        if result["renderSettings.preset"] == .string("custom") { kept.formUnion(["renderSettings.customWidth", "renderSettings.customHeight"]) }
        if result["renderSettings.quality"] == .string("custom") { kept.insert("renderSettings.customCRF") }
        return result.filter { !$0.key.hasPrefix("renderSettings.") || kept.contains($0.key) }
    }

    /// A compared value back in the shape the wizards store: framing is
    /// compared as an object and stored as joined JSON text.
    static func storedShape(_ key: String, _ value: JSONSetting) -> JSONSetting {
        if key == "framing", let framing: Framing = value.decodeValue() ?? value.string.flatMap(Framing.split) {
            return .string(framing.joined)
        }
        return value
    }

    /// Keys to list, one per control: an Express copy of a Full answer that
    /// shows under the same label as another key of its group is left out
    /// (Dub language is stored as `dubLanguage` and Express's `miniDubLanguage`).
    static func shownKeys(_ keys: some Collection<String>) -> [String] {
        let copies = Set(WizardPresetBridge.expressMirrors.values.joined())
        var seen: Set<String> = []
        var shown: [String] = []
        // Full keys first, so the copy is the one left out.
        for key in keys.filter({ !retiredKeys.contains($0) })
            .sorted(by: { (copies.contains($0) ? 1 : 0, $0) < (copies.contains($1) ? 1 : 0, $1) }) {
            let group = RecipeDiff.choiceGroup(key)
            guard group.count > 1, RecipeDiff.linkedKeys[key] == nil else { shown.append(key); continue }
            let identity = group[0] + "|" + field(key).label
            guard seen.insert(identity).inserted else { continue }
            shown.append(key)
        }
        return shown
    }

    /// Names for the ids a recipe stores, keyed "key=id" for `display`:
    /// the profile's caption and name tag styles.
    static func names(profile: BrandProfile) -> [String: String] {
        var names: [String: String] = [:]
        // A built-in look a starter names by id reads as its name before the profile has it.
        let builtIn = CaptionPresets.talkingHeadPreset
        names["captionStyleID=\(builtIn.id.uuidString)"] = builtIn.name
        for style in profile.captionStyles ?? [] { names["captionStyleID=\(style.id.uuidString)"] = style.name }
        for style in profile.tagStyles ?? [] { names["nameTagStyleID=\(style.id.uuidString)"] = style.name }
        return names
    }

    /// A short human value: "On", "Off", "9:16 · 1080p", "30 s", or the text.
    /// Never an id: one with no name in `names` shows as a style not in this profile.
    static func display(_ value: JSONSetting?, key: String, names: [String: String] = [:]) -> String {
        guard let value else { return "Not set" }
        if key == WizardPresetBridge.dubLanguagesFromKey {
            return LanguageTarget.followsProject(value.string) ? "Project's languages" : "Fixed list"
        }
        if key == "framing" {
            return RecipeDescription.framingWord(["framing": value])?.capitalizedFirstLetter ?? "Automatic"
        }
        switch value {
        case .null:
            if key == "fixedOverlayDuration" || key == "headlineDuration" { return "Whole video" }
            if key == "headlineOverlayTemplate" { return "Built-in" }
            if key == "targetDurationSeconds" { return "Automatic" }
            if key == "reelSpeed" { return ReelSpeed.label(nil) }
            return key == "addCaptions" || key == "enableTextOverlays" ? "Automatic" : "Default"
        case .bool(let flag): return flag ? "On" : "Off"
        case .number(let number):
            if key == "reelSpeed" { return ReelSpeed.label(number) }
            if key == "targetDurationSeconds" { return number <= 0 ? "Automatic" : "\(Int(number)) s" }
            if key == "fixedOverlayDuration" || key == "headlineDuration", number <= 0 { return "Whole video" }
            if key == "strikeImpactFreeze" || key.hasSuffix("Seconds") || key.hasSuffix("Duration") || key.hasSuffix("Start") {
                return number.formatted(.number.precision(.fractionLength(0...1))) + " s"
            }
            if key.hasSuffix("Opacity") || key == "interviewZoom" || key == "lookIntensity" || key == "voiceOverLevel" {
                return (number * 100).formatted(.number.precision(.fractionLength(0))) + "%"
            }
            return number.formatted(.number.precision(.fractionLength(0...2)))
        case .string(let text):
            if text.isEmpty { return key.lowercased().contains("dub") ? "Off" : "None" }
            if key == "renderSettings.preset", let preset = RenderPreset(rawValue: text) { return preset.label }
            if key == "renderSettings.quality" { return text.capitalized }
            if key == "formatPreset" { return ReelRecipe.recipe(id: text)?.title ?? text }
            if key == "transitionChoice" { return text == "cut" ? "Hard cuts" : WizardPlanRules.transitionChoiceTitle(text) }
            if key == "overlayTextLanguage" { return text == "original" ? "Original" : "Translated" }
            if let name = names["\(key)=\(text)"] ?? names["\(key)=\(text.uppercased())"] { return name }
            if UUID(uuidString: text) != nil {
                return key.hasSuffix("StyleID") ? "Style not in this profile" : "Not in this profile"
            }
            if text.hasPrefix("custom:") {
                let parts = text.dropFirst("custom:".count).split(separator: ",").compactMap { Double($0) }
                guard parts.count == 2 else { return "Custom" }
                return "Custom · \(Int((parts[0] * 100).rounded()))% across, \(Int((parts[1] * 100).rounded()))% down"
            }
            if key.hasSuffix("LibraryPath") || key.hasSuffix("Template") { return (text as NSString).lastPathComponent }
            if key == "aiInstructions" { return text.count > 60 ? String(text.prefix(57)) + "…" : text }
            return text
        case .array(let items):
            let parts = items.compactMap(\.string)
            return parts.isEmpty ? "\(items.count) items" : parts.joined(separator: ", ")
        case .object(let fields):
            if fields.isEmpty { return "None" }
            if key == AITaskRouting.key {
                // "Framing: Claude · Opus 5.5"
                return fields.sorted { $0.key < $1.key }.compactMap { task, tag in
                    AITaskRouting.route(tag.string).map {
                        "\(AICatalog.taskLabels[task] ?? task): \(AICatalog.provider($0.provider)?.label ?? $0.provider) · \(AICatalog.modelDisplayName($0.model))"
                    }
                }.joined(separator: "; ")
            }
            if key == "speakerCaptionStyles" || key == "speakerCaptionPositions" {
                // "Speaker 1: PG Caps; Speaker 2: middle"
                return fields.sorted { $0.key < $1.key }.compactMap { slot, value in
                    value.string.map { text in
                        let shown = text == CaptionSpeakerOrder.runStyle ? "Caption style"
                            : names["captionStyleID=\(text)"] ?? names["captionStyleID=\(text.uppercased())"] ?? text
                        return (CaptionSpeakerOrder.ordinal(slot: slot).map { "Speaker \($0)" } ?? slot) + ": " + shown
                    }
                }.joined(separator: "; ")
            }
            return "\(fields.count) choices"
        }
    }
}

extension String {
    nonisolated var capitalizedFirstLetter: String { prefix(1).uppercased() + dropFirst() }
}
