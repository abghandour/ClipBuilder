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

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            // One row for the column: its title, the reel's Undo / Redo, Play
            // and the transcript sheet. The panel draws no title of its own.
            HStack(spacing: Theme.spaceS) {
                Text("Transcript").font(.headline).lineLimit(1).fixedSize()
                Spacer(minLength: Theme.spaceS)
                undoRedo
                playButton
                editButton
            }
            NanoReviewChips(video: video)
            content
        }
        .sheet(isPresented: $editingTranscript, onDismiss: {
            // Words or speakers fixed in the sheet: read the transcript again.
            store.nano.contentRevision += 1
        }) {
            TranscriptSheet(video: video).environment(store)
        }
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
                    Button("Try Again") { Task { await store.nanoLoadContent() } }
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
        let clips = nano.draft.clips
        return TranscriptQAWordPanel(
            transcript: nano.content.transcript, videoID: video.id,
            translationLanguages: [], translationsByLanguage: [:], preferredTranslationLanguage: nil,
            sectionID: nano.jump, range: nano.markedRange,
            otherRanges: clips.enumerated().map { index, clip in
                RangeReviewMarkedRange(range: clip.range, paletteIndex: RangeReviewPalette.slot(index, family: .transcript),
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
                nano.isSpanning = true
                nano.trimRange = nil
                nano.wordRange = range
            },
            // No numbers or remove buttons floating over the words: each
            // passage's colour matches its numbered row in Your reel, which
            // has the remove button (user, December 20, 2026).
            spanNoun: "Passage", clickSelectsSpan: false,
            footer: AnyView(strip), showsTitle: false, showsTurnLengths: true)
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

    private var editButton: some View {
        let doubts = store.nano.content.doubts.count
        return Button { editingTranscript = true } label: {
            Label(doubts == 0 ? "Edit Transcript…" : "Edit Transcript… · \(doubts) unsure", systemImage: "pencil")
                .lineLimit(1).fixedSize()
        }
        .help(doubts == 0 ? "Fix words and speakers in the transcript sheet"
              : "Fix words and speakers in the transcript sheet. \(doubts) words the transcriber was not sure of are marked there.")
    }

    /// What can be done with the selection.
    @ViewBuilder
    private var strip: some View {
        let nano = store.nano
        if let range = nano.wordRange, !nano.isSpanning, NanoBRollRules.passage(holding: range, in: nano.draft.clips) != nil {
            // Words already in the reel: take them out, or hear them.
            HStack(spacing: Theme.spaceS) {
                let picked = nano.words.filter { TranscriptQATrim.contains($0, in: range) }
                Text(String(format: "%.1f s · %d word%@", range.upperBound - range.lowerBound, picked.count, picked.count == 1 ? "" : "s"))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                Button("Remove from Reel", systemImage: "xmark") { store.nanoRemoveWords(range) }
                    .lineLimit(1).fixedSize().help("Take these words out of the reel. Undo brings them back.")
                Button("Play", systemImage: "play.fill") { hear(range.lowerBound, range.upperBound) }
                    .lineLimit(1).fixedSize()
                wordMenu(range: range, picked: picked)
            }
            .controlSize(.small)
        } else if let range = nano.wordRange, !nano.isSpanning {
            HStack(spacing: Theme.spaceS) {
                let picked = nano.words.filter { TranscriptQATrim.contains($0, in: range) }
                Text(picked.count == 1 ? "“\(picked[0].text)”" : "\(picked.count) words")
                    .truncationMode(.tail)
                Text(range.lowerBound.timecode).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                Button("Add Passage", systemImage: "plus") { store.nanoAdd(range) }
                    .lineLimit(1).fixedSize()
                    .help("Add this as a passage (Return)")
                wordMenu(range: range, picked: picked)
            }
            .controlSize(.small)
        } else if let clip = nano.selectedClip, let number = nano.draft.number(of: clip.id) {
            HStack(spacing: Theme.spaceS) {
                Text("Passage \(number)").fontWeight(.semibold).fixedSize()
                Text("\(clip.start.timecode) – \(clip.end.timecode)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                stepper("Start", earlier: .wordBefore, later: .dropFirstWord)
                stepper("End", earlier: .dropLastWord, later: .wordAfter)
            }
            .controlSize(.small)
        } else {
            Text("Drag across words to add a passage. Click a word to go there.")
                .font(.caption).foregroundStyle(.secondary).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func stepper(_ name: String, earlier: TranscriptQATrim.Step, later: TranscriptQATrim.Step) -> some View {
        HStack(spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Button("\(name) one word earlier", systemImage: "chevron.left") { store.nanoStep(earlier) }
                .help("\(name) one word earlier (\(name == "Start" ? "⇧⌥←" : "⌥←"))")
            Button("\(name) one word later", systemImage: "chevron.right") { store.nanoStep(later) }
                .help("\(name) one word later (\(name == "Start" ? "⇧⌥→" : "⌥→"))")
        }
        .labelStyle(.iconOnly).buttonStyle(.borderlessHover).fixedSize()
    }

    private func wordMenu(range: ClosedRange<Double>, picked: [TranscriptQATrim.Word]) -> some View {
        let nano = store.nano
        let clip = nano.draft.clips.first { $0.range.contains((range.lowerBound + range.upperBound) / 2) }
        return Menu("More") {
            if let clip, let number = nano.draft.number(of: clip.id) {
                Button("Adjust Passage \(number)") { store.nanoSelect(clip.id, jumps: false) }
            }
            Button("Edit Transcript…") { editingTranscript = true }
            Divider()
            Button("Clear Selection") { nano.clearSelection() }
        }
        .fixedSize()
        .help("Adjust the passage, or open the transcript sheet to fix words and speakers")
    }

    private func hear(_ start: Double, _ end: Double) {
        let range = TranscriptWordRules.listenRange(start: start, end: end, duration: video.duration)
        store.nano.playback.play(from: range.lowerBound, until: range.upperBound)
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
