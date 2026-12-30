import SwiftUI

/// The reel's passages in order, a card each with all its words
/// (docs/Nano-Step3-Plan.md). Holding a card's top line folds the
/// cards to one line each, to drag it to another place; a click on it shows the passage in the transcript; dragging across words, over
/// speakers and cards alike, offers Add B-roll; a click on a B-roll's
/// number or coloured words selects it. Moving or removing a passage
/// carrying B-roll asks first, since its B-roll goes.
struct NanoReelCards: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    @Binding var folded: Bool
    /// The panel seeks this on a word click; the reel clock is not the
    /// recording's, so it plays nothing. Play goes through the store.
    @State private var idle = PodcastHighlightTrimPlayback()
    @State private var height: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames = TranscriptCardFrames()
    /// The passage being moved, from the moment the cards fold.
    @State private var lifted: Lifted?
    /// Waits for the hold, then for the cards to settle.
    @State private var holding: Task<Void, Never>?
    @State private var pointer = Pointer()
    /// The reel changed under the press (undo, a suggestion): the rest of
    /// the press does nothing.
    @State private var isDropped = false
    /// Resets by itself, also when the press is cancelled.
    @GestureState private var pressing = false

    struct Lifted {
        var id: UUID
        var layout: NanoReorderLayout
        var y: CGFloat
        /// Where each card was when they began to fold.
        var places: [ClosedRange<Double>]
        var isSettled = false
    }

    /// Where the pointer is now; moving it redraws nothing by itself.
    private final class Pointer { var y: CGFloat = 0 }

    private static let space = "nanoReelCards"
    /// From this many passages on, the words can be hidden.
    private static let foldsFrom = 5
    private var isFolded: Bool { folded && store.nano.draft.clips.count >= Self.foldsFrom }

    var body: some View {
        let nano = store.nano
        let clips = nano.draft.clips
        let transcript = NanoReelTranscript.make(clips, source: nano.content.transcript)
        let length = NanoReelClock.length(clips)
        TranscriptQAWordPanel(
            transcript: transcript, videoID: video.id,
            translationLanguages: [], translationsByLanguage: [:], preferredTranslationLanguage: nil,
            sectionID: 0, range: nano.reelRange ?? -1...(-1),
            otherRanges: [], playback: idle, canTrim: nano.draftKey != nil,
            onSelect: { _ in },
            onPreview: { edge, word in
                guard let range = nano.reelRange else { return }
                nano.reelRange = TranscriptQATrim.range(range, moving: edge, to: word, words: transcript.words,
                                                        limits: 0...max(0, length))
            },
            onCommit: { store.nanoCommitReelWords() },
            onCancel: {
                nano.reelSpanning = false
                nano.reelRange = nil
            },
            spanSelection: true,
            onSpanPreview: { range in
                nano.reelSpanning = true
                nano.selectedBRollID = nil
                nano.reelRange = range
            },
            underlines: NanoBRollRules.numbered(clips).map { item in
                // No "B1" on the words: the card's badge has it, in the same colour.
                TranscriptUnderline(range: NanoBRollRules.coveredRange(item.broll.range, words: transcript.words),
                                    color: NanoBRollPalette.color(item.number))
            },
            footer: AnyView(strip(transcript)),
            showsChrome: false, cards: cards(clips, transcript: transcript))
            .overlay {
                // Over the cards, which stay underneath: the drag is theirs.
                if let lifted {
                    NanoReorderList(clips: clips, lifted: lifted, fill: Self.fill, selectedFill: Self.selectedFill,
                                    foldTime: reduceMotion ? 0 : Self.foldTime)
                        .id(lifted.id)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
            .onChange(of: pressing) { _, pressed in
                guard !pressed else { return }
                putDown()
                isDropped = false
            }
            .onChange(of: clips.map(\.id)) {
                guard lifted != nil || holding != nil else { return }
                isDropped = true
                putDown()
            }
            .onDisappear { putDown() }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            .coordinateSpace(.named(Self.space))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The scroller sits in the column's margin, so the cards line
            // up with what is above them.
            .padding(.trailing, -16)
    }

    private func cards(_ clips: [NanoClip], transcript: TranscriptQATrim.Transcript) -> TranscriptCards {
        let nano = store.nano
        let lines = NanoReelTranscript.sections(clips, source: nano.content.transcript)
        let names = lines.map { range in
            transcript.lines[range].compactMap(\.speaker).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        }
        let warnings = Dictionary(nano.reading(nil).warnings(notes: nano.passageNotes, isDub: false).map { ($0.number, $0.text) },
                                  uniquingKeysWith: { first, _ in first })
        return TranscriptCards(
            sections: zip(clips, zip(lines, names)).map { .init(id: $0.id, lines: $1.0, namesTurns: $1.1.count > 1) },
            folded: isFolded, focus: nano.selectedClipID,
            fill: { index in
                clips[safe: index]?.id == nano.selectedClipID && nano.selectedClipID != nil ? Self.selectedFill : Self.fill
            },
            header: { index in
                guard let clip = clips[safe: index] else { return AnyView(EmptyView()) }
                return AnyView(NanoPassageHeader(clip: clip, index: index, count: clips.count, folded: isFolded, speakers: names[index],
                                                 brolls: NanoBRollRules.touching(clip.id, in: clips).map { ($0.number, $0.broll.id) })
                    .gesture(reorderGesture(clip.id)))
            },
            note: { index in
                guard let text = warnings[index + 1], let clip = clips[safe: index] else { return AnyView(EmptyView()) }
                return AnyView(Button { store.nanoSelect(clip.id) } label: {
                    Label(text, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).lineLimit(1).truncationMode(.tail)
                }
                .buttonStyle(.borderlessHover)
                .help("\(text) Click to adjust it.")
                .padding(.horizontal, Theme.spaceS).padding(.vertical, 4))
            },
            frames: frames, after: AnyView(NanoFoundList()))
    }

    /// Opaque, so the parts of a card join without seams.
    private static var fill: Color { blend(.labelColor, 0.06) }
    private static var selectedFill: Color { blend(.controlAccentColor, 0.22) }
    private static func blend(_ color: NSColor, _ share: CGFloat) -> Color {
        Color(nsColor: NSColor.windowBackgroundColor.blended(withFraction: share, of: color) ?? .controlBackgroundColor)
    }

    // MARK: Order

    /// A press on a card's top line. Let go soon it is a click; held, or
    /// moved, every card folds to one line, and once they have settled the
    /// passage follows the pointer. The press starts at once, before the
    /// words' own drag could take it.
    private func reorderGesture(_ id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .updating($pressing) { _, state, _ in state = true }
            .onChanged { value in
                pointer.y = value.location.y
                guard !isDropped, store.nano.draft.clips.count > 1 else { return }
                if holding == nil {
                    holding = Task {
                        try? await Task.sleep(for: Self.holdTime)
                        guard !Task.isCancelled else { return }
                        lift(id, startY: value.startLocation.y)
                    }
                }
                if lifted == nil {
                    if Self.moved(value) { lift(id, startY: value.startLocation.y) }
                } else if lifted?.isSettled == true {
                    lifted?.y = value.location.y
                }
            }
            .onEnded { value in
                let lifted = lifted
                putDown()
                guard !isDropped, let from = store.nano.draft.clips.firstIndex(where: { $0.id == id }) else { return }
                if let lifted, lifted.isSettled {
                    let place = lifted.layout.place(at: value.location.y)
                    if place != from { store.nanoChangePassage(id, .move(place - from)) }
                } else if !Self.moved(value) {
                    // One thing at a time: the words and B-roll let go.
                    store.nano.reelRange = nil
                    store.nano.selectedBRollID = nil
                    store.nanoSelect(id)
                }
            }
    }

    private static let holdTime = Duration.milliseconds(180)
    private static let foldTime = 0.2

    private static func moved(_ value: DragGesture.Value) -> Bool {
        abs(value.translation.height) > 4 || abs(value.translation.width) > 4
    }

    /// Fold the cards around the pressed one; the pointer takes it when they
    /// have settled.
    private func lift(_ id: UUID, startY: CGFloat) {
        let clips = store.nano.draft.clips
        guard lifted == nil, let from = clips.firstIndex(where: { $0.id == id }) else { return }
        holding?.cancel()
        let layout = NanoReorderLayout(from: from, count: clips.count, startY: startY, height: height)
        let places = NanoReorderLayout.places(tops: clips.map { frames.tops[$0.id].map(Double.init) },
                                              bottoms: clips.map { frames.bottoms[$0.id].map(Double.init) }, from: from, height: height)
        lifted = Lifted(id: id, layout: layout, y: startY, places: places)
        holding = Task {
            try? await Task.sleep(for: .seconds(reduceMotion ? 0 : Self.foldTime))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.12)) {
                lifted?.isSettled = true
                lifted?.y = pointer.y
            }
        }
    }

    private func putDown() {
        holding?.cancel()
        holding = nil
        guard lifted != nil else { return }
        withAnimation(.easeOut(duration: 0.15)) { lifted = nil }
    }

    // MARK: Under the cards

    /// What can be done with the reel's selection or the selected B-roll.
    @ViewBuilder
    private func strip(_ transcript: TranscriptQATrim.Transcript) -> some View {
        let nano = store.nano
        let clips = nano.draft.clips
        if let id = nano.selectedBRollID, let found = NanoBRollRules.numbered(clips).first(where: { $0.broll.id == id }) {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                HStack(spacing: Theme.spaceS) {
                    NanoBRollBadge(number: found.number)
                    Text(nano.brollLibrary.item(for: found.broll)?.name ?? "Missing footage")
                        .fontWeight(.semibold).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text(meta(found.broll.range, transcript: transcript, speakers: false))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                }
                HStack(spacing: Theme.spaceS) {
                    Button("Edit…") { nano.brollSheet = NanoBRollSheetRequest(kind: .edit(id)) }
                        .buttonStyle(.borderedProminent).lineLimit(1).fixedSize()
                        .help("Trim the footage: where it starts and stops")
                    Button("Change Scene…", systemImage: "arrow.left.arrow.right") {
                        nano.brollSheet = NanoBRollSheetRequest(kind: .changeScene(id))
                    }
                    .lineLimit(1).fixedSize().help("Pick other footage for the same words")
                    Button("Remove B-roll", systemImage: "trash", role: .destructive) { store.nanoRemoveBRoll(id) }
                        .labelStyle(.iconOnly).fixedSize().help("Remove this B-roll. Undo brings it back.")
                    Spacer(minLength: 0)
                    Button("Done") { nano.selectedBRollID = nil }.lineLimit(1).fixedSize()
                }
            }
            .controlSize(.small)
        } else if let range = nano.reelRange, !nano.reelSpanning {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text(meta(range, transcript: transcript, speakers: true))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).truncationMode(.tail)
                HStack(spacing: Theme.spaceS) {
                    Button("Add B-roll…", systemImage: "film") { nano.brollSheet = NanoBRollSheetRequest(kind: .add(range)) }
                        .buttonStyle(.borderedProminent).lineLimit(1).fixedSize()
                        .help("Cover these words with a scene or video")
                    Button("Play", systemImage: "play.fill") { store.nanoPlayReel(range) }
                        .lineLimit(1).fixedSize().help("Hear these words")
                    Spacer(minLength: 0)
                    Button("Deselect") { nano.reelRange = nil }.lineLimit(1).fixedSize()
                }
            }
            .controlSize(.small)
        } else {
            idleStrip
        }
    }

    /// Nothing selected: who speaks how long, how B-roll is added, and what
    /// concerns the whole reel.
    private var idleStrip: some View {
        let nano = store.nano
        let clips = nano.draft.clips
        // A stray word of nobody known would read "0:00".
        let speakers = NanoSpeakerTime.entries(clips, source: nano.content.transcript).filter { $0.seconds >= 0.5 }
        return VStack(alignment: .leading, spacing: Theme.spaceXS) {
            // One person's time is the reel's length.
            if speakers.count > 1 { NanoSpeakerTimeRow(entries: speakers) }
            HStack(spacing: Theme.spaceS) {
                Text(isFolded ? "Show the words to add B-roll." : "Drag across words to add B-roll.")
                    .font(.caption).foregroundStyle(.secondary).truncationMode(.tail)
                    .help("Drag across words to cover them with a scene or video. Click a B-roll's number or its coloured words to change it.")
                Spacer(minLength: 0)
                if clips.count >= Self.foldsFrom {
                    Button(isFolded ? "Show Words" : "Hide Words") {
                        nano.reelRange = nil
                        folded.toggle()
                    }
                    .fixedSize()
                    .help(isFolded ? "Show every passage's words" : "Show each passage as one line")
                }
                Button("Clear Reel") { store.nanoClearReel() }
                    .fixedSize().disabled(nano.draftKey == nil)
                    .help("Take every passage out of the reel, with their B-roll. Undo brings them back.")
            }
            .controlSize(.small)
        }
    }

    /// "4.1 s · 2 speakers · passages 1–2".
    private func meta(_ range: ClosedRange<Double>, transcript: TranscriptQATrim.Transcript, speakers: Bool) -> String {
        let pieces = NanoReelClock.pieces(range, in: store.nano.draft.clips)
        var parts = [String(format: "%.1f s", range.upperBound - range.lowerBound)]
        if speakers {
            let names = Set(transcript.lines.filter { TranscriptQATrim.touches(range, line: $0) }.compactMap { line in
                line.speaker
            })
            if names.count > 1 { parts.append("\(names.count) speakers") }
        }
        if let first = pieces.first?.index, let last = pieces.last?.index {
            parts.append(first == last ? "passage \(first + 1)" : "passages \(first + 1)–\(last + 1)")
        }
        return parts.joined(separator: " · ")
    }
}

/// While a passage is moved: every passage as one line. It opens with each
/// line where its card is, as tall as the card, and folds them together
/// around the pointer. Then the others move over for the one held.
private struct NanoReorderList: View {
    let clips: [NanoClip]
    let lifted: NanoReelCards.Lifted
    let fill: Color
    let selectedFill: Color
    let foldTime: Double
    @State private var isFolded = false

    var body: some View {
        let top = lifted.layout.top(at: lifted.y)
        let landing = lifted.isSettled ? lifted.layout.place(at: lifted.y) : lifted.layout.from
        ZStack(alignment: .topLeading) {
            Color(nsColor: .windowBackgroundColor).opacity(isFolded ? 1 : 0)
            ForEach(Array(zip(clips, lifted.places).enumerated()), id: \.element.0.id) { index, item in
                let (clip, place) = item
                let moving = clip.id == lifted.id
                let row = moving ? lifted.y - NanoReorderLayout.pitch / 2 + 2
                    : top + Double(lifted.layout.row(of: index, making: landing)) * NanoReorderLayout.pitch + 2
                NanoPassageHeader(clip: clip, index: index, count: clips.count, folded: true, speakers: [],
                                  brolls: NanoBRollRules.touching(clip.id, in: clips).map { ($0.number, $0.broll.id) })
                    .padding(.horizontal, Theme.spaceS)
                    .frame(height: NanoReorderLayout.pitch - 4)
                    .frame(height: isFolded ? NanoReorderLayout.pitch - 4 : place.upperBound - place.lowerBound, alignment: .top)
                    .background(moving ? selectedFill : fill, in: RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(moving && isFolded ? 0.35 : 0), radius: 5, y: 2)
                    .opacity(isFolded ? 1 : 0)
                    .offset(y: isFolded ? row : place.lowerBound)
                    // The others move over; the held one stays with the pointer.
                    .animation(moving || foldTime == 0 ? nil : .snappy(duration: 0.18), value: landing)
                    .zIndex(moving ? 1 : 0)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.trailing, 16)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { withAnimation(foldTime > 0 ? .snappy(duration: foldTime) : nil) { isFolded = true } }
    }
}

/// A passage's top line: grip, number, who speaks and how long, its
/// B-rolls and Remove. Folded, its first words stand in for who speaks.
private struct NanoPassageHeader: View {
    @Environment(AppStore.self) private var store
    let clip: NanoClip
    let index: Int
    let count: Int
    let folded: Bool
    let speakers: [String]
    let brolls: [(number: Int, id: UUID)]

    var body: some View {
        let nano = store.nano
        let names = NanoBRollBadge.names(brolls.map(\.number))
        let warning = brolls.isEmpty ? "" : " \(names) on it will be removed."
        HStack(spacing: Theme.spaceS) {
            Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary)
            Text("\(index + 1)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.black)
                .frame(minWidth: 18, minHeight: 18)
                .background(RangeReviewPalette.bar(RangeReviewPalette.slot(index, family: .transcript)),
                            in: RoundedRectangle(cornerRadius: 4))
            if folded {
                Text(NanoPlan.label(clip, words: nano.words, number: index + 1)).font(.callout).lineLimit(1).truncationMode(.tail)
            } else {
                Text(who).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                badges
            }
            Spacer(minLength: 0)
            if folded {
                badges
                Text(clip.duration.timecode).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            }
            Button("Remove passage \(index + 1)", systemImage: "xmark") { store.nanoChangePassage(clip.id, .remove) }
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
                .help("Take this passage out of the reel.\(warning) Undo brings it back.")
        }
        .frame(minHeight: 20)
        .contentShape(Rectangle())
        .help("Click to adjust its start and end in the transcript. Hold, then drag, to reorder.\(warning)")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Passage \(index + 1), \(who)" + (brolls.isEmpty ? "" : ", with B-roll \(names)"))
        .accessibilityAction(named: "Show in Transcript") { store.nanoSelect(clip.id) }
        .accessibilityAction(named: "Move Earlier") { if index > 0 { store.nanoChangePassage(clip.id, .move(-1)) } }
        .accessibilityAction(named: "Move Later") { if index < count - 1 { store.nanoChangePassage(clip.id, .move(1)) } }
    }

    /// "Alice Pereira · 0:15", "2 speakers · 0:19".
    private var who: String {
        let name = speakers.count > 1 ? "\(speakers.count) speakers" : speakers.first
        return [name, clip.duration.timecode].compactMap { $0 }.joined(separator: " · ")
    }

    private var badges: some View {
        ForEach(brolls, id: \.id) { item in
            Button {
                store.nano.reelRange = nil
                store.nano.selectedBRollID = item.id
            } label: { NanoBRollBadge(number: item.number) }
                .buttonStyle(.plain)
                .help("Change or remove B-roll \(item.number)")
        }
    }
}

/// How long each person speaks in the reel: "● Marcello Spinelli 0:38".
private struct NanoSpeakerTimeRow: View {
    let entries: [NanoSpeakerTime.Entry]

    var body: some View {
        if !entries.isEmpty {
            HStack(spacing: Theme.spaceM) {
                Group {
                    ForEach(entries, id: \.name) { entry in
                        HStack(spacing: 5) {
                            Circle().fill(SpeakerColors.color(for: entry.name)).frame(width: 7, height: 7)
                            Text(entry.name).lineLimit(1)
                            Text(NanoPassagePick.clock(entry.seconds)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("How long each person speaks in the reel, pauses between them left out")
        }
    }
}
