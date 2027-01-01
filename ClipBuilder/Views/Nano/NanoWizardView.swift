import SwiftUI

/// The AI Wizard's Nano tab: four steps from one video to one reel, Video ›
/// Recipe › Transcript › Preview, with the step bar in the tab row
/// (`NanoStepBar`). The recipe sets the whole look; here the user picks the
/// words kept and the title. See docs/Nano-Steps-Plan.md.
struct NanoWizardView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible

    private struct SourceKey: Equatable {
        var project: Int64?
        var videos: Int
        var scenes: Int
        var reviews: Int
        var transcripts: Int
        var visible: Bool
    }

    private struct ContentKey: Equatable {
        var project: Int64?
        /// The project whose videos `video` is one of.
        var sourcesProject: Int64?
        var video: Int64?
        var transcripts: Int
        var scenes: Int
        var revision: Int
        var visible: Bool
    }

    var body: some View {
        let nano = store.nano
        VStack(spacing: 0) {
            Group {
                switch nano.step {
                case .video:
                    NanoVideoStep()
                case .recipe:
                    if let video = nano.video { NanoRecipeStep(video: video) } else { NanoVideoStep() }
                case .transcript:
                    if let video = nano.video { NanoTranscriptStep(video: video) } else { NanoVideoStep() }
                case .preview:
                    // A finished reel can be watched with no video picked.
                    if nano.video != nil || store.nanoWatchingReel != nil {
                        NanoPreviewStep(video: nano.video)
                    } else {
                        NanoVideoStep()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            NanoFooter()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .screenTitle("AI Wizard", subtitle: "Nano")
        .background {
            PodcastHighlightScreeningKeys(isActive: { false }, rate: { _ in }, other: handleKey)
            NanoUnhandledKeys(handle: handleUnhandledKey)
        }
        .task(id: SourceKey(project: store.activeProjectID, videos: store.videosVersion,
                            scenes: store.scenesVersion, reviews: store.transcriptReviewsVersion,
                            transcripts: store.transcriptCountsVersion, visible: pageVisible)) {
            if pageVisible { await store.nanoLoadSources() }
        }
        .task(id: ContentKey(project: store.activeProjectID, sourcesProject: nano.sourcesProjectID,
                             video: nano.videoID, transcripts: store.transcriptCountsVersion,
                             scenes: store.scenesVersion, revision: nano.contentRevision, visible: pageVisible)) {
            if pageVisible {
                await store.nanoLoadContent()
                if nano.step == .transcript { store.nanoSuggestIfNew() }
            }
        }
        .task(id: "\(store.activeProfile.profileName)|\(store.teamSync.syncing)") { await store.ensureVideoRecipes() }
        // The recipe in use saved again in Recipes: its new version takes over.
        .onChange(of: store.nanoRecipe?.version) { _, _ in if pageVisible { store.nanoSyncRecipe() } }
        .onChange(of: pageVisible) { _, visible in if !visible { store.nanoStopReelPlay() } }
        .unreviewedTranscriptAlert([.nano])
        .onDisappear { store.nanoStopReelPlay() }
        // The rough cut sheet's Apply.
        .onAssistantCommand("\(NanoBatch.namespace).") { command in
            if command.actionID == WizardAssistant.applyFramingAction, let framing = command.text {
                store.nanoSet("framing", .string(framing))
            }
        }
    }

    /// Space plays and Return adds the dragged words, on step 3 only. No key
    /// changes a passage while its words are being edited.
    private func handleUnhandledKey(_ event: NSEvent) -> Bool {
        let nano = store.nano
        guard pageVisible, store.wizardMode == .nano, nano.step == .transcript, nano.video != nil, nano.wordsDraft == nil,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 49: // Space: as the transcript's Play button
            let playing = nano.playback.isPlaying
            store.nanoStopReelPlay()
            if !playing { nano.playback.play() }
        case 36, 76: // Return
            guard let range = nano.wordRange else { return false }
            store.nanoAdd(range)
        default: return false
        }
        return true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let nano = store.nano
        guard pageVisible, store.wizardMode == .nano, nano.step == .transcript, nano.video != nil, nano.wordsDraft == nil else { return false }
        if event.keyCode == 123 || event.keyCode == 124, event.modifierFlags.contains(.option) {
            let left = event.keyCode == 123
            store.nanoStep(event.modifierFlags.contains(.shift)
                ? (left ? .wordBefore : .dropFirstWord) : (left ? .dropLastWord : .wordAfter))
            return true
        }
        guard event.modifierFlags.intersection([.option, .shift, .command]).isEmpty else { return false }
        switch event.keyCode {
        case 51, 117: // Delete
            guard nano.wordRange == nil, let id = nano.selectedClipID else { return false }
            if nano.language == nil { store.nanoEdit { $0.remove(id) } } else { store.nanoChoose(.leaveOut, passage: id) }
        case 53: // Esc
            guard nano.wordRange != nil || nano.selectedClipID != nil else { return false }
            nano.clearSelection()
        default: return false
        }
        return true
    }
}

// MARK: - Footer

/// What the step is about on the left; Back (⌘[) and Continue (⌘↩) on the
/// right. Step 4's Generate carries ⌘↩ itself.
private struct NanoFooter: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let nano = store.nano
        let facts = store.nanoFacts
        let blocker = NanoStep.blocker(at: nano.step, facts)
        HStack(spacing: Theme.spaceM) {
            caption
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: Theme.spaceS)
            if nano.step == .transcript, !store.nanoUsesWholeClip {
                Button { store.nanoOpenSeveral() } label: {
                    Label("Several Reels…", systemImage: "square.stack").lineLimit(1).fixedSize()
                }
                .disabled(nano.draftKey == nil || nano.content.rows.isEmpty)
                .help("See every reel the AI finds in this video, pick the ones you want and make them all at once")
            }
            if nano.step != .video {
                Button { store.nanoBack() } label: {
                    Label("Back", systemImage: "chevron.left").lineLimit(1).fixedSize()
                }
                .keyboardShortcut("[", modifiers: .command)
                .help(nano.watchingID != nil ? "Back to the preview (⌘[)" : "Back to \(nano.step.previous?.title ?? "") (⌘[)")
            }
            if nano.step != .preview {
                Button { store.nanoContinue() } label: {
                    Text("Continue").lineLimit(1).fixedSize().frame(minWidth: 80)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(blocker != nil)
                .help(blocker ?? "Go on to \(nano.step.next?.title ?? "") (⌘↩)")
            }
        }
        .controlSize(.large)
        .padding(.horizontal, Theme.spaceM)
        .padding(.vertical, Theme.spaceS)
    }

    @ViewBuilder
    private var caption: some View {
        let nano = store.nano
        switch nano.step {
        case .video:
            if let video = nano.video {
                Text("\(Text(video.filename).fontWeight(.semibold).foregroundStyle(.primary)) · \(video.duration.timecode) · \(NanoVideoStatus.summary(video, store: store))")
            } else {
                Text("Pick a video. Fights and training are made in Express or Full.")
            }
        case .recipe:
            Text("The recipe sets the look. You choose passages and languages next.")
        case .transcript:
            let clips = nano.draft.clips
            let brolls = NanoBRollRules.numbered(clips).count
            let extra = brolls == 0 ? "" : " · \(brolls) B-roll"
            if clips.isEmpty {
                Text("Drag across the transcript, or press \(store.nanoUsesWholeClip ? "Whole Clip" : "Suggest Passages").")
            } else if store.nanoUsesWholeClip {
                Text("Whole clip · \(nano.draft.duration.timecode)\(extra)")
            } else {
                let tabs = nano.video.map(store.nanoLanguageTabs) ?? [nil]
                if tabs.count > 1, let video = nano.video {
                    // Only the versions that will be made.
                    let skipped = nano.skippedLanguages[video.id] ?? []
                    let lengths = tabs.filter { !skipped.contains(NanoModel.languageKey($0)) }.map { "\(store.nanoLanguageName($0, video: video)) \(NanoPassagePick.clock(nano.reading($0).seconds))" }
                    Text("\(clips.count) passage\(clips.count == 1 ? "" : "s") · \(lengths.joined(separator: " · "))\(extra)")
                } else {
                    Text("\(clips.count) passage\(clips.count == 1 ? "" : "s") · \(nano.draft.duration.timecode)\(extra)")
                }
            }
        case .preview:
            Text(nano.watchingID != nil ? "Another from This Video keeps the recipe and goes back to step 3."
                 : "Tick the versions to make and check their titles. The rest comes from the recipe.")
        }
    }
}

// MARK: - Step bar

/// Video › Recipe › Transcript › Preview, in the AI Wizard's tab row. A
/// finished step shows what was chosen and goes back on a click.
struct NanoStepBar: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(showsChoices: true)
            bar(showsChoices: false)
        }
    }

    private func bar(showsChoices: Bool) -> some View {
        let nano = store.nano
        let facts = store.nanoFacts
        return HStack(spacing: 2) {
            ForEach(NanoStep.allCases, id: \.self) { step in
                if step != .video {
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
                item(step, current: nano.step, facts: facts, showsChoices: showsChoices)
            }
            madeMenu
        }
        .fixedSize()
    }

    private func item(_ step: NanoStep, current: NanoStep, facts: NanoStep.Facts, showsChoices: Bool) -> some View {
        let open = step == current
        let reached = max(current, store.nano.reached)
        let done = !open && step <= reached && step <= NanoStep.reachable(facts)
        return Button { if step != store.nano.step { store.nanoGo(step) } } label: {
            HStack(spacing: 5) {
                Group {
                    if done {
                        Image(systemName: "checkmark.circle")
                    } else {
                        Image(systemName: open ? "\(step.number).circle.fill" : "\(step.number).circle")
                    }
                }
                .foregroundStyle(open ? Color.accentColor : .secondary)
                Text(step.title).fontWeight(open || done ? .semibold : .regular)
                    .foregroundStyle(open || done ? .primary : .secondary)
                if done, showsChoices, let choice = choice(step) {
                    Text(choice).foregroundStyle(.secondary).truncationMode(.tail).frame(maxWidth: 170, alignment: .leading)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(open ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderlessHover)
        .disabled(!NanoStep.canOpen(step, from: current, reached: store.nano.reached, facts))
        .help(done ? "\(step < current ? "Back" : "Go") to \(step.title)" : open ? "Step \(step.number): \(step.title)" : "Step \(step.number): \(step.title), after the steps before it")
        .accessibilityLabel("Step \(step.number), \(step.title)\(done ? ", done" : open ? ", current" : "")")
    }

    private func choice(_ step: NanoStep) -> String? {
        let nano = store.nano
        switch step {
        case .video: return nano.video?.filename
        case .recipe: return store.nanoRecipe?.name
        case .transcript:
            let count = nano.draft.clips.count
            return store.nanoUsesWholeClip ? "Whole clip, \(nano.draft.duration.timecode)"
                : "\(count) passage\(count == 1 ? "" : "s"), \(nano.draft.duration.timecode)"
        case .preview: return nil
        }
    }

    /// The reels made here, to watch again.
    @ViewBuilder
    private var madeMenu: some View {
        let finished = store.nano.finished.filter { $0.projectID == store.activeProjectID }
        if !finished.isEmpty {
            Menu {
                ForEach(finished) { reel in
                    let language = OutputLanguageGroups.versionLabel(reel).map { " · \($0)" } ?? ""
                    Button("\(reel.rationale.flatMap { $0.isEmpty ? nil : $0 } ?? reel.filename)\(language) · \(reel.duration.timecode)") {
                        store.nanoWatch(reel.id)
                    }
                }
            } label: {
                Text("\(finished.count) reel\(finished.count == 1 ? "" : "s")").lineLimit(1)
            }
            .fixedSize()
            .padding(.leading, Theme.spaceS)
            .help("Reels made in Nano: watch one again")
        }
    }
}

/// Space and Return after everything else in the window has passed on them,
/// so they still press a focused button, switch or menu.
private struct NanoUnhandledKeys: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    final class Last: NSResponder {
        var handle: (NSEvent) -> Bool = { _ in false }
        override func keyDown(with event: NSEvent) {
            if !event.isARepeat, handle(event) { return }
            super.keyDown(with: event)
        }
    }

    /// Puts `last` at the window's end of the responder chain while the view is in it.
    final class Anchor: NSView {
        let last = Last()
        private weak var joined: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== joined else { return }
            leave()
            guard let window else { return }
            last.nextResponder = window.nextResponder
            window.nextResponder = last
            joined = window
        }

        func leave() {
            var link: NSResponder? = joined
            while let current = link {
                if current.nextResponder === last { current.nextResponder = last.nextResponder; break }
                link = current.nextResponder
            }
            last.nextResponder = nil
            joined = nil
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.last.handle = handle
        return view
    }
    func updateNSView(_ view: Anchor, context: Context) { view.last.handle = handle }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.leave() }
}
