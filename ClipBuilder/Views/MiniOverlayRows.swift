import SwiftUI

/// The Overlays tab of Express's Settings card: overlay design, captions,
/// name tags, safe area, watermark and fight actions, bound to a `MiniWizardSettings`.
/// The rough cut sheet shows the same rows bound to its own copy, so a cut
/// can be checked with them before they reach the page.
struct MiniOverlayRows: View {
    @Environment(AppStore.self) private var store
    @Environment(\.settingsKeptAsGiven) private var keptAsGiven
    @Binding var settings: MiniWizardSettings
    /// The recordings whose speakers the caption and name tag editors list.
    var videoIDs: [Int64]
    /// Podcast and interview footage shows the Name tags rows.
    var showsNameTags: Bool
    var showsStrikeActions: Bool = false

    private var safeAreaPlatforms: Binding<[SocialPlatform]> {
        Binding(get: {
            let selected = settings.safeAreaPlatforms?.compactMap(SocialPlatform.init(rawValue:)) ?? []
            return selected.isEmpty ? store.activeProfile.defaultRenderSettings.platformSafeArea.platforms : selected
        }, set: { settings.safeAreaPlatforms = $0.isEmpty ? nil : $0.map(\.rawValue) })
    }

    @ViewBuilder
    var body: some View {
        overlayRows
        MiniRow("Captions") {
            Toggle("Captions", isOn: $settings.captions)
        }
        if settings.captions {
            MiniDependents {
                MiniRow("Caption position") {
                    // A menu: five segments, one of them "Custom (dragged)", outgrow the control column.
                    CaptionPositionPicker(selection: $settings.captionPosition)
                        .pickerStyle(.menu).fixedSize()
                }
                FormCaption("Auto keeps clear of the platform buttons. Safe area only also keeps explicit positions clear.")
                MiniRow("Caption style") {
                    CaptionStylePicker(selection: $settings.captionStyleID, profile: store.activeProfile)
                }
                CaptionSpeakerStylesEditor(people: nil, videoIDs: videoIDs,
                    runStyleID: settings.captionStyleID, profile: store.activeProfile, positions: $settings.speakerCaptionPositions,
                    styles: $settings.speakerCaptionStyles)
                // Captions are always in the language heard (user rule
                // 2026-12-15); only a dub makes that worth saying.
                if settings.dub {
                    FormCaption("Captions are in the language spoken in each version.")
                }
                avoidRow(.captions)
            }
        }
        if showsNameTags {
            MiniRow("Name tags") {
                HStack {
                    Toggle("Name tags", isOn: $settings.nameTags)
                    if settings.nameTags { MiniModelButton(tasks: ["tag_text"], models: $settings.aiModels) }
                }
            }
            if settings.nameTags {
                MiniDependents {
                    NameTagControls(style: $settings.nameTagStyleID, profile: store.activeProfile,
                                    videoIDs: videoIDs)
                    avoidRow(.nameTags)
                }
            }
        }
        SafeAreaControls(enabled: $settings.safeAreaOnly, platforms: safeAreaPlatforms)
        MiniRow("Watermark") {
            Toggle("Watermark", isOn: $settings.watermark)
        }
        if settings.watermark {
            let templates = overlayTemplates
            MiniDependents {
                if !templates.isEmpty || (keptAsGiven && missingWatermark != nil) {
                    MiniRow("Watermark design") {
                        Picker("Watermark design", selection: Binding(
                            get: {
                                watermarkTemplate(in: templates)?.name ?? (keptAsGiven ? missingWatermark : nil) ?? ""
                            },
                            set: { settings.watermarkOverlay = $0.isEmpty ? nil : $0 })) {
                            Text("Brand logo").lineLimit(1).fixedSize().tag("")
                            // The recipe editor keeps a design this Mac lacks: shown, so any other is a change.
                            if keptAsGiven, let missing = missingWatermark {
                                Text("\(missing) (not on this Mac)").lineLimit(1).fixedSize().tag(missing)
                            }
                            ForEach(templates) { template in
                                Text(template.name).lineLimit(1).fixedSize().tag(template.name)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    .onAppear {
                        // A design that was renamed or removed: really fall back to the logo.
                        if !keptAsGiven, missingWatermark != nil {
                            settings.watermarkOverlay = nil
                        }
                    }
                }
                MiniRow("Watermark opacity") {
                    HStack(spacing: Theme.spaceS) {
                        Slider(value: Binding(
                            get: { settings.effectiveWatermarkOpacity },
                            set: { settings.watermarkOpacity = (($0 * 100).rounded()) / 100 }), in: 0.05...1)
                            .frame(width: 160)
                            .accessibilityLabel("Watermark opacity")
                        Text("\(Int((settings.effectiveWatermarkOpacity * 100).rounded()))%")
                            .monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                FormCaption(settings.watermarkOverlay?.isEmpty == false
                    ? "The overlay renders faded to this strength with no boxes or effects, for the whole video."
                    : "The brand logo sits top-left at this strength.")
                    .lineLimit(nil)
            }
        }
        if showsStrikeActions {
            MiniRow("Action overlays") {
                Toggle("Action overlays", isOn: $settings.resolvedActionOverlays)
                    .lineLimit(1).fixedSize()
            }
            if settings.resolvedActionOverlays {
                MiniDependents { avoidRow(.stats) }
            }
            MiniRow("Highlight style") {
                StrikeHighlightStylePicker(selection: Binding(
                    get: { settings.strikeHighlightStyle ?? "outline" },
                    set: { settings.strikeHighlightStyle = $0 == "outline" ? nil : $0 }),
                    enabled: settings.resolvedActionOverlays)
            }
            MiniRow("Pause on contact") {
                StrikePauseControls(enabled: $settings.resolvedPauseOnContact,
                                    seconds: $settings.resolvedPauseOnContactSeconds,
                                    slowEnabled: $settings.resolvedSlowIntoContact,
                                    strength: $settings.resolvedSlowIntoContactStrength,
                                    flashEnabled: $settings.resolvedFlashOnContact)
            }
        }
        MiniRow("Drawings") {
            Toggle("Drawings", isOn: Binding(get: { settings.drawnPauses != false },
                set: { settings.drawnPauses = $0 }))
                .lineLimit(1).fixedSize().help(TelestratorRequest.drawingsHelp)
        }
        if avoidanceShown {
            MiniRow("Allowed overlap") {
                TextAvoidanceTolerance(values: $settings.textAvoidance)
            }
            FormCaption(TextAvoidanceCopy.caption).lineLimit(nil)
        }
    }

    /// The element's own Avoid text and faces switch, under its settings.
    private func avoidRow(_ kind: TextAvoidanceOptions.Kind) -> some View {
        MiniRow(TextAvoidanceCopy.rowLabel) {
            TextAvoidanceToggle(kind: kind, values: $settings.textAvoidance)
        }
    }

    /// Some element shown here moves clear: the overlap allowance matters.
    /// (Express has no title card.)
    private var avoidanceShown: Bool {
        let values = settings.textAvoidance
        return settings.captions && values.isOn(.captions)
            || showsNameTags && settings.nameTags && values.isOn(.nameTags)
            || settings.overlay && values.isOn(.overlays)
            || showsStrikeActions && settings.resolvedActionOverlays && values.isOn(.stats)
    }

    /// Overlay: a saved template over the finished video, from a chosen
    /// second, for a chosen length or to the end.
    @ViewBuilder
    private var overlayRows: some View {
        let templates = overlayTemplates
        MiniRow("Overlay") {
            HStack(spacing: Theme.spaceS) {
                Toggle("Overlay", isOn: Binding(get: { settings.overlay }, set: { on in
                    // The recipe editor never picks a design on appear: one
                    // switched on with none gets the first here, in the same write.
                    if keptAsGiven, on, (settings.overlayTemplate ?? "").isEmpty || missingOverlay != nil, let first = templates.first {
                        var next = settings
                        next.overlay = true
                        next.overlayTemplate = first.name
                        next.overlayTexts = []
                        next.overlayEdits = OverlayEdits()
                        next.overlayPosition = nil
                        settings = next
                    } else {
                        settings.overlay = on
                    }
                }))
                Spacer(minLength: 0)
                // Fills Express's own reel: not in the recipe editor.
                if !keptAsGiven { fillButton }
            }
        }
        // The recipe editor shows, and can switch off, an overlay this Mac has no design for.
        .disabled(templates.isEmpty && !(keptAsGiven && (settings.overlay || missingOverlay != nil)))
        .overlayFillFlash(form, OverlayFieldCatalog.enabledKey)
        if templates.isEmpty, !(keptAsGiven && settings.overlay && missingOverlay != nil) {
            FormCaption("No overlays yet. Add one in Resources → Overlays.")
                .lineLimit(nil)
        } else if settings.overlay {
            MiniDependents {
                MiniRow("Overlay design") {
                    Picker("Overlay design", selection: Binding(
                        get: { keptAsGiven ? missingOverlay ?? overlaySelection(in: templates) : overlaySelection(in: templates) },
                        set: { selectOverlay($0, in: templates) })) {
                        ForEach(templates) { template in
                            Text(template.name).lineLimit(1).fixedSize().tag(template.name)
                        }
                        if keptAsGiven, let missing = missingOverlay {
                            Text("\(missing) (not on this Mac)").lineLimit(1).fixedSize().tag(missing)
                        }
                    }
                    .pickerStyle(.menu)
                }
                .overlayFillFlash(form, OverlayFieldCatalog.templateKey)
                if keptAsGiven, missingOverlay != nil {
                    // Its texts are unknown here; another design's must not be written over them.
                    FormCaption("This design is not on this Mac, so its texts can't be edited here. They stay as the recipe has them.")
                        .lineLimit(nil)
                } else {
                    overlayTextRows(in: templates)
                }
                MiniRow("Layout") {
                    HStack(spacing: Theme.spaceS) {
                        let edited = !settings.overlayEdits.isEmpty || CustomPosition.isCustom(settings.overlayPosition)
                        Text(edited ? "Custom (dragged)" : "As designed")
                            .lineLimit(1).fixedSize()
                        Button("Reset Layout", systemImage: "arrow.uturn.backward") {
                            settings.overlayEdits = OverlayEdits()
                            settings.overlayPosition = nil
                        }
                        .labelStyle(.iconOnly).controlSize(.small)
                        .disabled(!edited)
                        .help("Put every text and image back where the design has it")
                    }
                }
                .overlayFillFlash(form, OverlayFieldCatalog.positionKey)
                FormCaption("Each text and image of the design is its own object in the preview: drag it to move it, drag its edges to resize it. Text wraps to its box.")
                MiniRow("Starts at") {
                    HStack(spacing: Theme.spaceXS) {
                        TextField("Start", value: $settings.overlayStart, format: .number.precision(.fractionLength(0...1)))
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                            .accessibilityLabel("Overlay start")
                        Text("s").foregroundStyle(.secondary)
                    }
                }
                .overlayFillFlash(form, OverlayFieldCatalog.startKey)
                MiniRow("Duration") {
                    HStack(spacing: Theme.spaceS) {
                        Picker("Duration", selection: Binding(
                            get: { settings.overlayDuration == nil },
                            set: { whole in settings.overlayDuration = whole ? nil : 5 })) {
                            Text("Whole video").lineLimit(1).fixedSize().tag(true)
                            Text("Seconds").lineLimit(1).fixedSize().tag(false)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityLabel("Overlay duration")
                        if settings.overlayDuration != nil {
                            TextField("Seconds", value: Binding(
                                get: { settings.overlayDuration ?? 5 },
                                set: { settings.overlayDuration = max(0, $0) }),
                                format: .number.precision(.fractionLength(0...1)))
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 64)
                                .accessibilityLabel("Overlay seconds")
                            Text("s").foregroundStyle(.secondary)
                        }
                    }
                }
                .overlayFillFlash(form, OverlayFieldCatalog.durationKey)
                FormCaption("The overlay starts this many seconds into the finished video and stays on for the whole video unless you give it a length.")
                    .lineLimit(nil)
                avoidRow(.overlays)
            }
            .onAppear {
                // Kept as given (the recipe editor): never a write on appear.
                guard !keptAsGiven else { return }
                // A remembered design that was renamed or removed falls back to the first one.
                let selected = overlaySelection(in: templates)
                if selected != settings.overlayTemplate { selectOverlay(selected, in: templates) }
                let count = dynamicTexts(of: selected, in: templates).count
                if settings.overlayTexts.count != count { selectOverlay(selected, in: templates) }
            }
        }
    }

    /// One field per text the template lets the AI Wizard replace, prefilled
    /// with the template's own words so the user only edits what should change.
    @ViewBuilder
    private func overlayTextRows(in templates: [OverlayTemplate]) -> some View {
        let composition = templates.first { $0.name == overlaySelection(in: templates) }?.composition ?? OverlayComposition()
        let textIndices = WizardFixedOverlay.dynamicTextIndices(in: composition)
        let items = textIndices.map { composition.texts[$0] }
        let texts = items.map(\.text)
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
            let original = item.text
            let textIndex = textIndices[index]
            MiniRow(texts.count == 1 ? "Text" : "Text \(index + 1)") {
                HStack(spacing: Theme.spaceS) {
                    NewlineTextField(prompt: original, text: Binding(
                        get: { settings.overlayTexts[safe: index] ?? (keptAsGiven ? "" : original) },
                        set: { value in
                            var updated = settings.overlayTexts
                            // The recipe editor: an untouched slot stays blank (filled per
                            // reel), and all blank is no words of the recipe's own.
                            while updated.count < texts.count { updated.append(keptAsGiven ? "" : texts[updated.count]) }
                            updated[index] = value
                            if keptAsGiven, updated.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                                updated = []
                            }
                            settings.overlayTexts = updated
                        }))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 320)
                        .help("Return starts a new line in the overlay")
                        .accessibilityLabel("Overlay text \(index + 1)")
                    OverlayTextAlignmentPicker(alignment: Binding(
                        get: { settings.overlayEdits.texts[safe: textIndex]?.alignment ?? item.alignment },
                        set: { value in
                            settings.overlayEdits.text(textIndex) { $0.alignment = value == item.alignment ? nil : value }
                        }))
                        .accessibilityLabel("Overlay text \(index + 1) alignment")
                    if settings.overlayEdits.texts[safe: textIndex]?.box != nil {
                        Button("Reset placement", systemImage: "arrow.uturn.backward") {
                            settings.overlayEdits.text(textIndex) { $0.box = nil }
                        }
                        .labelStyle(.iconOnly).controlSize(.small)
                        .help("Put this text back where the design has it")
                        .accessibilityLabel("Reset overlay text \(index + 1) placement")
                    }
                }
            }
            .overlayFillFlash(form, OverlayFieldCatalog.textKey(index))
        }
        if !texts.isEmpty {
            if !keptAsGiven, let key = Self.wordsKey(settings: settings, videoIDs: videoIDs, profile: store.activeProfile.profileName) {
                MiniRow("") { OverlayWordsButton(key: key) { settings.overlayTexts = $0 } }
            }
            FormCaption("These words are filled in from the video, and stay as you type them.")
                .lineLimit(nil)
        }
    }

    /// What the overlay's words are filled in for; nil with no overlay or no replaceable words.
    static func wordsKey(settings: MiniWizardSettings, videoIDs: [Int64], profile: String) -> OverlayWords.Key? {
        guard settings.overlay,
              let template = OverlayTextFill.template(named: settings.overlayTemplate, in: OverlayTemplateStore.list()) else { return nil }
        let design = WizardFixedOverlay.dynamicTexts(in: template.composition)
        return design.isEmpty ? nil : .init(profile: profile, template: template.name, design: design, videoIDs: videoIDs)
    }

    private let form = "express"

    /// Fill with AI for the overlay rows; one write of the whole overlay, so
    /// the design and its texts arrive together and `.onAppear` keeps them.
    private var fillButton: some View {
        let recipe = store.activeRecipe(express: true)
        return OverlayFillButton(form: form, state: OverlayFieldCatalog.state(mini: settings), videoIDs: videoIDs,
                                 recipeName: recipe?.name, recipeKind: recipe?.kindsLabel) { state in
            var next = settings
            OverlayFieldCatalog.write(state, to: &next)
            settings = next
        }
    }

    /// The recipe's overlay design when this Mac has none by that name.
    private var missingOverlay: String? {
        guard let name = settings.overlayTemplate?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              !overlayTemplates.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return name
    }

    private var missingWatermark: String? {
        guard let name = settings.watermarkOverlay?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              watermarkTemplate(in: overlayTemplates) == nil else { return nil }
        return name
    }

    /// The chosen watermark design, matched the way the renderer matches it.
    private func watermarkTemplate(in templates: [OverlayTemplate]) -> OverlayTemplate? {
        guard let name = settings.watermarkOverlay?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return templates.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private var overlayTemplates: [OverlayTemplate] {
        OverlayTemplateStore.list().filter { !$0.composition.isEmpty }
    }

    private func overlaySelection(in templates: [OverlayTemplate]) -> String {
        let chosen = settings.overlayTemplate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return templates.first { $0.name.caseInsensitiveCompare(chosen) == .orderedSame }?.name
            ?? templates.first?.name ?? ""
    }

    private func dynamicTexts(of name: String, in templates: [OverlayTemplate]) -> [String] {
        dynamicTextItems(of: name, in: templates).map(\.text)
    }

    private func dynamicTextItems(of name: String, in templates: [OverlayTemplate]) -> [TextOverlayItem] {
        templates.first { $0.name == name }.map { WizardFixedOverlay.dynamicTextItems(in: $0.composition) } ?? []
    }

    /// Choosing a design resets the text fields to that design's own words
    /// and drops the previous design's alignments and resized boxes.
    /// One write. Kept as given (the recipe editor), the design's example
    /// words are not written as the recipe's: they stay per reel.
    private func selectOverlay(_ name: String, in templates: [OverlayTemplate]) {
        var next = settings
        // Another design does not inherit the old one's whole-design spot.
        if name.caseInsensitiveCompare(settings.overlayTemplate ?? "") != .orderedSame { next.overlayPosition = nil }
        next.overlayTemplate = name
        next.overlayTexts = keptAsGiven ? [] : dynamicTexts(of: name, in: templates)
        next.overlayEdits = OverlayEdits()
        settings = next
    }
}

/// Shared by Express, its rough cut sheet, and the full Wizard.
struct StrikePauseControls: View {
    @Binding var enabled: Bool
    @Binding var seconds: Double
    @Binding var slowEnabled: Bool
    @Binding var strength: String
    @Binding var flashEnabled: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.spaceM) { pause; slow; flash }
            VStack(alignment: .leading, spacing: Theme.spaceS) { pause; slow; flash }
        }
    }

    private var slow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.spaceS) { slowToggle; strengthPicker }
            VStack(alignment: .leading, spacing: Theme.spaceXS) { slowToggle; strengthPicker }
        }
    }

    private var slowToggle: some View {
        HStack(spacing: Theme.spaceS) {
            Text("Slow motion into contact").lineLimit(1).fixedSize().accessibilityHidden(true)
            Toggle("Slow motion into contact", isOn: $slowEnabled).labelsHidden().fixedSize()
        }
    }

    @ViewBuilder private var strengthPicker: some View {
        if slowEnabled {
            Picker("Strength", selection: $strength) {
                ForEach(StrikeImpactRules.Strength.allCases, id: \.rawValue) { value in
                    Text(value.label).lineLimit(1).fixedSize().tag(value.rawValue)
                }
            }
            .pickerStyle(.menu).fixedSize().accessibilityLabel("Slow motion strength")
        }
    }

    private var flash: some View {
        HStack(spacing: Theme.spaceS) {
            Text("Flash on contact").lineLimit(1).fixedSize().accessibilityHidden(true)
            Toggle("Flash on contact", isOn: $flashEnabled).labelsHidden().fixedSize()
        }
    }

    private var pause: some View {
        HStack(spacing: Theme.spaceS) {
            Text("Pause on contact").lineLimit(1).fixedSize().accessibilityHidden(true)
            Toggle("Pause on contact", isOn: $enabled)
                .labelsHidden().fixedSize()
            if enabled {
                TextField("Seconds", value: $seconds,
                          format: .number.precision(.fractionLength(1...2)))
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                    .frame(width: 56).accessibilityLabel("Pause on contact seconds")
                Text("s").lineLimit(1).fixedSize().foregroundStyle(.secondary)
                Stepper("Pause seconds", value: $seconds,
                        in: StrikeFreezeRules.holdRange, step: 0.1)
                    .labelsHidden().fixedSize().accessibilityLabel("Pause on contact seconds")
            }
        }
    }
}
