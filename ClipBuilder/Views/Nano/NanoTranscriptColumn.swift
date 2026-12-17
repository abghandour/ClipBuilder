import SwiftUI

/// Nano's step 3 transcript. Drag across words to add a passage; click one
/// word to select exactly that word. Passages show in the colour and number
/// they have in the reel.
struct NanoTranscriptColumn: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    @State private var fixing: FixTarget?
    @State private var doubtIndex = 0

    private struct FixTarget: Identifiable, Equatable {
        var id: TranscriptWordRules.WordID
        var heard: String
        var suggestion: String?
        var start: Double
        var end: Double
    }

    var body: some View {
        let nano = store.nano
        Group {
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
        .popover(item: $fixing, attachmentAnchor: .point(.bottom), arrowEdge: .bottom) { target in
            NanoWordFix(heard: target.heard, suggestion: target.suggestion,
                       hear: { hear(target.start, target.end) },
                       fix: { store.nanoFixWord(target.id, to: $0); fixing = nil },
                       keep: { store.nanoFixWord(target.id, to: nil); fixing = nil })
        }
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
                nano.playingClip = nil
                nano.wordRange = range
            },
            draftSpans: clips.enumerated().compactMap { index, clip in
                // The selected clip's own number is drawn from `range`.
                clip.id == nano.selectedClipID && nano.wordRange == nil ? nil
                    : TranscriptDraftSpan(number: index + 1, range: clip.range)
            },
            paintsDraftSpans: false, numbersLoneSpan: true, spanNoun: "Passage", clickSelectsSpan: false,
            currentSpanNumber: nano.wordRange == nil ? nano.selectedClipID.flatMap { nano.draft.number(of: $0) } : nil,
            onSelectSpan: { number in
                guard clips.indices.contains(number - 1) else { return }
                store.nanoSelect(clips[number - 1].id, jumps: false)
            },
            onDeleteSpan: { number in
                guard clips.indices.contains(number - 1) else { return }
                store.nanoChangePassage(clips[number - 1].id, .remove)
            },
            accessory: nano.content.doubts.isEmpty ? nil : AnyView(doubtButton),
            footer: AnyView(strip))
    }

    private var doubtButton: some View {
        let doubts = store.nano.content.doubts
        return Button {
            let doubt = doubts[doubtIndex % doubts.count]
            doubtIndex += 1
            store.nano.selectedClipID = nil
            store.nano.wordRange = doubt.start...max(doubt.start, doubt.end)
            store.nano.jump += 1
            store.nano.playback.seek(to: doubt.start)
            fixing = FixTarget(id: doubt.id, heard: TranscriptWordRules.parts(doubt.text).core,
                               suggestion: doubt.suggestion?.to, start: doubt.start, end: doubt.end)
        } label: {
            Label("\(doubts.count) unsure", systemImage: "questionmark.circle").lineLimit(1).fixedSize()
        }
        .controlSize(.small)
        .help("Words the transcriber was not sure of: go to the next one and fix it")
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
        let word = picked.count == 1 ? picked.first : nil
        let wordID = word.flatMap { NanoWords.wordID(for: $0, rows: nano.content.rows) }
        let row = NanoWords.row(at: range.lowerBound, rows: nano.content.rows)
        let clip = nano.draft.clips.first { $0.range.contains((range.lowerBound + range.upperBound) / 2) }
        return Menu("More") {
            if let clip, let number = nano.draft.number(of: clip.id) {
                Button("Adjust Passage \(number)") { store.nanoSelect(clip.id, jumps: false) }
            }
            if let word {
                Button("Fix Word…") {
                    guard let wordID else { return }
                    fixing = FixTarget(id: wordID, heard: TranscriptWordRules.parts(word.text).core,
                        suggestion: nano.content.doubts.first { $0.id == wordID }?.suggestion?.to,
                        start: word.start, end: word.end)
                }
                .disabled(wordID == nil)
            }
            if let row {
                Menu("This Line Is Said By") { speakers { store.nanoSetSpeaker($0, rows: [row]) } }
                Menu("This Whole Turn Is Said By") { speakers { store.nanoSetSpeaker($0, rows: store.nanoTurn(around: row)) } }
            }
            Divider()
            Button("Clear Selection") { nano.clearSelection() }
        }
        .fixedSize()
        .help("Fix the word or change who says it")
    }

    @ViewBuilder
    private func speakers(_ choose: @escaping (TranscriptRow.SpeakerAttribution) -> Void) -> some View {
        ForEach(store.nano.content.roster) { person in
            Button(person.displayName) { choose(.person(key: person.key)) }
        }
        Divider()
        Button("Unknown") { choose(.unknown) }
        Button("Whoever the Speaker Map Says") { choose(.automatic) }
    }

    private func hear(_ start: Double, _ end: Double) {
        let range = TranscriptWordRules.listenRange(start: start, end: end, duration: video.duration)
        store.nano.playback.play(from: range.lowerBound, until: range.upperBound)
    }
}

private struct NanoWordFix: View {
    let heard: String
    let suggestion: String?
    let hear: () -> Void
    let fix: (String) -> Void
    let keep: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Text("What was said?").font(.headline)
            TextField("Word", text: $text)
                .textFieldStyle(.roundedBorder).frame(width: 240).focused($focused)
                .onSubmit { if !typed.isEmpty, typed != heard { fix(typed) } }
            if let suggestion, suggestion != typed {
                Button("Use “\(suggestion)”") { text = suggestion }.controlSize(.small)
            }
            HStack {
                Button("Hear It", systemImage: "play.fill", action: hear)
                Spacer()
                Button("It’s Right", action: keep).help("Stop marking this word as unsure")
                Button("Fix") { fix(typed) }
                    .keyboardShortcut(.defaultAction).disabled(typed.isEmpty || typed == heard)
            }
            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
            Text("Fixed everywhere this transcript is used.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(Theme.spaceM)
        .onAppear { text = heard; focused = true }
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
