import Foundation

/// The fixed overlay as Fill with AI reads and writes it, the same in the
/// Full wizard, Express and Nano. The Full wizard adds its per-clip overlay
/// fields (nil elsewhere).
nonisolated struct OverlayFormState: Equatable, Sendable {
    var enabled = false
    var template: String?
    var texts: [String] = []
    var start: Double = 0
    /// Nil: the whole video.
    var duration: Double?
    /// A dragged or chosen centre (`custom:x,y`); nil as designed.
    var position: String?
    /// The design's hand placements (`OverlayEdits.joined`); cleared when the
    /// design changes, since they no longer fit.
    var edits = ""
    /// Full wizard only; "" is Automatic, nil when the form has no such field.
    var clipStyle: String?
    var clipAnimation: String?
    var clipPlacement: String?
}

/// The fields Fill with AI offers and where each form keeps them. Labels
/// are `RecipeFields`' Overlays labels.
nonisolated enum OverlayFieldCatalog {
    static let enabledKey = "fixedOverlayEnabled"
    static let templateKey = "fixedOverlayTemplate"
    static let startKey = "fixedOverlayStart"
    static let durationKey = "fixedOverlayDuration"
    static let positionKey = "fixedOverlayPosition"
    static let clipStyleKey = "overlayStyle"
    static let clipAnimationKey = "overlayAnimation"
    static let clipPlacementKey = "overlayPlacement"
    static func textKey(_ index: Int) -> String { "fixedOverlayText\(index + 1)" }
    static let textLimit = 80
    static let automatic = "automatic"

    /// Named positions: the design's centre at this height, horizontally centred.
    static let positions: [(key: String, label: String, y: Double?)] = [
        ("designed", "As designed", nil), ("top", "Top", 0.15), ("upper", "Upper third", 0.3),
        ("middle", "Middle", 0.5), ("lower", "Lower third", 0.67), ("bottom", "Bottom", 0.82),
    ]
    static let customPosition = "custom"

    private static func label(_ key: String) -> String { RecipeFields.field(key).label }

    /// The design the form shows: the chosen one, else the first.
    static func design(_ state: OverlayFormState, templates: [OverlayTemplate]) -> OverlayTemplate? {
        OverlayTextFill.template(named: state.template, in: templates) ?? templates.first
    }

    static func designs(_ templates: [OverlayTemplate]) -> [OverlayFormFill.Design] {
        templates.map {
            .init(name: $0.name, examples: WizardFixedOverlay.dynamicTexts(in: $0.composition),
                  hints: WizardFixedOverlay.dynamicHints(in: $0.composition))
        }
    }

    // MARK: Fields and values

    /// `templates` are the designs with content (saved and built-in).
    /// `showsClipStyle`: the Full form shows its style picker (no per-clip template pinned).
    static func fields(_ state: OverlayFormState, templates: [OverlayTemplate],
                       showsClipStyle: Bool = true) -> [OverlayFormFill.Field] {
        let current = values(state, templates: templates)
        var fields: [OverlayFormFill.Field] = []
        var enabled = OverlayFormFill.Field(enabledKey, label(enabledKey), .bool)
        enabled.startsTicked = false
        fields.append(enabled)
        if !templates.isEmpty {
            var template = OverlayFormFill.Field(templateKey, label(templateKey), .choice(templates.map(\.name)))
            template.startsTicked = OverlayTextFill.template(named: state.template, in: templates) == nil
            fields.append(template)
        }
        if let chosen = design(state, templates: templates) {
            let items = WizardFixedOverlay.dynamicTextItems(in: chosen.composition)
            for (index, item) in items.enumerated() {
                var text = OverlayFormFill.Field(textKey(index), items.count == 1 ? label(OverlayTextFill.textsKey)
                                                 : "\(label(OverlayTextFill.textsKey)) \(index + 1)",
                                                 .text(maxLength: textLimit))
                text.example = item.text
                text.hint = item.hint
                let now = current[text.key] ?? ""
                text.startsTicked = now.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || now == item.text
                fields.append(text)
            }
        }
        var start = OverlayFormFill.Field(startKey, label(startKey), .seconds(0...600))
        start.note = "When the overlay appears."
        start.startsTicked = state.start == 0
        var duration = OverlayFormFill.Field(durationKey, label(durationKey), .seconds(0...600), choiceLabels: ["0": "Whole video"])
        duration.note = "How long it stays on screen."
        duration.startsTicked = state.duration == nil
        var position = OverlayFormFill.Field(positionKey, label(positionKey), .choice(positions.map(\.key)),
                                             choiceLabels: Dictionary(uniqueKeysWithValues: positions.map { ($0.key, $0.label) })
                                                .merging([customPosition: "Custom (dragged)"]) { a, _ in a })
        position.note = "Where the whole design sits; keep clear of the speaker's face."
        position.startsTicked = state.position == nil
        fields += [start, duration, position]
        func clip(_ key: String, _ label: String, _ values: [String], _ value: String?) {
            guard let value else { return }
            var field = OverlayFormFill.Field(key, label, .choice([automatic] + values), choiceLabels: [automatic: "Automatic"])
            field.fixedOverlay = false
            field.note = "Per-clip headline text, not the fixed overlay."
            field.startsTicked = value.isEmpty
            fields.append(field)
        }
        if showsClipStyle { clip(clipStyleKey, "Clip text style", WizardTextStyle.allCases.map(\.rawValue), state.clipStyle) }
        clip(clipAnimationKey, "Clip text animation", WizardTextStyle.animations, state.clipAnimation)
        clip(clipPlacementKey, "Clip text placement", WizardTextStyle.placements, state.clipPlacement)
        return fields
    }

    /// The form's values in the fields' string shape.
    static func values(_ state: OverlayFormState, templates: [OverlayTemplate]) -> OverlayFormFill.Values {
        var values: OverlayFormFill.Values = [
            enabledKey: state.enabled ? AssistantSetting.true : AssistantSetting.false,
            templateKey: OverlayTextFill.template(named: state.template, in: templates)?.name ?? "",
            startKey: OverlayFormFill.format(state.start),
            durationKey: OverlayFormFill.format(state.duration ?? 0),
            positionKey: positionValue(state.position),
        ]
        if let chosen = design(state, templates: templates) {
            let design = WizardFixedOverlay.dynamicTexts(in: chosen.composition)
            let sameDesign = OverlayTextFill.template(named: state.template, in: templates)?.name == chosen.name
            for index in design.indices {
                values[textKey(index)] = (sameDesign ? state.texts[safe: index] : nil) ?? design[index]
            }
        }
        if let style = state.clipStyle { values[clipStyleKey] = style.isEmpty ? automatic : style }
        if let animation = state.clipAnimation { values[clipAnimationKey] = animation.isEmpty ? automatic : animation }
        if let placement = state.clipPlacement { values[clipPlacementKey] = placement.isEmpty ? automatic : placement }
        return values
    }

    static func positionValue(_ stored: String?) -> String {
        guard let custom = CustomPosition(stored) else { return positions[0].key }
        return positions.first { entry in
            entry.y.map { abs($0 - custom.y) < 0.005 && abs(custom.x - 0.5) < 0.005 } ?? false
        }?.key ?? customPosition
    }

    /// The state with `values` written in. A new design starts from its own
    /// words and drops the old design's hand placements; fixed-overlay
    /// fields turn an overlay that is off on, unless `values` says otherwise.
    static func applying(_ values: OverlayFormFill.Values, to state: OverlayFormState,
                         templates: [OverlayTemplate]) -> OverlayFormState {
        var next = state
        let fixedKeys = values.keys.filter { $0 != enabledKey && ![clipStyleKey, clipAnimationKey, clipPlacementKey].contains($0) }
        if let enabled = values[enabledKey] {
            next.enabled = enabled == AssistantSetting.true
        } else if !fixedKeys.isEmpty {
            next.enabled = true
        }
        let before = OverlayTextFill.template(named: state.template, in: templates)
        var chosen = before
        if let name = values[templateKey], let picked = OverlayTextFill.template(named: name, in: templates) { chosen = picked }
        // An overlay turned on needs a design the form will not reset.
        if next.enabled, chosen == nil { chosen = templates.first }
        let textKeys = values.keys.filter { $0.hasPrefix("fixedOverlayText") && $0 != OverlayTextFill.textsKey }
        if let chosen, chosen.name != before?.name || !textKeys.isEmpty || (next.enabled && !state.enabled) {
            let design = WizardFixedOverlay.dynamicTexts(in: chosen.composition)
            var texts = chosen.name == before?.name ? state.texts : design
            if chosen.name != before?.name { next.edits = "" }
            while texts.count < design.count { texts.append(design[texts.count]) }
            texts = Array(texts.prefix(design.count))
            for index in design.indices { if let text = values[textKey(index)] { texts[index] = text } }
            next.template = chosen.name
            next.texts = texts
        }
        if let start = values[startKey].flatMap(Double.init) { next.start = max(0, start) }
        if let duration = values[durationKey].flatMap(Double.init) { next.duration = duration > 0 ? duration : nil }
        if let position = values[positionKey], position != customPosition {
            next.position = positions.first { $0.key == position }?.y.map { CustomPosition(x: 0.5, y: $0).string }
        }
        if let style = values[clipStyleKey], next.clipStyle != nil { next.clipStyle = style == automatic ? "" : style }
        if let animation = values[clipAnimationKey], next.clipAnimation != nil { next.clipAnimation = animation == automatic ? "" : animation }
        if let placement = values[clipPlacementKey], next.clipPlacement != nil { next.clipPlacement = placement == automatic ? "" : placement }
        return next
    }

    // MARK: Express (`MiniWizardSettings`)

    static func state(mini settings: MiniWizardSettings) -> OverlayFormState {
        OverlayFormState(enabled: settings.overlay, template: settings.overlayTemplate, texts: settings.overlayTexts,
                         start: settings.overlayStart, duration: settings.overlayDuration, position: settings.overlayPosition,
                         edits: settings.overlayEdits.joined)
    }

    static func write(_ state: OverlayFormState, to settings: inout MiniWizardSettings) {
        settings.overlay = state.enabled
        settings.overlayTemplate = state.template
        settings.overlayTexts = state.texts
        settings.overlayStart = state.start
        settings.overlayDuration = state.duration
        settings.overlayPosition = state.position
        settings.overlayEdits = OverlayEdits.split(state.edits)
    }

    // MARK: Nano (`NanoSettings.fields`, the Full wizard's recipe shape)

    static func state(nano fields: [String: JSONSetting]) -> OverlayFormState {
        OverlayFormState(enabled: fields[enabledKey]?.bool ?? false,
                         template: fields[templateKey]?.string.flatMap { $0.isEmpty ? nil : $0 },
                         texts: WizardExpressExtras.splitTexts(fields[OverlayTextFill.textsKey]?.string),
                         start: max(0, fields[startKey]?.number ?? 0),
                         duration: fields[durationKey]?.number.flatMap { $0 > 0 ? $0 : nil },
                         position: fields[positionKey]?.string.flatMap { CustomPosition.isCustom($0) ? $0 : nil },
                         edits: fields["fixedOverlayEdits"]?.string ?? "")
    }

    /// One patch for `WizardPresetBridge.overlaying`.
    static func nanoPatch(_ state: OverlayFormState) -> [String: JSONSetting] {
        var patch: [String: JSONSetting] = [
            enabledKey: .bool(state.enabled),
            templateKey: state.template.map(JSONSetting.string) ?? .null,
            OverlayTextFill.textsKey: state.texts.isEmpty ? .null : .string(WizardExpressExtras.joinedTexts(state.texts)),
            startKey: .number(state.start),
            durationKey: state.duration.map(JSONSetting.number) ?? .null,
            positionKey: state.position.map(JSONSetting.string) ?? .null,
        ]
        patch["fixedOverlayEdits"] = state.edits.isEmpty ? .null : .string(state.edits)
        return patch
    }

    // MARK: Full wizard (`wizard.*` defaults behind its @AppStorage)

    static func state(defaults: UserDefaults, perClip: Bool) -> OverlayFormState {
        var state = OverlayFormState(
            enabled: defaults.bool(forKey: WizardExpressExtras.overlayEnabledKey),
            template: defaults.string(forKey: WizardExpressExtras.overlayTemplateKey).flatMap { $0.isEmpty ? nil : $0 },
            texts: WizardExpressExtras.splitTexts(defaults.string(forKey: WizardExpressExtras.overlayTextsKey)),
            start: max(0, defaults.double(forKey: WizardExpressExtras.overlayStartKey)),
            duration: { let value = defaults.double(forKey: WizardExpressExtras.overlayDurationKey); return value > 0 ? value : nil }(),
            position: defaults.string(forKey: WizardExpressExtras.overlayPositionKey).flatMap { CustomPosition.isCustom($0) ? $0 : nil },
            edits: defaults.string(forKey: WizardExpressExtras.overlayEditsKey) ?? "")
        if perClip {
            state.clipStyle = defaults.string(forKey: fullClipStyleKey) ?? ""
            state.clipAnimation = defaults.string(forKey: fullClipAnimationKey) ?? ""
            state.clipPlacement = defaults.string(forKey: fullClipPlacementKey) ?? ""
        }
        return state
    }

    static let fullClipStyleKey = "wizard.overlayStyle"
    static let fullClipAnimationKey = "wizard.overlayAnimation"
    static let fullClipPlacementKey = "wizard.overlayPlacement"

    static func write(_ state: OverlayFormState, to defaults: UserDefaults) {
        defaults.set(state.enabled, forKey: WizardExpressExtras.overlayEnabledKey)
        defaults.set(state.template ?? "", forKey: WizardExpressExtras.overlayTemplateKey)
        defaults.set(WizardExpressExtras.joinedTexts(state.texts), forKey: WizardExpressExtras.overlayTextsKey)
        defaults.set(state.start, forKey: WizardExpressExtras.overlayStartKey)
        defaults.set(state.duration ?? 0, forKey: WizardExpressExtras.overlayDurationKey)
        defaults.set(state.position ?? "", forKey: WizardExpressExtras.overlayPositionKey)
        defaults.set(state.edits, forKey: WizardExpressExtras.overlayEditsKey)
        if let style = state.clipStyle { defaults.set(style, forKey: fullClipStyleKey) }
        if let animation = state.clipAnimation { defaults.set(animation, forKey: fullClipAnimationKey) }
        if let placement = state.clipPlacement { defaults.set(placement, forKey: fullClipPlacementKey) }
    }
}

// MARK: Fill with AI review

extension OverlayFieldCatalog {
    static func isTextKey(_ key: String) -> Bool {
        key.hasPrefix("fixedOverlayText") && key != OverlayTextFill.textsKey
    }

    /// The design in use has no text slots, so the form has no words to
    /// tick: a new design asked for brings its words with it.
    static func designHasNoSlots(_ state: OverlayFormState, templates: [OverlayTemplate]) -> Bool {
        guard let design = design(state, templates: templates) else { return true }
        return WizardFixedOverlay.dynamicTexts(in: design.composition).isEmpty
    }

    /// The design is asked for together with its words: they are asked
    /// with it, or the design in use has none to ask (`state` given).
    static func asksNewDesignWords(asked: [OverlayFormFill.Field], state: OverlayFormState?,
                                   templates: [OverlayTemplate]) -> Bool {
        guard asked.contains(where: { $0.key == templateKey }) else { return false }
        if asked.contains(where: { isTextKey($0.key) }) { return true }
        return state.map { designHasNoSlots($0, templates: templates) } ?? false
    }

    /// The fields a reply is read for: the asked ones and, when the design
    /// and its words are asked together (or the design in use has no words,
    /// `state` given), every slot any design has, because the words for a
    /// new design are that design's slots in order.
    static func parseFields(asked: [OverlayFormFill.Field], templates: [OverlayTemplate],
                            state: OverlayFormState? = nil) -> [OverlayFormFill.Field] {
        guard asksNewDesignWords(asked: asked, state: state, templates: templates) else { return asked }
        let most = templates.map { WizardFixedOverlay.dynamicTexts(in: $0.composition).count }.max() ?? 0
        var result = asked
        for index in 0..<most where !result.contains(where: { $0.key == textKey(index) }) {
            result.append(OverlayFormFill.Field(textKey(index), "\(label(OverlayTextFill.textsKey)) \(index + 1)",
                                                .text(maxLength: textLimit)))
        }
        return result
    }

    /// The design a review changes to when `template` (the ticked proposal)
    /// names another than the form's; nil when the design stays.
    static func newDesign(template: String?, state: OverlayFormState, templates: [OverlayTemplate]) -> OverlayTemplate? {
        guard let picked = OverlayTextFill.template(named: template, in: templates) else { return nil }
        return picked.name == OverlayTextFill.template(named: state.template, in: templates)?.name ? nil : picked
    }

    /// The rows a review shows: the asked fields, with the text rows those
    /// of `newDesign` when one is coming in, so its words are its own slots.
    static func reviewFields(asked: [OverlayFormFill.Field], newDesign: OverlayTemplate?, state: OverlayFormState,
                             templates: [OverlayTemplate], showsClipStyle: Bool) -> [OverlayFormFill.Field] {
        guard let newDesign else { return asked }
        // The slots go where the asked words were, else (the design in use
        // has none) right after the design row.
        let at: Int
        if let text = asked.firstIndex(where: { isTextKey($0.key) }) {
            at = asked[..<text].filter { !isTextKey($0.key) }.count
        } else if let design = asked.firstIndex(where: { $0.key == templateKey }), designHasNoSlots(state, templates: templates) {
            at = design + 1
        } else {
            return asked
        }
        var next = state
        next.template = newDesign.name
        let slots = fields(next, templates: templates, showsClipStyle: showsClipStyle).filter { isTextKey($0.key) }
        var result = asked.filter { !isTextKey($0.key) }
        result.insert(contentsOf: slots, at: at)
        return result
    }

    /// A proposal changes the form when it differs from now, or when it is
    /// a word for a design coming in (which otherwise starts from its examples).
    static func changes(_ key: String, proposal: String?, current: OverlayFormFill.Values, newDesign: Bool) -> Bool {
        guard let proposal else { return false }
        return proposal != current[key] || (newDesign && isTextKey(key))
    }
}
