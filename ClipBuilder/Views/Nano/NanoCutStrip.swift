import SwiftUI

/// Under step 3's transcript: what is selected and what can be done with it.
/// A passage, or words not in the reel yet, show the words at both ends of
/// the cut, each beside the arrows that move it.
struct NanoCutStrip: View {
    @Environment(AppStore.self) private var store
    let onEditTranscript: () -> Void

    /// Which of the strip's states is on.
    private enum Kind {
        case passage(NanoClip, number: Int)
        /// Words dragged over in a dub's tab, for one of its passages or none.
        case dubWords(Int?)
        /// Words of a passage already in the reel.
        case reelWords
        case newWords
    }

    var body: some View {
        let nano = store.nano
        Group {
            if let range = nano.wordRange, nano.isSpanning {
                // The length while dragging, to aim for the reel's.
                Text(measure(range)).font(.callout.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let range = nano.wordRange, nano.language != nil {
                cut(range, .dubWords(store.nanoPassage(for: range).flatMap { nano.draft.number(of: $0.id) }))
            } else if let range = nano.wordRange {
                cut(range, NanoBRollRules.passage(holding: range, in: nano.draft.clips) != nil ? .reelWords : .newWords)
            } else if let clip = nano.selectedClip, let number = nano.draft.number(of: clip.id) {
                // The handle being dragged, before it is let go.
                cut(nano.trimRange ?? clip.range, .passage(clip, number: number))
            } else {
                Text(nano.language.map { "Click a passage to move its ends in the \(DubLanguageChoices.languageName($0)) version. Passages are added in the original's tab." }
                     ?? "Drag across words to add a passage. Double-click selects a sentence, the margin a whole turn, Shift-click extends.")
                    .font(.caption).foregroundStyle(.secondary).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .controlSize(.small)
        .frame(minHeight: 24)
    }

    // MARK: The cut

    private func cut(_ range: ClosedRange<Double>, _ kind: Kind) -> some View {
        let words = NanoCut(range, words: store.nano.words)
        return ViewThatFits(in: .horizontal) {
            wide(range, words, kind)
            narrow(range, words, kind, labels: true)
            narrow(range, words, kind, labels: false)
        }
    }

    /// The arrows stay put while the words beside them change, so one can be
    /// pressed again and again. The ideal widths are fixed for the same
    /// reason: the layout must not change with the length of a word.
    private func wide(_ range: ClosedRange<Double>, _ words: NanoCut, _ kind: Kind) -> some View {
        HStack(spacing: Theme.spaceS) {
            badge(kind)
            HStack(spacing: Theme.spaceS) {
                arrows(.start)
                HStack(spacing: Theme.spaceXS) {
                    leftOut(words.before).truncationMode(.head)
                    kept(words.first).truncationMode(.tail).layoutPriority(1)
                }
            }
            .frame(minWidth: 0, idealWidth: 230, maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Starts with \(words.first)")
            play(range, label: length(range))
            HStack(spacing: Theme.spaceS) {
                HStack(spacing: Theme.spaceXS) {
                    kept(words.last).truncationMode(.head).layoutPriority(1)
                    leftOut(words.after).truncationMode(.tail)
                }
                arrows(.end)
            }
            .frame(minWidth: 0, idealWidth: 230, maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Ends with \(words.last)")
            Divider().frame(height: 16)
            actions(range, kind, labels: true)
        }
    }

    private func narrow(_ range: ClosedRange<Double>, _ words: NanoCut, _ kind: Kind, labels: Bool) -> some View {
        HStack(spacing: Theme.spaceS) {
            badge(kind)
            Text(length(range)).font(.callout.monospacedDigit().weight(.semibold)).lineLimit(1).fixedSize()
            HStack(spacing: Theme.spaceXS) { edgeName("Start"); arrows(.start) }
            HStack(spacing: Theme.spaceXS) { edgeName("End"); arrows(.end) }
            Spacer(minLength: 0)
            play(range, label: nil)
            actions(range, kind, labels: labels)
        }
    }

    private func edgeName(_ name: String) -> some View {
        Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
    }

    @ViewBuilder
    private func badge(_ kind: Kind) -> some View {
        if case .passage(_, let number) = kind {
            // As its row in Your reel.
            Text("\(number)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.black)
                .frame(minWidth: 18, minHeight: 18)
                .background(RangeReviewPalette.bar(RangeReviewPalette.slot(number - 1, family: .transcript)),
                            in: RoundedRectangle(cornerRadius: 4))
                .fixedSize()
                .accessibilityLabel("Passage \(number)")
        }
    }

    private func leftOut(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(1)
    }

    /// In the selection's colour, as the same words are in the transcript.
    private func kept(_ text: String) -> some View {
        Text(text).font(.callout).lineLimit(1)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(TranscriptQAWordCursor.selectionColor, in: RoundedRectangle(cornerRadius: 3))
    }

    private func arrows(_ edge: TranscriptQATrim.Edge) -> some View {
        let isStart = edge == .start
        let name = isStart ? "Start" : "End", keys = isStart ? "⇧⌥" : "⌥"
        return ControlGroup {
            Button("\(name) one word earlier", systemImage: "chevron.left") {
                step(isStart ? .wordBefore : .dropLastWord, sentence: isStart ? .sentenceBefore : .dropLastSentence)
            }
            .help("\(name) one word earlier (\(keys)←). Option-click: one sentence.")
            Button("\(name) one word later", systemImage: "chevron.right") {
                step(isStart ? .dropFirstWord : .wordAfter, sentence: isStart ? .dropFirstSentence : .sentenceAfter)
            }
            .help("\(name) one word later (\(keys)→). Option-click: one sentence.")
        }
        .labelStyle(.iconOnly).fixedSize()
    }

    private func step(_ word: TranscriptQATrim.Step, sentence: TranscriptQATrim.Step) {
        let option = (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.option)
        store.nanoStep(option ? sentence : word)
    }

    // MARK: Actions

    private func play(_ range: ClosedRange<Double>, label: String?) -> some View {
        Button {
            // Exactly the selection, no run-in or run-out: this is how the
            // cut will sound (user, December 24, 2026).
            store.nanoStopReelPlay()
            store.nano.playback.play(from: range.lowerBound, until: range.upperBound, alwaysStop: true)
        } label: {
            if let label {
                Label(label, systemImage: "play.fill").monospacedDigit().lineLimit(1)
            } else {
                Image(systemName: "play.fill")
            }
        }
        .fixedSize()
        .help("Hear it: \(range.lowerBound.timecode) – \(range.upperBound.timecode)")
        .accessibilityLabel("Play the selection")
        .accessibilityValue(measure(range))
    }

    @ViewBuilder
    private func actions(_ range: ClosedRange<Double>, _ kind: Kind, labels: Bool) -> some View {
        switch kind {
        case .passage(let clip, _) where store.nano.language != nil:
            if let language = store.nano.language.map(DubLanguageChoices.languageName),
               let passage = store.nano.reading(store.nano.language).entries.first(where: { $0.id == clip.id })?.passage {
                Text("\(language) only").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                if passage.state == .custom || passage.state == .suggested {
                    action("Match Original", "arrow.uturn.backward", labels: labels) { store.nanoChoose(.matchOriginal, passage: clip.id) }
                        .help("Start and end where the original does")
                }
            }
        case .dubWords(let number):
            if let number {
                action("Use for Passage \(number)", "checkmark", labels: labels) { store.nanoUseWords(range) }
                    .buttonStyle(.borderedProminent)
                    .help("Passage \(number) plays exactly these words in this language (Return)")
            } else {
                Text("Not in a passage").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .help("Add passages in the original's tab; a dub has the same ones")
            }
        case .passage(let clip, let number):
            action("Remove", "xmark", labels: labels) { store.nanoChangePassage(clip.id, .remove) }
                .help("Take passage \(number) out of the reel. Undo brings it back.")
        case .reelWords:
            action("Remove from Reel", "xmark", labels: labels) { store.nanoRemoveWords(range) }
                .help("Take these words out of the reel. Undo brings them back.")
            wordMenu(range)
        case .newWords:
            action("Add Passage", "plus", labels: labels) { store.nanoAdd(range) }
                .buttonStyle(.borderedProminent)
                .help("Add this as a passage (Return)")
        }
    }

    private func action(_ title: String, _ icon: String, labels: Bool, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            if labels { Label(title, systemImage: icon).lineLimit(1) } else { Image(systemName: icon) }
        }
        .fixedSize()
        .accessibilityLabel(title)
    }

    private func wordMenu(_ range: ClosedRange<Double>) -> some View {
        let nano = store.nano
        let clip = nano.draft.clips.first { $0.range.contains((range.lowerBound + range.upperBound) / 2) }
        return Menu("More") {
            if let clip, let number = nano.draft.number(of: clip.id) {
                Button("Adjust Passage \(number)") { store.nanoSelect(clip.id, jumps: false) }
            }
            Button("Edit Transcript…", action: onEditTranscript)
            Divider()
            Button("Clear Selection") { nano.clearSelection() }
        }
        .fixedSize()
        .help("Adjust the passage, or open the transcript sheet to fix words and speakers")
    }

    private func length(_ range: ClosedRange<Double>) -> String {
        String(format: "%.1f s", range.upperBound - range.lowerBound)
    }

    /// "17.3 s · 51 words"
    private func measure(_ range: ClosedRange<Double>) -> String {
        let count = NanoWords.count(in: range, words: store.nano.words)
        return length(range) + " · \(count) word\(count == 1 ? "" : "s")"
    }
}

/// The reel's length against the one aimed for, and what adding the selected
/// words would make it. A mark shows the target.
struct NanoLengthBar: View {
    var fraction: Double
    var tint: Color
    var added: Double?
    var addedTint: Color
    var showsTarget: Bool

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(.quaternary)
                if let added { Rectangle().fill(addedTint).frame(width: width * added) }
                Rectangle().fill(tint).frame(width: width * fraction)
            }
            .clipShape(Capsule())
            .overlay(alignment: .leading) {
                if showsTarget {
                    Rectangle().fill(Color.primary.opacity(0.7)).frame(width: 2, height: 12)
                        .offset(x: width * NanoPassagePick.targetFraction - 1)
                }
            }
        }
        .frame(height: 6)
        .padding(.vertical, 3)
    }
}
