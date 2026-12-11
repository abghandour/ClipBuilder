import SwiftUI

/// Neo's transcript. Drag across words to add a clip; click one word to
/// select exactly that word. Clips show in the colour and number they have
/// in the reel.
struct NeoTranscriptColumn: View {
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
        let neo = store.neo
        Group {
            if neo.contentVideoID != video.id, let error = neo.contentError {
                ContentUnavailableView {
                    Label("Could not read this video", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await store.neoLoadContent() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if neo.contentVideoID != video.id {
                ProgressView("Loading the transcript…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if neo.content.transcript.lines.isEmpty {
                ContentUnavailableView {
                    Label("No transcript", systemImage: "text.bubble")
                } description: {
                    Text(neo.content.moments.isEmpty ? "Transcribe this video in Sources to pick clips from what is said."
                         : "Add clips from the moments beside this.")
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
            NeoWordFix(heard: target.heard, suggestion: target.suggestion,
                       hear: { hear(target.start, target.end) },
                       fix: { store.neoFixWord(target.id, to: $0); fixing = nil },
                       keep: { store.neoFixWord(target.id, to: nil); fixing = nil })
        }
    }

    private var panel: some View {
        let neo = store.neo
        let clips = neo.draft.clips
        return TranscriptQAWordPanel(
            transcript: neo.content.transcript, videoID: video.id,
            translationLanguages: [], translationsByLanguage: [:], preferredTranslationLanguage: nil,
            sectionID: neo.jump, range: neo.markedRange,
            otherRanges: clips.enumerated().map { index, clip in
                RangeReviewMarkedRange(range: clip.range, paletteIndex: RangeReviewPalette.slot(index, family: .transcript),
                                       dimmed: neo.selectedClipID != nil && neo.selectedClipID != clip.id)
            },
            playback: neo.playback, canTrim: neo.draftKey != nil,
            onSelect: { _ in },
            onPreview: { store.neoMoveEdge($0, to: $1) },
            onCommit: { store.neoCommitWords() },
            onCancel: {
                if neo.isSpanning { neo.wordRange = nil }
                neo.isSpanning = false
                neo.trimRange = nil
            },
            spanSelection: true,
            onSpanPreview: { range in
                neo.isSpanning = true
                neo.trimRange = nil
                neo.playingClip = nil
                neo.wordRange = range
            },
            draftSpans: clips.enumerated().compactMap { index, clip in
                // The selected clip's own number is drawn from `range`.
                clip.id == neo.selectedClipID && neo.wordRange == nil ? nil
                    : TranscriptDraftSpan(number: index + 1, range: clip.range)
            },
            paintsDraftSpans: false, numbersLoneSpan: true, spanNoun: "Clip", clickSelectsSpan: false,
            currentSpanNumber: neo.wordRange == nil ? neo.selectedClipID.flatMap { neo.draft.number(of: $0) } : nil,
            onSelectSpan: { number in
                guard clips.indices.contains(number - 1) else { return }
                store.neoSelect(clips[number - 1].id, jumps: false)
            },
            onDeleteSpan: { number in
                guard clips.indices.contains(number - 1) else { return }
                store.neoEdit { $0.remove(clips[number - 1].id) }
            },
            accessory: neo.content.doubts.isEmpty ? nil : AnyView(doubtButton),
            footer: AnyView(strip))
    }

    private var doubtButton: some View {
        let doubts = store.neo.content.doubts
        return Button {
            let doubt = doubts[doubtIndex % doubts.count]
            doubtIndex += 1
            store.neo.selectedClipID = nil
            store.neo.wordRange = doubt.start...max(doubt.start, doubt.end)
            store.neo.jump += 1
            store.neo.playback.seek(to: doubt.start)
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
        let neo = store.neo
        if let range = neo.wordRange, !neo.isSpanning {
            HStack(spacing: Theme.spaceS) {
                let picked = neo.words.filter { TranscriptQATrim.contains($0, in: range) }
                Text(picked.count == 1 ? "“\(picked[0].text)”" : "\(picked.count) words")
                    .truncationMode(.tail)
                Text(range.lowerBound.timecode).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                Button("Add Clip", systemImage: "plus") { store.neoAdd(range) }
                    .lineLimit(1).fixedSize()
                    .help("Add this as a clip (Return)")
                wordMenu(range: range, picked: picked)
            }
            .controlSize(.small)
        } else if let clip = neo.selectedClip, let number = neo.draft.number(of: clip.id) {
            HStack(spacing: Theme.spaceS) {
                Text("Clip \(number)").fontWeight(.semibold).fixedSize()
                Text("\(clip.start.timecode) – \(clip.end.timecode)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                stepper("Start", earlier: .wordBefore, later: .dropFirstWord)
                stepper("End", earlier: .dropLastWord, later: .wordAfter)
            }
            .controlSize(.small)
        } else {
            Text("Drag across words to add a clip. Click a word to go there.")
                .font(.caption).foregroundStyle(.secondary).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func stepper(_ name: String, earlier: TranscriptQATrim.Step, later: TranscriptQATrim.Step) -> some View {
        HStack(spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Button("\(name) one word earlier", systemImage: "chevron.left") { store.neoStep(earlier) }
                .help("\(name) one word earlier (\(name == "Start" ? "⇧⌥←" : "⌥←"))")
            Button("\(name) one word later", systemImage: "chevron.right") { store.neoStep(later) }
                .help("\(name) one word later (\(name == "Start" ? "⇧⌥→" : "⌥→"))")
        }
        .labelStyle(.iconOnly).buttonStyle(.borderlessHover).fixedSize()
    }

    private func wordMenu(range: ClosedRange<Double>, picked: [TranscriptQATrim.Word]) -> some View {
        let neo = store.neo
        let word = picked.count == 1 ? picked.first : nil
        let wordID = word.flatMap { NeoWords.wordID(for: $0, rows: neo.content.rows) }
        let row = NeoWords.row(at: range.lowerBound, rows: neo.content.rows)
        let clip = neo.draft.clips.first { $0.range.contains((range.lowerBound + range.upperBound) / 2) }
        return Menu("More") {
            if let clip, let number = neo.draft.number(of: clip.id) {
                Button("Adjust Clip \(number)") { store.neoSelect(clip.id, jumps: false) }
            }
            if let word {
                Button("Fix Word…") {
                    guard let wordID else { return }
                    fixing = FixTarget(id: wordID, heard: TranscriptWordRules.parts(word.text).core,
                        suggestion: neo.content.doubts.first { $0.id == wordID }?.suggestion?.to,
                        start: word.start, end: word.end)
                }
                .disabled(wordID == nil)
            }
            if let row {
                Menu("This Line Is Said By") { speakers { store.neoSetSpeaker($0, rows: [row]) } }
                Menu("This Whole Turn Is Said By") { speakers { store.neoSetSpeaker($0, rows: store.neoTurn(around: row)) } }
            }
            Divider()
            Button("Clear Selection") { neo.clearSelection() }
        }
        .fixedSize()
        .help("Fix the word or change who says it")
    }

    @ViewBuilder
    private func speakers(_ choose: @escaping (TranscriptRow.SpeakerAttribution) -> Void) -> some View {
        ForEach(store.neo.content.roster) { person in
            Button(person.displayName) { choose(.person(key: person.key)) }
        }
        Divider()
        Button("Unknown") { choose(.unknown) }
        Button("Whoever the Speaker Map Says") { choose(.automatic) }
    }

    private func hear(_ start: Double, _ end: Double) {
        let range = TranscriptWordRules.listenRange(start: start, end: end, duration: video.duration)
        store.neo.playback.play(from: range.lowerBound, until: range.upperBound)
    }
}

private struct NeoWordFix: View {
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
