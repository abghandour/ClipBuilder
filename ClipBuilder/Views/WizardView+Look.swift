import SwiftUI

// Presentation-only choices for the current take (or the next Automatic run).
extension WizardView {
    private var strikePauseEnabled: Binding<Bool> {
        Binding(get: { strikeImpactFreeze.isFinite && strikeImpactFreeze > 0 },
                set: { enabled in
                    let value = StrikePausePreference.toggled(enabled, active: strikeImpactFreeze,
                        remembered: strikeImpactFreezeSeconds)
                    StrikePausePreference.setActive(value.active)
                })
    }

    private var strikePauseSeconds: Binding<Double> {
        Binding(get: { strikeImpactFreeze }, set: { value in
            StrikePausePreference.setActive(value)
        })
    }

    private var safeAreaPlatformSelection: Binding<[SocialPlatform]> {
        Binding(get: {
            let selected = safeAreaPlatforms.split(separator: ",").compactMap { SocialPlatform(rawValue: String($0)) }
            return selected.isEmpty ? store.activeProfile.defaultRenderSettings.platformSafeArea.platforms : selected
        }, set: { safeAreaPlatforms = $0.map(\.rawValue).joined(separator: ",") })
    }

    /// The dub languages Generate makes: the saved list, else the one language.
    var dubLanguagesList: [String] {
        let fixed = WizardDubLanguagesStorage.resolved(json: dubLanguagesJSON, single: dubLanguage)
        guard dubsFollowProject else { return fixed }
        return LanguageTarget.runDubLanguages(from: dubLanguagesFromRaw, fixed: fixed, project: store.projectLanguages,
                                              spoken: dubSpokenLanguages)
    }

    /// Dub languages from the project (docs/Dub-Project-Languages-Plan.md).
    var dubsFollowProject: Bool { LanguageTarget.followsProject(dubLanguagesFromRaw) }

    /// The run's spoken language, which the project's dub languages leave
    /// out: the kept takes' videos when Generate renders them, else the sources'.
    var dubSpokenLanguages: [String] {
        let ids = sourceVideoIDs
        guard cardFlow.settingsRenders else { return store.runSpokenLanguages(videos: store.videos.filter { ids.contains($0.id) }) }
        // The kept takes' heard videos, as the render reads them.
        let plans = visibleSelections.filter { $0.selection.bestTakeID != nil }.compactMap { $0.bestTake?.plan }
        guard let videos = heardVideos(of: plans) else { return [] }
        return store.runSpokenLanguages(videos: videos)
    }

    var dubLanguagesFromBinding: Binding<String?> {
        Binding(get: { dubsFollowProject ? LanguageTarget.fromProject : nil },
                set: { dubLanguagesFromRaw = $0 ?? "" })
    }

    /// Sound & music.
    @ViewBuilder var audioFields: some View {
        // Hidden under a dub: the dubbed lines replace the speech and nothing is cut.
        // A dub following a project with no languages makes the original only.
        if lookTranscriptsAvailable, generateDubLanguages.isEmpty {
            WizardControlRow("Remove filler words") {
                Toggle("Remove filler words", isOn: $removeFillerWords).lineLimit(1).fixedSize()
            }
            FormCaption("Cuts um, uh and repeated words from the kept footage. Check the result in the rough cut.")
        }
        WizardControlRow("Dub") {
            Toggle(dubLanguage.isEmpty ? "Dub" : dubsFollowProject ? "Dub into the project's languages" : DubLanguageChoices.summary(dubLanguagesList),
                   isOn: Binding(get: { !dubLanguage.isEmpty }, set: { on in
                       if on {
                           let list = LanguageTarget.defaultDubLanguages(project: store.projectLanguages,
                                                                         profileDubLanguages: store.editingDefaults.footage.profileDubLanguages)
                           dubLanguagesJSON = WizardDubLanguagesStorage.encode(list)
                           dubLanguage = list[0]
                       } else {
                           dubLanguage = ""
                       }
                   }))
                .lineLimit(1).fixedSize()
        }
        if !dubLanguage.isEmpty {
            // The fixed list, as Express passes it: the picker reads the project's itself.
            DubLanguagesPicker(languages: Binding(get: { WizardDubLanguagesStorage.resolved(json: dubLanguagesJSON, single: dubLanguage) }, set: { list in
                dubLanguagesJSON = WizardDubLanguagesStorage.encode(list)
                if let first = list.first { dubLanguage = first }
            }), from: dubLanguagesFromBinding, spoken: dubSpokenLanguages)
                .formDependent()
            LipSyncToggleRows(isOn: $lipSync).formDependent()
            DubRoomSoundRow(isOn: $dubRoomSound).formDependent()
            DubDeliveryRows(context: $dubContext, expressive: $dubExpressive).formDependent()
            if removeFillerWords, lookTranscriptsAvailable, !generateDubLanguages.isEmpty {
                FormCaption(DubLanguageChoices.fillerCutsOffNote + ".").formDependent()
            }
        }
        WizardControlRow("Speed") { ReelSpeedPicker(speed: $reelSpeed) }
        FormCaption(ReelSpeedPicker.caption)
        if lookCapabilities.audioMusic {
            FormGroupHeader("Sound & music")
            WizardControlRow("Audio") {
                Picker("Audio", selection: audioModeBinding) {
                    ForEach(WizardAudioMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }
            .fieldHelp(WizardFieldHelp.audio)
            FieldCaption(WizardFieldHelp.audio)

            if audioMode.useMusic, !musicFolders.isEmpty {
                WizardControlRow("Music from") {
                    Picker("Music from", selection: $musicFolderRaw) {
                        Text("Whole library").tag("")
                        Divider()
                        ForEach(musicFolders, id: \.self) { folder in
                            Text(folder).tag(folder)
                        }
                    }
                }
                .fieldHelp(WizardFieldHelp.musicFolder)
                .formDependent()
            }

            if audioMode.useMusic {
                WizardControlRow("Track") {
                    Picker("Track", selection: $musicTrackRaw) {
                        Text("Automatic").tag("")
                        ForEach(musicTracks, id: \.self) { Text($0).tag($0) }
                    }
                }
                .formDependent()
                FormCaption("Automatic picks a track long enough for this take from the chosen folder.")
                    .formDependent()
            }
            if audioMode.useMusic && musicCount == 0 {
                HStack {
                    Label(musicFolderRaw.isEmpty
                          ? "No music has been added yet"
                          : "The “\(musicFolderRaw)” folder has no music — the whole library will be used",
                          systemImage: "music.note")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Open Music") {
                        store.requestedSection = .music
                    }
                    .controlSize(.small).lineLimit(1).fixedSize()
                }
                .formDependent()
            }
        }

    }

    /// Captions, name tags, overlays and branding: everything drawn over the picture.
    var textAvoidanceBinding: Binding<TextAvoidanceValues> {
        Binding(get: {
            TextAvoidanceValues(captions: avoidCaptions, nameTags: avoidNameTags, overlays: avoidOverlays, title: avoidTitle,
                                stats: avoidStats, toleranceSeconds: avoidToleranceSeconds)
        }, set: { values in
            avoidCaptions = values.isOn(.captions)
            avoidNameTags = values.isOn(.nameTags)
            avoidOverlays = values.isOn(.overlays)
            avoidTitle = values.isOn(.title)
            avoidStats = values.isOn(.stats)
            avoidToleranceSeconds = values.tolerance
        })
    }

    /// An element's own Avoid text and faces switch, under its settings.
    func avoidRow(_ kind: TextAvoidanceOptions.Kind) -> some View {
        WizardControlRow(TextAvoidanceCopy.rowLabel) {
            TextAvoidanceToggle(kind: kind, values: textAvoidanceBinding)
        }
    }

    @ViewBuilder var overlaysFields: some View {
        if lookCapabilities.onScreenText {
            FormGroupHeader("Captions & names")
            WizardControlRow("On-screen text") {
                Picker("On-screen text", selection: textModeBinding) {
                    ForEach(WizardTextMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }
            .fieldHelp(WizardFieldHelp.onScreenText)
            FieldCaption(WizardFieldHelp.onScreenText)

            if (textMode == .captions || textMode == .both), !lookTranscriptsAvailable {
                FormCaption("No transcript is available in these sources, so captions will be skipped.", tone: .warning)
                    .formDependent()
            }

            if textMode == .captions || textMode == .both {
                WizardControlRow("Caption position") {
                    CaptionPositionPicker(selection: captionChoice(\.captionPosition))
                }
                .formDependent()
                FormCaption("Auto keeps clear of the platform buttons. Safe area only also keeps explicit positions clear.")
                    .formDependent()
                WizardControlRow("Caption style") {
                    CaptionStylePicker(selection: captionChoice(\.captionStyleID), profile: store.activeProfile)
                }
                .formDependent()
                CaptionSpeakerStylesEditor(people: eligibleSourcePeople, videoIDs: nil,
                    runStyleID: captionStyleID, profile: store.activeProfile,
                    positions: speakerPositionChoices, ordinals: captionOrdinals)
                    .formDependent()
                // Captions are always in the language heard (user rule
                // 2026-12-15); only a dub makes that worth saying.
                if !dubLanguage.isEmpty {
                    FormCaption("Captions are in the language spoken in each version.")
                        .formDependent()
                }
                avoidRow(.captions).formDependent()
            }
        }

        if lookFormPlan.step2Controls.contains(.nameTags) {
            WizardControlRow("Name tags") { Toggle("Name tags", isOn: $nameTags) }
            if nameTags {
                NameTagControls(style: $nameTagStyleID, profile: store.activeProfile,
                                people: eligibleSourcePeople)
                    .formDependent()
                avoidRow(.nameTags).formDependent()
            }
        }
        SafeAreaControls(enabled: $safeAreaOnly, platforms: safeAreaPlatformSelection)
        if lookFormPlan.step2Controls.contains(.overlayStyle) {
            FormGroupHeader("Overlays")
            overlayControls
            fixedOverlayRows
            avoidRow(.overlays)
            if lookHasFightSources {
                StrikeStatsLookControls(enabled: $strikeStats, units: $strikeUnits,
                                        speedCallouts: $strikeSpeedCallouts,
                                        grapplingCard: $strikeGrapplingCard, roundCard: $strikeRoundCard)
                if strikeStats { avoidRow(.stats).formDependent() }
                WizardControlRow("Highlight strikes") {
                    Toggle("Highlight strikes", isOn: $strikeHighlights)
                        .lineLimit(1).fixedSize()
                }
                .lineLimit(1).fixedSize(horizontal: false, vertical: true)
                .help("Mark the attacking limb and the impact on clips from fight footage")
                WizardControlRow("Highlight style") {
                    StrikeHighlightStylePicker(selection: $strikeHighlightStyle, enabled: strikeHighlights)
                }
                WizardControlRow("Pause on contact") {
                    StrikePauseControls(enabled: strikePauseEnabled, seconds: strikePauseSeconds,
                        slowEnabled: Binding(get: { !strikeSlowMotion.isEmpty },
                            set: { strikeSlowMotion = $0 ? StrikeImpactRules.Strength.medium.rawValue : "" }),
                        strength: Binding(get: { StrikeImpactRules.strength(saved: strikeSlowMotion) ?? "medium" },
                            set: { strikeSlowMotion = $0 }), flashEnabled: $strikeFlash)
                }
                .lineLimit(1).fixedSize(horizontal: false, vertical: true)
            }
        }
        WizardControlRow("Drawings") {
            Toggle("Drawings", isOn: $drawnPauses).lineLimit(1).fixedSize()
                .help(TelestratorRequest.drawingsHelp)
        }
        WizardControlRow("Allowed overlap") { TextAvoidanceTolerance(values: textAvoidanceBinding) }
        FormCaption(TextAvoidanceCopy.caption)
        if lookCapabilities.branding {
            FormGroupHeader("Branding")
            WizardControlRow("Brand elements") {
                Picker("Brand elements", selection: brandingOverrideBinding) {
                    ForEach(WizardBrandingOverride.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
            }
            .fieldHelp(WizardFieldHelp.branding)
            FieldCaption(WizardFieldHelp.branding)
            if store.activeProfile.logoPath.isEmpty,
               resolvedBranding.includeWatermark || resolvedBranding.includeOutro {
                FormCaption("No brand logo is set. Add one in Settings → Profile to use the watermark or outro.", tone: .warning)
                    .formDependent()
            }
            if resolvedBranding.includeWatermark { watermarkRows }
            if resolvedBranding.includeHeadline { avoidRow(.title) }
        }

    }

    /// Look, pacing and transitions, camera focus and B-roll.
    @ViewBuilder var pictureFields: some View {
        FormGroupHeader("Picture")
        WizardControlRow("Effect") { lookPicker }
        if !lookPresetRaw.isEmpty, lookPresetRaw != "none" {
            WizardControlRow("Effect strength") {
                HStack(spacing: Theme.spaceS) {
                    Slider(value: $lookIntensity, in: 0.05...1)
                        .frame(width: 160)
                        .accessibilityLabel("Effect strength")
                    Text("\(Int((lookIntensity * 100).rounded()))%")
                        .monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }
            .formDependent()
            FormCaption("Graded into every clip's footage; captions, name tags and overlays stay clean.")
                .formDependent()
        }
        FormGroupHeader("Pacing and transitions")
        WizardControlRow("Transition at every cut") { transitionChoicePicker }
        FormCaption(transitionChoiceRaw.isEmpty
            ? "The planner's cadence: hard cuts with an allowed effect every third boundary."
            : transitionChoiceRaw == WizardPlanRules.randomTransitionChoice
                ? "A different allowed effect at every cut."
                : transitionChoiceRaw == WizardPlanRules.flashWhipChoice
                    ? "Hard cuts, with a white flash or a whip-pan at every other cut."
                    : "This effect at every cut between clips.")
        EditPacingControls(pacing: pacingBinding)
        HStack {
            Text(settingOrigin(edited: runPacing != nil, copied: copiedOptions?.pacing != nil))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Save as default") {
                store.activeProfile.defaultPacing = effectivePacing
                store.saveActiveProfile()
            }
            .controlSize(.small).lineLimit(1).fixedSize()
        }

        transitionControls
        FramingRows(framing: framingBinding, type: framingVideo?.type ?? .other,
                    videoIDs: framingVideo.map { [$0.id] } ?? [],
                    canvasAspect: renderSettingsBinding.wrappedValue.aspectRatio)
        if lookFormPlan.step2Controls.contains(.bRoll) {
            FormGroupHeader("B-roll")
            WizardPodcastControls(plan: lookFormPlan, useBRoll: $useBRoll, instructions: $brollInstructions)
        }
    }

    /// Output count and bumpers: the wrapper around the reel.
    @ViewBuilder var packageFields: some View {
        WizardControlRow("Output") {
            Picker("Output", selection: $outputModeRaw) {
                ForEach(MiniWizardFlow.OutputMode.allCases, id: \.self) { mode in
                    Text(mode.label).lineLimit(1).fixedSize().tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
        }
        FormCaption(outputMode == .oneReel
            ? "The kept takes join into one reel, hard cuts between them unless a transition is chosen."
            : "Every kept selection becomes its own video.")
        if lookCapabilities.bumpers {
            FormGroupHeader("Bumpers")
            bumperToggle("Include an intro", placement: .intro, value: $includeIntroBumper, bumper: $introBumperLibraryPath)
            bumperToggle("Include an outro", placement: .outro, value: $includeOutroBumper, bumper: $outroBumperLibraryPath)
            bumperToggle("Include one at random in the middle", placement: .anywhere, value: $includeMiddleBumper)
        }

    }

    /// Which models the step 2 jobs use; shown under every tab.
    @ViewBuilder var aiModelFields: some View {
        if !lookFormPlan.step2Models(useBRoll: useBRoll, instructions: brollInstructions).isEmpty {
            DisclosureGroup(lookFormPlan.capabilities.podcastFraming
                ? "Caption, B-roll and camera focus AI settings" : "Caption and B-roll AI settings") {
                VStack(alignment: .leading, spacing: Theme.spaceM) {
                    TaskModelPickers(tasks: lookFormPlan.step2Models(useBRoll: useBRoll, instructions: brollInstructions))
                }
                .padding(.top, Theme.spaceS)
            }
        }
    }

    /// The Generate panel: the run as a card, then the action.
    var generatePanel: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            RunSummaryCard(summary: wizardRunSummary, accessibilityText: generationSummary)
            ReviewedGenerateBar(panel: .fullWizard, videoIDs: reviewedGenerateVideoIDs)
            if dubsFollowProject, !dubLanguage.isEmpty, !generateMutesSource, generateDubLanguages.isEmpty { NoProjectDubLanguagesNotice() }
            HStack {
                Spacer(minLength: 0)
                WizardHighlightHistoryBar()
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.spaceM) {
                    generationAction
                    roughCutAction
                    openInEditorAction
                    manualBuildAction
                }
                VStack(alignment: .leading, spacing: Theme.spaceS) {
                    HStack(spacing: Theme.spaceM) {
                        generationAction
                        roughCutAction
                        openInEditorAction
                    }
                    manualBuildAction
                }
            }
        }
    }

    /// The kept takes and the active choices, grouped like the Settings tabs.
    var wizardRunSummary: WizardRunSummary {
        let flow = cardFlow
        let count = flow.outputCount(oneReel: outputMode == .oneReel)
        let takes = flow.answers.keptSelectionCount
        guard takes > 0 else {
            return WizardRunSummary(headline: "No kept footage", length: nil, sections: [], hasFootage: false)
        }
        let source = [flow.answers.selectionName, flow.answers.takeLabel].compactMap { $0 }.joined(separator: ", ")
        let headline = (outputMode == .oneReel ? "One reel" : count == 1 ? "1 video" : "\(count) videos")
            + " from " + (source.isEmpty ? "the kept takes" : source + (takes > 1 ? " + \(takes - 1) more" : ""))
        let render = effectiveRenderSettings
        var picture = [render.quality.label, render.preset.label]
        if !lookPresetRaw.isEmpty, lookPresetRaw != "none" {
            picture.append(EffectCatalog.preset(for: lookPresetRaw)?.name ?? lookPresetRaw.replacingOccurrences(of: "lut:", with: ""))
        }
        picture.append(transitionChoiceRaw.isEmpty ? "Planner's cadence"
            : WizardPlanRules.transitionChoiceTitle(transitionChoiceRaw) + " transitions")
        if lookFormPlan.step2Controls.contains(.cameraFocus) {
            picture.append(framingBinding.wrappedValue.subject.label(type: framingVideo?.type ?? .other))
        }
        var audio: [String] = []
        // What Generate makes: a dub following a project with none is no dub.
        let dubs = generateDubLanguages
        if lookTranscriptsAvailable, removeFillerWords, dubs.isEmpty { audio.append("Filler words cut") }
        if !dubs.isEmpty { audio.append(DubLanguageChoices.summary(dubs)) }
        if lookTranscriptsAvailable, removeFillerWords, !dubs.isEmpty { audio.append(DubLanguageChoices.fillerCutsOffNote) }
        if !dubs.isEmpty, lipSync { audio.append("Lip sync") }
        if !dubs.isEmpty, dubRoomSound { audio.append("Room sound") }
        if !dubs.isEmpty, dubContext { audio.append("Matched to the conversation") }
        if !dubs.isEmpty, dubExpressive { audio.append("Expressive voices") }
        if let speed = ReelSpeed.valid(reelSpeed) { audio.append("\(ReelSpeed.label(speed)) speed") }
        if lookCapabilities.audioMusic {
            audio.append(audioMode.title)
            if audioMode.useMusic {
                audio.append(musicTrackRaw.isEmpty
                    ? (musicFolderRaw.isEmpty ? "Any track" : "Track from \(musicFolderRaw)") : "Track: \(musicTrackRaw)")
            }
        }
        var overlays: [String] = []
        if safeAreaOnly {
            overlays.append("Safe area: " + safeAreaPlatformSelection.wrappedValue.map(\.shortLabel).joined(separator: ", "))
        }
        if lookCapabilities.onScreenText, textMode != .none { overlays.append("Text: \(textMode.title)") }
        if lookFormPlan.step2Controls.contains(.nameTags), nameTags { overlays.append("Name tags") }
        if !fixedOverlayTemplate.isEmpty { overlays.append("Overlay \(fixedOverlayTemplate)") }
        if lookCapabilities.branding {
            if resolvedBranding.includeWatermark {
                overlays.append(watermarkOverlay.isEmpty ? "Watermark" : "Watermark \(watermarkOverlay)")
            }
            if resolvedBranding.includeHeadline { overlays.append("Headline") }
            if resolvedBranding.includeOutro { overlays.append("Outro card") }
        }
        var package: [String] = []
        if lookCapabilities.bumpers {
            if includeIntroBumper { package.append("Intro video") }
            if includeOutroBumper { package.append("Outro video") }
            if includeMiddleBumper { package.append("Middle bumper") }
        }
        package.append(outputMode.label)
        var sections = [WizardRunSummary.Section(title: "Picture", items: picture)]
        if !audio.isEmpty { sections.append(.init(title: "Audio", items: audio)) }
        sections.append(.init(title: "Overlays", items: overlays.isEmpty ? ["None"] : overlays))
        sections.append(.init(title: "Package", items: package))
        return WizardRunSummary(headline: headline, length: nil, sections: sections, hasFootage: true)
    }

    /// None, then the Looks and film-stock LUT presets the local ffmpeg can render.
    var lookPicker: some View {
        let available = EffectCatalog.presets.filter { preset in
            preset.id != "none" && (availableLookIDs?.contains(preset.id) ?? true)
        }
        let groups: [(title: String, presets: [EffectCatalog.Preset])] = [
            ("Effects", available.filter { $0.group == "looks" }),
            ("Film stocks", available.filter { $0.group == "film" }),
        ].filter { !$0.presets.isEmpty }
        return Picker("Effect", selection: $lookPresetRaw) {
            Text("None").lineLimit(1).fixedSize().tag("")
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.presets, id: \.id) { preset in
                        Text(preset.name).lineLimit(1).fixedSize().tag(preset.id)
                    }
                }
            }
        }
        .pickerStyle(.menu)
        .task { availableLookIDs = await EffectControls.availablePresetIDs() }
    }

    /// Planner cadence, Random, then every effect grouped by family.
    var transitionChoicePicker: some View {
        let groups: [(title: String, effects: [TransitionEffect])] = TransitionEffect.Category.allCases
            .filter { $0 != .cut }
            .map { category in (category.title, TransitionCatalog.all.filter { $0.category == category }) }
        return Picker("Transition at every cut", selection: $transitionChoiceRaw) {
            Text("Planner's cadence").lineLimit(1).fixedSize().tag("")
            Text("Random").lineLimit(1).fixedSize().tag(WizardPlanRules.randomTransitionChoice)
            Text("Flash & Whip").lineLimit(1).fixedSize().tag(WizardPlanRules.flashWhipChoice)
                .help("Hard cuts with a white flash or a whip-pan at every other cut")
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.effects) { effect in
                        Text(effect.title).lineLimit(1).fixedSize().tag(effect.name)
                    }
                }
            }
        }
        .pickerStyle(.menu)
    }

    private var savedOverlayTemplates: [OverlayTemplate] {
        OverlayTemplateStore.list().filter { !$0.composition.isEmpty }
    }

    /// Express's fixed overlay: a saved design over the finished video from a
    /// chosen second, for a chosen length or to the end, with its texts editable.
    /// Change one overlay text's edit in the stored JSON.
    private func updateOverlayTextEdit(_ textIndex: Int, _ change: (inout OverlayTextEdit) -> Void) {
        var edits = OverlayEdits.split(fixedOverlayEdits)
        edits.text(textIndex, change)
        fixedOverlayEdits = edits.joined
    }

    @ViewBuilder var fixedOverlayRows: some View {
        let templates = savedOverlayTemplates
        WizardControlRow("Fixed overlay") {
            HStack(spacing: Theme.spaceS) {
                Toggle("Fixed overlay", isOn: $fixedOverlayOn)
                Spacer(minLength: 0)
                overlayFillButton
            }
        }
        .disabled(templates.isEmpty)
        .overlayFillFlash("full", OverlayFieldCatalog.enabledKey)
        if templates.isEmpty {
            FormCaption("No saved overlays yet. Add one in Resources → Overlays.").formDependent()
        } else if fixedOverlayOn {
            let selected = templates.first { $0.name.caseInsensitiveCompare(fixedOverlayTemplate) == .orderedSame }?.name
                ?? templates.first?.name ?? ""
            let composition = templates.first { $0.name == selected }?.composition ?? OverlayComposition()
            let textIndices = WizardFixedOverlay.dynamicTextIndices(in: composition)
            let items = textIndices.map { composition.texts[$0] }
            let texts = items.map(\.text)
            WizardControlRow("Overlay design") {
                Picker("Overlay design", selection: Binding(get: { selected }, set: { name in
                    fixedOverlayTemplate = name
                    fixedOverlayTexts = WizardExpressExtras.joinedTexts(
                        templates.first { $0.name == name }.map { WizardFixedOverlay.dynamicTexts(in: $0.composition) } ?? [])
                    fixedOverlayEdits = ""
                })) {
                    ForEach(templates) { template in
                        Text(template.name).lineLimit(1).fixedSize().tag(template.name)
                    }
                }
                .pickerStyle(.menu)
            }
            .formDependent()
            .overlayFillFlash("full", OverlayFieldCatalog.templateKey)
            .onAppear { if selected != fixedOverlayTemplate { fixedOverlayTemplate = selected } }
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let original = item.text
                let textIndex = textIndices[index]
                WizardControlRow(texts.count == 1 ? "Text" : "Text \(index + 1)") {
                    HStack(spacing: Theme.spaceS) {
                        NewlineTextField(prompt: original, text: Binding(
                            get: { WizardExpressExtras.splitTexts(fixedOverlayTexts)[safe: index] ?? original },
                            set: { value in
                                var updated = WizardExpressExtras.splitTexts(fixedOverlayTexts)
                                while updated.count < texts.count { updated.append(texts[updated.count]) }
                                updated[index] = value
                                fixedOverlayTexts = WizardExpressExtras.joinedTexts(updated)
                            }))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 320)
                            .help("Return starts a new line in the overlay")
                            .accessibilityLabel("Overlay text \(index + 1)")
                        OverlayTextAlignmentPicker(alignment: Binding(
                            get: { OverlayEdits.split(fixedOverlayEdits).texts[safe: textIndex]?.alignment ?? item.alignment },
                            set: { value in
                                updateOverlayTextEdit(textIndex) { $0.alignment = value == item.alignment ? nil : value }
                            }))
                            .accessibilityLabel("Overlay text \(index + 1) alignment")
                        if OverlayEdits.split(fixedOverlayEdits).texts[safe: textIndex]?.box != nil {
                            Button("Reset placement", systemImage: "arrow.uturn.backward") {
                                updateOverlayTextEdit(textIndex) { $0.box = nil }
                            }
                            .labelStyle(.iconOnly).controlSize(.small)
                            .help("Put this text back where the design has it")
                            .accessibilityLabel("Reset overlay text \(index + 1) placement")
                        }
                    }
                }
                .formDependent()
                .overlayFillFlash("full", OverlayFieldCatalog.textKey(index))
            }
            if !texts.isEmpty {
                let key = OverlayWords.Key(profile: store.activeProfile.profileName, template: selected, design: texts,
                                           videoIDs: recipeRunVideoIDs.count <= 4 ? recipeRunVideoIDs : [])
                WizardControlRow("") {
                    OverlayWordsButton(key: key) { fixedOverlayTexts = WizardExpressExtras.joinedTexts($0) }
                }
                .formDependent()
                .fillsOverlayWords(key, texts: WizardExpressExtras.splitTexts(fixedOverlayTexts)) {
                    fixedOverlayTexts = WizardExpressExtras.joinedTexts($0)
                }
            }
            WizardControlRow("Layout") {
                HStack(spacing: Theme.spaceS) {
                    let edited = !OverlayEdits.split(fixedOverlayEdits).isEmpty || CustomPosition.isCustom(fixedOverlayPosition)
                    Text(edited ? "Custom (dragged)" : "As designed")
                        .lineLimit(1).fixedSize()
                    Button("Reset Layout", systemImage: "arrow.uturn.backward") {
                        fixedOverlayEdits = ""
                        fixedOverlayPosition = ""
                    }
                    .labelStyle(.iconOnly).controlSize(.small)
                    .disabled(!edited)
                    .help("Put every text and image back where the design has it")
                }
            }
            .formDependent()
            .overlayFillFlash("full", OverlayFieldCatalog.positionKey)
            FormCaption("Each text and image of the design is its own object; Reset puts them back where the design has them.")
                .formDependent()
            WizardControlRow("Starts at") {
                HStack(spacing: Theme.spaceXS) {
                    TextField("Start", value: $fixedOverlayStart, format: .number.precision(.fractionLength(0...1)))
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                        .accessibilityLabel("Overlay start")
                    Text("s").foregroundStyle(.secondary)
                }
            }
            .formDependent()
            .overlayFillFlash("full", OverlayFieldCatalog.startKey)
            WizardControlRow("Duration") {
                HStack(spacing: Theme.spaceS) {
                    Picker("Duration", selection: Binding(get: { fixedOverlayDuration <= 0 },
                                                         set: { whole in fixedOverlayDuration = whole ? 0 : 5 })) {
                        Text("Whole video").lineLimit(1).fixedSize().tag(true)
                        Text("Seconds").lineLimit(1).fixedSize().tag(false)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Overlay duration")
                    if fixedOverlayDuration > 0 {
                        TextField("Seconds", value: $fixedOverlayDuration, format: .number.precision(.fractionLength(0...1)))
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                            .accessibilityLabel("Overlay seconds")
                        Text("s").foregroundStyle(.secondary)
                    }
                }
            }
            .formDependent()
            .overlayFillFlash("full", OverlayFieldCatalog.durationKey)
            FormCaption("The overlay starts this many seconds into the finished video and stays on for the whole video unless you give it a length.")
                .formDependent()
        }
    }

    /// Fill with AI for the fixed overlay rows, plus the per-clip headline
    /// fields while headlines are on. Writes the `wizard.*` defaults behind
    /// the @AppStorage rows in one pass.
    var overlayFillButton: some View {
        let perClip = lookHeadlinesOn
        let recipe = store.activeRecipe(express: false)
        return OverlayFillButton(form: "full", state: OverlayFieldCatalog.state(defaults: .standard, perClip: perClip),
                                 showsClipStyle: overlayTemplateRaw.isEmpty,
                                 videoIDs: Array(recipeRunVideoIDs.sorted().prefix(20)),
                                 recipeName: recipe?.name, recipeKind: recipe?.kindsLabel) { state in
            OverlayFieldCatalog.write(state, to: .standard)
        }
    }

    /// Express's watermark design and strength; the brand logo when no design is chosen.
    @ViewBuilder var watermarkRows: some View {
        let templates = savedOverlayTemplates
        if !templates.isEmpty {
            WizardControlRow("Watermark design") {
                Picker("Watermark design", selection: Binding(
                    get: { templates.contains { $0.name == watermarkOverlay } ? watermarkOverlay : "" },
                    set: { watermarkOverlay = $0 })) {
                    Text("Brand logo").lineLimit(1).fixedSize().tag("")
                    ForEach(templates) { template in
                        Text(template.name).lineLimit(1).fixedSize().tag(template.name)
                    }
                }
                .pickerStyle(.menu)
            }
            .formDependent()
        }
        let usesOverlay = !watermarkOverlay.isEmpty && templates.contains { $0.name == watermarkOverlay }
        let fallback = usesOverlay ? WizardFixedOverlay.watermarkOpacity : BrandRenderer.logoWatermarkOpacity
        let effective = watermarkOpacity > 0 ? min(1, watermarkOpacity) : fallback
        WizardControlRow("Watermark opacity") {
            HStack(spacing: Theme.spaceS) {
                Slider(value: Binding(get: { effective }, set: { watermarkOpacity = (($0 * 100).rounded()) / 100 }), in: 0.05...1)
                    .frame(width: 160)
                    .accessibilityLabel("Watermark opacity")
                Text("\(Int((effective * 100).rounded()))%")
                    .monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            }
        }
        .formDependent()
        FormCaption(usesOverlay ? "The overlay renders faded to this strength with no boxes or effects, for the whole video."
                                : "The brand logo sits top-left at this strength.")
            .formDependent()
    }

    var overlayControls: some View {
        Group {
            WizardControlRow("Overlay template") {
                Picker("Overlay template", selection: $overlayTemplateRaw) {
                    Text("Preset style").tag("")
                    ForEach(overlayTemplates, id: \.self) { Text($0).tag($0) }
                }
            }
            if overlayTemplateRaw.isEmpty {
                WizardControlRow("Overlay style") {
                    Picker("Overlay style", selection: $overlayStyleRaw) {
                        Text("Automatic").tag("")
                        ForEach(WizardTextStyle.allCases, id: \.rawValue) { Text($0.rawValue.capitalized).tag($0.rawValue) }
                    }
                }
                .formDependent()
                .overlayFillFlash("full", OverlayFieldCatalog.clipStyleKey)
            }
            WizardControlRow("Animation") {
                Picker("Animation", selection: $overlayAnimationRaw) {
                    Text("Automatic").tag("")
                    ForEach(WizardTextStyle.animations, id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ").capitalized).tag($0) }
                }
            }
            .overlayFillFlash("full", OverlayFieldCatalog.clipAnimationKey)
            WizardControlRow("Placement") {
                Picker("Placement", selection: $overlayPlacementRaw) {
                    Text("Automatic").tag("")
                    ForEach(WizardTextStyle.placements, id: \.self) { Text($0.capitalized).tag($0) }
                }
            }
            .overlayFillFlash("full", OverlayFieldCatalog.clipPlacementKey)
        }
    }

    var transitionControls: some View {
        DisclosureGroup("Allowed transitions") {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                WizardControlRow("Use all approved transitions") {
                    Toggle("Use all approved transitions", isOn: Binding(get: { !limitTransitions }, set: { limitTransitions = !$0 }))
                }
                if limitTransitions {
                    ForEach(RenderEngine.allTransitions.filter { $0 != "cut" }, id: \.self) { name in
                        WizardControlRow(name.replacingOccurrences(of: "_", with: " ").capitalized) {
                            Toggle(name.replacingOccurrences(of: "_", with: " ").capitalized, isOn: Binding(get: {
                                transitionsRaw.split(separator: ",").map(String.init).contains(name)
                            }, set: { enabled in
                                var names = Set(transitionsRaw.split(separator: ",").map(String.init))
                                if enabled { names.insert(name) } else { names.remove(name) }
                                transitionsRaw = names.sorted().joined(separator: ",")
                                updateCopiedOption("allowedTransitions", .array(names.sorted().map(JSONSetting.string)))
                            }))
                        }
                        .formDependent()
                    }
                }
                FormCaption("Hard cuts form the backbone. Allowed effects add an accent every third boundary; no effects means cuts only.")
            }
            .padding(.top, Theme.spaceS)
        }
    }

}
