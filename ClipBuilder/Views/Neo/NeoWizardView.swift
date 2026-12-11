import SwiftUI

/// The AI Wizard's Neo tab: one video to one reel on one screen. The
/// transcript on the left, the recording in the middle, the reel and its
/// look on the right. See docs/Neo-Wizard-Plan.md.
struct NeoWizardView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible
    @AppStorage("neo.pane.recording") private var recordingWidth = 340.0
    @AppStorage("neo.pane.reel") private var reelWidth = 320.0

    private struct SourceKey: Equatable {
        var project: Int64?
        var videos: Int
        var scenes: Int
        var visible: Bool
    }

    private struct ContentKey: Equatable {
        var video: Int64?
        var transcripts: Int
        var scenes: Int
        var revision: Int
        var visible: Bool
    }

    var body: some View {
        let neo = store.neo
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            NeoTopBar()
            if let video = neo.video {
                columns(video)
            } else {
                chooseVideo
            }
        }
        .padding(Theme.spaceM)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .screenTitle("AI Wizard", subtitle: "Neo")
        .background {
            PodcastHighlightScreeningKeys(isActive: { false }, rate: { _ in }, other: handleKey)
            NeoUnhandledKeys(handle: handleUnhandledKey)
        }
        .task(id: SourceKey(project: store.activeProjectID, videos: store.videosVersion,
                            scenes: store.scenesVersion, visible: pageVisible)) {
            if pageVisible { await store.neoLoadSources() }
        }
        .task(id: ContentKey(video: neo.videoID, transcripts: store.transcriptCountsVersion,
                             scenes: store.scenesVersion, revision: neo.contentRevision, visible: pageVisible)) {
            if pageVisible { await store.neoLoadContent() }
        }
        .onChange(of: pageVisible) { _, visible in if !visible { neo.playback.pause() } }
        .onDisappear { neo.playback.pause() }
        .onChange(of: neo.playback.isPlaying) { _, playing in if !playing { playNextClip() } }
        // The rough cut sheet's Apply.
        .onAssistantCommand("\(NeoBatch.namespace).") { command in
            if command.actionID == WizardAssistant.applyFramingAction, let framing = command.text {
                store.neoSet("framing", .string(framing))
            }
        }
    }

    @ViewBuilder
    private var chooseVideo: some View {
        let neo = store.neo
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            if let error = neo.sourcesError {
                FormCaption(error, tone: .warning)
                Button("Try Again") { Task { await store.neoLoadSources() } }
            } else if neo.videos.isEmpty, neo.isLoadingSources {
                ProgressView("Loading videos…")
            } else if neo.videos.isEmpty {
                ContentUnavailableView {
                    Label("No videos to make a reel from", systemImage: "film")
                } description: {
                    Text("Transcribe or analyze a video in Sources first.")
                } actions: {
                    Button("Open Sources") { store.requestedSection = .sources }
                }
            } else {
                Text("Which video is the reel from?").font(.headline)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: Theme.spaceM, alignment: .top)],
                              alignment: .leading, spacing: Theme.spaceM) {
                        ForEach(neo.videos) { video in
                            SourceCell(choice: SourceChoice(video), selected: false) { store.neoOpen(video) }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func columns(_ video: VideoRecord) -> some View {
        GeometryReader { geometry in
            let gap = TranscriptQAColumns.dividerWidth
            let reelLimit = max(270, min(520, geometry.size.width * 0.4))
            let reel = min(reelLimit, max(270, CGFloat(reelWidth)))
            let recordingLimit = max(240, geometry.size.width - reel - 2 * gap - 320)
            let recording = min(recordingLimit, max(240, CGFloat(recordingWidth)))
            HStack(spacing: 0) {
                NeoTranscriptColumn(video: video).frame(maxWidth: .infinity)
                TranscriptQAColumnDivider(column: .transcript, width: recording,
                    onResize: { recordingWidth = Double(min(recordingLimit, max(240, $0))) },
                    onReset: { recordingWidth = 340 }, isLeading: false)
                NeoRecordingColumn(video: video, width: recording).frame(width: recording)
                TranscriptQAColumnDivider(column: .transcript, width: reel,
                    onResize: { reelWidth = Double(min(reelLimit, max(270, $0))) },
                    onReset: { reelWidth = 320 }, isLeading: false)
                NeoReelColumn(video: video).padding(.leading, Theme.spaceS).frame(width: reel)
            }
        }
    }

    /// Play Clips: one clip ended by itself, so the next one starts.
    private func playNextClip() {
        let neo = store.neo
        guard let index = neo.playingClip, neo.draft.clips.indices.contains(index) else { return }
        let next = index + 1
        guard neo.playback.time >= neo.draft.clips[index].end - 0.2, neo.draft.clips.indices.contains(next) else {
            neo.playingClip = nil
            return
        }
        neo.playingClip = next
        neo.playback.play(from: neo.draft.clips[next].start, until: neo.draft.clips[next].end)
    }

    private func handleUnhandledKey(_ event: NSEvent) -> Bool {
        let neo = store.neo
        guard pageVisible, store.wizardMode == .neo, neo.video != nil,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 49: // Space
            guard neo.watchingID == nil, !neo.showsLook else { return false }
            neo.playingClip = nil
            neo.playback.togglePlay()
        case 36, 76: // Return
            guard let range = neo.wordRange else { return false }
            store.neoAdd(range)
        default: return false
        }
        return true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let neo = store.neo
        guard pageVisible, store.wizardMode == .neo, neo.video != nil else { return false }
        if event.keyCode == 123 || event.keyCode == 124, event.modifierFlags.contains(.option) {
            let left = event.keyCode == 123
            store.neoStep(event.modifierFlags.contains(.shift)
                ? (left ? .wordBefore : .dropFirstWord) : (left ? .dropLastWord : .wordAfter))
            return true
        }
        guard event.modifierFlags.intersection([.option, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 51, 117: // Delete
            guard neo.wordRange == nil, let id = neo.selectedClipID else { return false }
            store.neoEdit { $0.remove(id) }
        case 53: // Esc
            guard neo.wordRange != nil || neo.selectedClipID != nil else { return false }
            neo.clearSelection()
        default: return false
        }
        return true
    }
}

/// Space and Return after everything else in the window has passed on them,
/// so they still press a focused button, switch or menu.
private struct NeoUnhandledKeys: NSViewRepresentable {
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

/// The video the reel is from, and Undo.
private struct NeoTopBar: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let neo = store.neo
        HStack(spacing: Theme.spaceS) {
            if let video = neo.video {
                SourcePickerButton(title: "Video", choices: neo.videos.map(SourceChoice.init), selection: SourceChoice(video),
                                   placeholder: "Choose a video", caption: "Choose the video the reel is from.") { choice in
                    guard let picked = neo.videos.first(where: { $0.url.path == choice.id }), picked.id != video.id else { return }
                    store.neoOpen(picked)
                }
                .help("Make the reel from another video. This reel is kept.")
                Text("\(video.type?.label ?? "Video") · \(video.duration.timecode)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Spacer(minLength: Theme.spaceS)
                ControlGroup {
                    Button("Undo", systemImage: "arrow.uturn.backward") { store.neoEdit { $0.undo() } }
                        .keyboardShortcut("z", modifiers: .command)
                        .disabled(!neo.draft.canUndo).help("Undo the last change to the clips (⌘Z)")
                    Button("Redo", systemImage: "arrow.uturn.forward") { store.neoEdit { $0.redo() } }
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                        .disabled(!neo.draft.canRedo).help("Redo (⇧⌘Z)")
                }
                .labelStyle(.iconOnly).fixedSize()
            }
        }
    }
}
