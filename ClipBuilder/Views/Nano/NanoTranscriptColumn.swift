import SwiftUI

/// Nano's step 3 transcript. Drag across words to add a passage; click one
/// word to select exactly that word. Passages show in the colour and number
/// they have in the reel. Read-only for the words and speakers (user rule,
/// December 20, 2026): Edit Transcript… opens the transcript sheet, where
/// every correction is made.
struct NanoTranscriptColumn: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    @State private var editingTranscript = false
    /// Names in a margin or coloured words, remembered across launches.
    @AppStorage(TranscriptWordLayout.key) private var layoutRaw = TranscriptWordLayout.colors.rawValue
    private var layout: TranscriptWordLayout { .remembered(layoutRaw) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            // One row for the column: its title, the reel's Undo / Redo, Play
            // and the transcript sheet. The panel draws no title of its own.
            header
            content
        }
        .sheet(isPresented: $editingTranscript, onDismiss: {
            // Words or speakers fixed in the sheet: read the transcript again.
            store.nano.contentRevision += 1
        }) {
            TranscriptSheet(video: video).environment(store)
        }
    }

    /// Only the edit button is built per width: the review button holds an
    /// open sheet, which would close when the width picked another copy.
    private var header: some View {
        HStack(spacing: Theme.spaceS) {
            Text("Transcript").font(.headline).lineLimit(1).fixedSize()
            layoutToggle
            NanoReviewButton(video: video)
            Spacer(minLength: Theme.spaceS)
            undoRedo
            playButton
            ViewThatFits(in: .horizontal) {
                editButton(short: false)
                editButton(short: true)
            }
            .layoutPriority(1)
        }
    }

    private var layoutToggle: some View {
        Picker("Transcript layout", selection: Binding(get: { layout }, set: { layoutRaw = $0.rawValue })) {
            ForEach(TranscriptWordLayout.dense, id: \.self) { option in
                Image(systemName: option == .names ? "person.text.rectangle" : "arrow.right.and.line.vertical.and.arrow.left")
                    .accessibilityLabel(option.title).tag(option)
            }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("Left: speaker and time beside the words. Right: concise, words in their speaker's color with initials.")
    }

    private var content: some View {
        let nano = store.nano
        return Group {
            if nano.contentVideoID != video.id, let error = nano.contentError {
                ContentUnavailableView {
                    Label("Could not read this video", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { nano.readContentAgain() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if nano.contentVideoID != video.id {
                ProgressView("Loading the transcript…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if nano.content.transcript.lines.isEmpty {
                ContentUnavailableView {
                    Label("No transcript", systemImage: "text.bubble")
                } description: {
                    Text("Transcribe this video in Sources to pick passages from what is said.")
                } actions: {
                    Button("Open Sources") { store.requestedSection = .sources }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                panel
            }
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
    }

    private var undoRedo: some View {
        let nano = store.nano
        return ControlGroup {
            Button("Undo", systemImage: "arrow.uturn.backward") { store.nanoEdit { $0.undo() } }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!nano.draft.canUndo).help("Undo the last change to the passages (⌘Z)")
            Button("Redo", systemImage: "arrow.uturn.forward") { store.nanoEdit { $0.redo() } }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!nano.draft.canRedo).help("Redo (⇧⌘Z)")
        }
        .labelStyle(.iconOnly).fixedSize()
    }


    private var panel: some View {
        let nano = store.nano
        let clips = nano.shownClips
        let language = nano.language
        return TranscriptQAWordPanel(
            transcript: nano.content.transcript, videoID: video.id,
            translationLanguages: [], translationsByLanguage: [:], preferredTranslationLanguage: nil,
            lineTranslations: language.map { code in
                nano.content.translations.first { LanguageFamily.same($0.key, code) }?.value ?? [:]
            },
            sectionID: nano.jump, range: nano.markedRange,
            otherRanges: clips.enumerated().map { index, clip in
                RangeReviewMarkedRange(range: clip.range, paletteIndex: RangeReviewPalette.slot((nano.draft.number(of: clip.id) ?? index + 1) - 1, family: .transcript),
                                       dimmed: nano.selectedClipID != nil && nano.selectedClipID != clip.id)
            },
            playback: nano.playback, canTrim: nano.draftKey != nil,
            onSelect: { _ in },
            onPreview: { store.nanoMoveEdge($0, to: $1) },
            onCommit: { store.nanoCommitWords() },
            onCancel: {
                if nano.isSpanning { nano.wordRange = nil }
                nano.isSpanning = false
                nano.trimRange = nil
            },
            spanSelection: true,
            onSpanPreview: { range in
                if !nano.isSpanning { nano.isSpanning = true }
                nano.trimRange = nil
                nano.wordRange = range
            },
            // No numbers or remove buttons floating over the words: each
            // passage's colour matches its numbered row in Your reel, which
            // has the remove button (user, December 20, 2026).
            spanNoun: "Passage", clickSelectsSpan: false,
            footer: AnyView(NanoCutStrip { editingTranscript = true }), showsTitle: false, showsTurnLengths: true,
            layout: layout, onSelectRange: { store.nanoSelectWords($0, extends: $1) })
    }

    /// Plays the recording from the word last clicked, as Space does.
    private var playButton: some View {
        let playing = store.nano.playback.isPlaying
        return Button {
            store.nanoStopReelPlay()
            if !playing { store.nano.playback.play() }
        } label: {
            Label(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill")
                .lineLimit(1).fixedSize()
        }
        .fixedSize()
        .help(playing ? "Pause (Space)" : "Play from the word you clicked (Space)")
    }

    private func editButton(short: Bool) -> some View {
        let doubts = store.nano.content.doubts.count
        return Button { editingTranscript = true } label: {
            Label(short ? (doubts == 0 ? "Edit…" : "Edit… · \(doubts)")
                  : doubts == 0 ? "Edit Transcript…" : "Edit Transcript… · \(doubts) unsure", systemImage: "pencil")
                .lineLimit(1).fixedSize()
        }
        .help(doubts == 0 ? "Fix words and speakers in the transcript sheet"
              : "Fix words and speakers in the transcript sheet. \(doubts) words the transcriber was not sure of are marked there.")
    }
}

/// Each B-roll's colour, by its number in the reel (B1, B2…): its underline,
/// badge and list row.
enum NanoBRollPalette {
    static let colors: [Color] = [
        Color(red: 0.25, green: 0.78, blue: 0.88), Color(red: 1.0, green: 0.48, blue: 0.72),
        Color(red: 1.0, green: 0.84, blue: 0.04), Color(red: 0.19, green: 0.82, blue: 0.35),
        Color(red: 1.0, green: 0.62, blue: 0.04), Color(red: 0.75, green: 0.35, blue: 0.95),
    ]
    static func color(_ number: Int) -> Color { colors[(max(1, number) - 1) % colors.count] }
}

/// "B2" in the B-roll's colour.
struct NanoBRollBadge: View {
    let number: Int

    /// "B1, B2 and B3".
    static func names(_ numbers: [Int]) -> String {
        let names = numbers.map { "B\($0)" }
        return names.count <= 1 ? (names.first ?? "") : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    var body: some View {
        Label("B\(number)", systemImage: "film")
            .font(.caption2.weight(.bold)).foregroundStyle(.black)
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(NanoBRollPalette.color(number), in: RoundedRectangle(cornerRadius: 4))
            .lineLimit(1).fixedSize()
            .accessibilityLabel("B-roll \(number)")
    }
}
