import SwiftUI

struct MiniSettingsCard: View {
    @Environment(AppStore.self) private var store
    @Environment(\.settingsKeptAsGiven) private var keptAsGiven
    @Binding var settings: MiniWizardSettings
    /// The open tab, remembered per profile by the page.
    @Binding var tab: MiniWizardFlow.SettingsTab
    let flow: MiniWizardFlow
    let run: MiniWizardRun
    /// The tabs to offer; nil offers the flow's (the recipe editor leaves
    /// out Voice over, which records for one video, not a recipe).
    var tabs: [MiniWizardFlow.SettingsTab]? = nil
    /// Fill the overlay's words from the video; the recipe editor does not
    /// (the words belong to each reel unless the recipe types its own).
    var fillsWords = true
    /// Rows the recipe editor puts at the top of the Overlays tab (the
    /// headline card, which Express does not make).
    var overlaysLead: AnyView? = nil
    /// Off: only the open tab's rows, for a page with its own tab row (the
    /// recipe editor's, which has a Details tab too).
    var showsTabs = true
    /// Presets the local ffmpeg can render. Probing ffmpeg spawns a process,
    /// so it runs once off the main thread; until then every look is listed.
    @State private var availableLookIDs: Set<String>?
    /// Root-relative names of the music library's tracks, read once off the main thread.
    @State private var musicTracks: [String]?

    var body: some View {
        let tabs = self.tabs ?? flow.settingsTabs
        let current = tab.effective(in: tabs)
        // No rules between rows: the gap alone separates them.
        VStack(alignment: .leading, spacing: SettingsRowMetrics.plainRowSpacing) {
            if showsTabs {
                PageTabs(tabs: tabs, selection: Binding(get: { current }, set: { tab = $0 }),
                         label: \.label, rowSpacing: SettingsRowMetrics.plainRowSpacing) { rows($0) }
                    .accessibilityLabel("Settings")
            } else {
                rows(current)
            }
        }
        .fillsOverlayWords(fillsWords ? MiniOverlayRows.wordsKey(settings: settings, videoIDs: [run.video.id], profile: store.activeProfile.profileName) : nil,
                           texts: settings.overlayTexts) { settings.overlayTexts = $0 }
        .environment(\.formCaptionIndent, SettingsRowMetrics.labelWidth + Theme.spaceM)
        .environment(\.settingsRowDividers, false)
        .environment(\.settingsDetailBelow, true)
        .disabled(store.isWizardRunning)
    }

    @ViewBuilder
    private func rows(_ tab: MiniWizardFlow.SettingsTab) -> some View {
        switch tab {
        case .picture: pictureRows
        case .audio: audioRows
        case .overlays:
            if let overlaysLead { overlaysLead }
            MiniOverlayRows(settings: $settings, videoIDs: [run.video.id],
                            showsNameTags: flow.showsNameTags,
                            showsStrikeActions: flow.showsStrikeActions)
        case .package: packageRows
        case .voiceOver:
            VoiceOverPanel(owner: .init(projectID: run.projectID, videoIDs: [run.video.id],
                                        library: store.database?.path.path ?? ""),
                           captionLanguage: settings.voiceCaptionLanguage)
        }
    }

    /// How the footage itself is encoded, framed and graded.
    @ViewBuilder
    private var pictureRows: some View {
        MiniRow("Quality") {
            Picker("Quality", selection: $settings.quality) {
                ForEach([EncodeQuality.archival, .balanced, .compact]) { quality in
                    Text(quality.label).lineLimit(1).fixedSize().tag(quality)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Quality")
        }
        MiniRow("Canvas") {
            Picker("Canvas", selection: $settings.preset) {
                ForEach(RenderPreset.allCases.filter { $0 != .custom }) { preset in
                    Text(preset.label).lineLimit(1).fixedSize().tag(preset)
                }
            }
            .pickerStyle(.menu)
        }
        FramingRows(framing: $settings.framing, type: run.video.type ?? .other, videoIDs: [run.video.id],
                    canvasAspect: Double(settings.preset.width ?? 1080) / Double(settings.preset.height ?? 1920))
        if settings.framing.subject == .auto, run.footageKind != .highlights {
            MiniModelButton(tasks: ["framing"], models: $settings.aiModels)
        }
        MiniRow("Effect") {
            lookPicker
        }
        FormCaption(settings.lookName == nil
            ? "Grades the footage of every clip with an effect from the Effects library."
            : "Graded into every clip's footage; captions, name tags and overlays stay clean.")
        MiniRow("Transition") {
            transitionPicker
        }
        FormCaption(settings.transition == WizardPlanRules.randomTransitionChoice
            ? "Used at every cut between clips. Random picks a different effect at each cut."
            : settings.transition == WizardPlanRules.flashWhipChoice
                ? "Hard cuts, with a white flash or a whip-pan at every other cut."
                : "Used at every cut between clips.")
    }

    /// Everything drawn over the picture: the headline, the words, the brand.
    /// The wrapper around the reel and how many files come out.
    @ViewBuilder
    private var packageRows: some View {
        bumperToggle("Intro video", placement: .intro, value: $settings.introVideo,
                     bumper: $settings.introBumper)
        bumperToggle("Outro video", placement: .outro, value: $settings.outroVideo,
                     bumper: $settings.outroBumper)
        if flow.isPodcastOrInterview {
            MiniRow("Include B-roll") {
                Toggle("Include B-roll", isOn: $settings.includesBRoll)
                    .labelsHidden().toggleStyle(.checkbox)
                    .lineLimit(1).fixedSize()
            }
        }
        FormCaption("Every kept pick is cut into one video, in list order.")
    }

    /// Random, then every effect grouped by family (no plain cut: the row
    /// exists to put an effect at each cut).
    private var transitionPicker: some View {
        let groups: [(title: String, effects: [TransitionEffect])] = TransitionEffect.Category.allCases
            .filter { $0 != .cut }
            .map { category in (category.title, TransitionCatalog.all.filter { $0.category == category }) }
        return Picker("Transition", selection: $settings.transition) {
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

    /// Dubbing for every source; mute and music keep their fight/training rules.
    @ViewBuilder
    private var audioRows: some View {
        // Hidden under a dub: the dubbed lines replace the speech and nothing is cut.
        if flow.hasTranscript, !settings.dub {
            // Short label: "Remove filler words" overflows the 96 pt label column and
            // pushes this switch out of line with the others (seen live 2026-11-24).
            MiniRow("Cut fillers") {
                Toggle("Remove filler words", isOn: Binding(get: { settings.removeFillerWords == true },
                    set: { settings.removeFillerWords = $0 }))
                    .lineLimit(1).fixedSize()
            }
            FormCaption("Cuts um, uh and repeated words from the kept footage. Check the result in the rough cut.")
        }
        if flow.showsAudioOptions {
            MiniRow("Mute source audio") {
                Toggle("Mute source audio", isOn: $settings.muteSourceAudio)
            }
            FormCaption(settings.muteSourceAudio
                ? "Muted: the reel plays without the recording's sound."
                : "Off: the crowd, the commentary and the impacts stay in.")
            MiniRow("Music") {
                Toggle("Music", isOn: $settings.music)
            }
            if settings.music {
                MiniDependents {
                    MiniRow("Track") {
                        Picker("Track", selection: Binding(
                            get: { settings.musicTrackName ?? "" },
                            set: { settings.musicTrack = $0.isEmpty ? nil : $0 })) {
                            Text("Random").tag("")
                            if let musicTracks, !musicTracks.isEmpty {
                                Divider()
                                if keptAsGiven, let name = settings.musicTrackName, !musicTracks.contains(name) {
                                    Text("\(name) (not on this Mac)").lineLimit(1).truncationMode(.middle).tag(name)
                                }
                                ForEach(musicTracks, id: \.self) { track in
                                    Text(track).lineLimit(1).truncationMode(.middle).tag(track)
                                }
                            } else if let name = settings.musicTrackName {
                                Text(name).tag(name)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityLabel("Track")
                    }
                    FormCaption(musicTracks?.isEmpty == true
                        ? "The music library is empty; add tracks under Resources → Music."
                        : settings.musicTrackName == nil
                            ? "Random picks a track that fits the reel's length."
                            : settings.muteSourceAudio ? "Music only." : "Mixed under the source audio.")
                }
                .task {
                    let tracks = await Task.detached { WizardEngine.availableMusic().map(\.name) }.value
                    musicTracks = tracks
                    if !keptAsGiven, let chosen = settings.musicTrackName, !tracks.contains(chosen) { settings.musicTrack = nil }
                }
            }
        }
        MiniRow("Dub") {
            Toggle("Dub", isOn: Binding(get: { settings.dub }, set: { on in
                // One write: the recipe editor records each one as a change.
                var next = settings
                if on, next.dubLanguages == nil {
                    let list = LanguageTarget.defaultDubLanguages(project: store.projectLanguages,
                                                                  profileDubLanguages: next.dubLanguage.map { [$0] }
                                                                      ?? store.editingDefaults.footage.profileDubLanguages)
                    next.dubLanguages = list
                    next.dubLanguage = list.first
                }
                next.dub = on
                settings = next
            }))
        }
        if settings.dub {
            MiniDependents {
                DubLanguagesPicker(languages: Binding(get: { settings.effectiveDubLanguages }, set: { list in
                    var next = settings
                    next.dubLanguages = list
                    next.dubLanguage = list.first
                    settings = next
                }), from: $settings.dubLanguagesFrom,
                   spoken: store.runSpokenLanguages(videos: flow.video.map { [$0] } ?? []))
                // Reviewing a dub runs on Express's clips: not in the recipe editor.
                if !keptAsGiven { dubReviewRow }
                LipSyncToggleRows(isOn: $settings.lipSync)
                DubRoomSoundRow(isOn: $settings.dubRoomSound)
                DubDeliveryRows(context: $settings.dubContext, expressive: $settings.dubExpressive)
            }
        }
        MiniRow("Speed") { ReelSpeedPicker(speed: $settings.reelSpeed) }
        FormCaption(ReelSpeedPicker.caption)
    }

    /// Opens the reel's dub for review without rendering it.
    private var dubReviewRow: some View {
        let preparing = store.isPreparingDubReview(projectID: run.projectID)
        let empty = store.miniReelItems.isEmpty
        // Following a project with no dub languages, or a muted source: there is no dub to review.
        let noDubs = !store.resolvingProjectDubs(settings, flow: flow).dub
        let muted = settings.mutesSource(for: flow)
        // A list left empty because every language in it is the one spoken:
        // a fixed list, or the project's when it has dub languages.
        let spokenOnly = noDubs && (!LanguageTarget.followsProject(settings.dubLanguagesFrom)
            || !store.projectLanguages.dub.isEmpty)
        let spoken = store.runSpokenLanguages(videos: flow.video.map { [$0] } ?? []).first.map(DubLanguageChoices.languageName)
        return VStack(alignment: .leading, spacing: Theme.spaceXS) {
            SettingsRow("Lines") {
                Button {
                    store.generateMiniReel(settings: settings, flow: flow, mode: .dubReview)
                } label: {
                    Label(preparing ? "Preparing…" : "Review dub…", systemImage: "text.bubble")
                        .lineLimit(1).fixedSize()
                }
                .disabled(preparing || empty || noDubs || store.isWizardRunning || store.isWizardBatchJobRunning(projectID: run.projectID))
                .help("Hear and edit the dubbed lines and choose each speaker's voice, before generating the reel")
            }
            FormCaption(empty ? "Keep footage for the reel first."
                        : muted ? "Mute source audio is on, so there is no speech to dub."
                        : spokenOnly ? "The video is already spoken in \(spoken ?? "the dub language"), so there is nothing to dub."
                        : noDubs ? "This project has no dub languages to review."
                        : "Generate asks for a review only when the transcript has text you have not accepted yet.")
        }
    }

    /// None, then the Looks and film-stock LUT presets the local ffmpeg can render.
    private var lookPicker: some View {
        let available = EffectCatalog.presets.filter { preset in
            preset.id != "none" && (availableLookIDs?.contains(preset.id) ?? true)
        }
        let groups: [(title: String, presets: [EffectCatalog.Preset])] = [
            ("Effects", available.filter { $0.group == "looks" }),
            ("Film stocks", available.filter { $0.group == "film" }),
        ].filter { !$0.presets.isEmpty }
        return Picker("Effect", selection: $settings.look) {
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

    /// The toggle, then (when on) a menu of the bumpers that allow this
    /// placement. "Any" keeps the planner's pick; a chosen bumper that was
    /// removed falls back to Any.
    @ViewBuilder
    private func bumperToggle(_ title: String, placement: BumperPlacement, value: Binding<Bool>,
                              bumper: Binding<String?>) -> some View {
        let eligible = store.bumpers.filter { $0.placements.contains(placement) }
        // The recipe editor keeps a bumper this Mac lacks: shown, so Any is a change.
        let missing = keptAsGiven ? bumper.wrappedValue.flatMap { path in
            path.isEmpty || eligible.contains { $0.libraryPath == path } ? nil : path
        } : nil
        MiniRow(title) {
            Toggle(title, isOn: value)
        }
        .disabled(eligible.isEmpty && missing == nil && !(keptAsGiven && value.wrappedValue))
        if eligible.isEmpty, missing == nil {
            FormCaption("No bumpers allow this placement. Add one in Resources → Bumpers.")
                .lineLimit(nil)
        } else if value.wrappedValue {
            MiniDependents {
                MiniRow("\(placement == .intro ? "Intro" : "Outro") bumper") {
                    Picker(title, selection: Binding(
                        get: { eligible.contains { $0.libraryPath == bumper.wrappedValue } ? bumper.wrappedValue ?? "" : missing ?? "" },
                        set: { bumper.wrappedValue = $0.isEmpty ? nil : $0 })) {
                        Text("Any").lineLimit(1).fixedSize().tag("")
                        if let missing {
                            Text("\(((missing as NSString).lastPathComponent as NSString).deletingPathExtension) (not on this Mac)")
                                .lineLimit(1).fixedSize().tag(missing)
                        }
                        ForEach(eligible) { asset in
                            Text(asset.displayName).lineLimit(1).fixedSize().tag(asset.libraryPath)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityLabel("\(title) bumper")
                }
            }
        }
    }
}

/// Left, centre, right for one of a fixed overlay's replaceable texts;
/// shared by the Express card and the Wizard's Look step.
struct OverlayTextAlignmentPicker: View {
    @Binding var alignment: String

    var body: some View {
        Picker("Alignment", selection: $alignment) {
            Label("Left", systemImage: "text.alignleft").tag("left")
            Label("Center", systemImage: "text.aligncenter").tag("center")
            Label("Right", systemImage: "text.alignright").tag("right")
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Where this text sits in its box")
    }
}
