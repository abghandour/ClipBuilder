import SwiftUI

/// Step 3 (mockups 03-transcript, 03b-transcript-talking-head): the
/// transcript with the reel's passages marked, and beside it the reel: its
/// own transcript (where B-roll is made), a length meter, Suggest Again,
/// and each language's review state. Nano never marks a review; Review
/// Transcript… opens the transcript sheet, where reviews are made.
struct NanoTranscriptStep: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                HStack(spacing: Theme.spaceS) {
                    Text("Transcript").font(.headline).lineLimit(1).fixedSize()
                    Spacer(minLength: Theme.spaceS)
                    undoRedo
                }
                NanoTranscriptColumn(video: video)
            }
            .padding(Theme.spaceM)
            .frame(maxWidth: .infinity)
            Divider()
            NanoPassagePanel(video: video)
                .frame(width: 380)
        }
        .task(id: store.activeProjectID) { await store.nanoLoadBRollLibrary() }
        .sheet(item: Binding(get: { store.nano.brollSheet }, set: { store.nano.brollSheet = $0 })) { request in
            NanoBRollSheet(request: request)
        }
        .confirmationDialog(passageQuestion, isPresented: Binding(
            get: { store.nano.passageChange != nil }, set: { if !$0 { store.nano.passageChange = nil } }),
                            titleVisibility: .visible, presenting: store.nano.passageChange) { change in
            Button(change.kind == .remove ? "Remove Passage and B-roll" : "Move Passage and Remove B-roll",
                   role: .destructive) {
                store.nanoChangePassage(change.clipID, change.kind, confirmed: true)
            }
            Button("Cancel", role: .cancel) { store.nano.passageChange = nil }
        } message: { change in
            Text("\(NanoPassageList.names(change.brolls)) \(change.brolls.count == 1 ? "lies" : "lie") on passage \(change.number). \(change.kind == .remove ? "Removing" : "Moving") the passage removes \(change.brolls.count == 1 ? "it" : "them"). Undo brings \(change.brolls.count == 1 ? "it" : "them") back.")
        }
    }

    private var passageQuestion: String {
        guard let change = store.nano.passageChange else { return "" }
        return change.kind == .remove ? "Remove passage \(change.number)?" : "Move passage \(change.number)?"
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
}

/// "Your reel": the passages, the meter against the recipe's length,
/// Suggest Again and the review state of each language the reel uses.
private struct NanoPassagePanel: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    var body: some View {
        let nano = store.nano
        let whole = store.nanoUsesWholeClip
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                HStack(spacing: Theme.spaceS) {
                    Text("Your reel").font(.headline).lineLimit(1).fixedSize()
                    Spacer(minLength: Theme.spaceS)
                    if store.nanoIsSuggesting {
                        ProgressView().controlSize(.small)
                        Text("Picking…").font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    } else {
                        let empty = nano.draft.clips.isEmpty
                        if whole {
                            Button { store.nanoSuggestPassages() } label: {
                                Label("Whole Clip Again", systemImage: "sparkles").lineLimit(1).fixedSize()
                            }
                            .disabled(nano.draftKey == nil || nano.content.rows.isEmpty)
                            .help("Keep the whole clip again, without the small talk at the start and end")
                        } else {
                            NanoAIDirectionMenu(
                                title: empty ? "Suggest Passages" : "Suggest Again", current: nano.passageDirection,
                                promptExample: "e.g. moments where he talks about his family, nothing about the fight",
                                help: "Let the AI pick passages that fit the recipe's length. The menu sets the mood, or Prompt… says what to look for. Undo brings the previous ones back.",
                                run: { store.nanoSuggestPassages(direction: $0) })
                            .disabled(nano.draftKey == nil || nano.content.rows.isEmpty)
                            MiniModelButton(tasks: [AITask.soundbites.rawValue])
                        }
                    }
                }
                explanation(whole: whole)
                meter(whole: whole)
                if let error = nano.suggestError {
                    FormCaption("Could not pick passages: \(error)", tone: .warning)
                }
            }
            .padding([.horizontal, .top], Theme.spaceL)
            Divider()
            if nano.draft.clips.isEmpty {
                Text(store.nanoIsSuggesting ? "The AI is reading the transcript…"
                     : "No passages yet. Drag across words in the transcript, or press Suggest Passages.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.spaceL)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                // Its own height up to a cap, then it scrolls: many passages
                // never push the reel's words out of the column.
                ScrollView {
                    NanoPassageList()
                        .padding(.horizontal, Theme.spaceL)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(NanoPassageList.height(count: nano.draft.clips.count), 240))
                Divider()
                NanoReelWords(video: video).frame(maxHeight: .infinity)
            }
            Divider()
            NanoReviewChips(video: video)
                .padding([.horizontal, .bottom], Theme.spaceL)
        }
    }

    @ViewBuilder
    private func explanation(whole: Bool) -> some View {
        if whole {
            Label("The \(store.nanoRecipe?.name ?? "Talking Head") recipe uses the whole clip. Small talk at the start and end is left out.",
                  systemImage: "sparkles")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                .padding(Theme.spaceS)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        } else if let target = store.nano.settings.targetSeconds {
            Text("The recipe is about \(Int(target.rounded())) s. Make the reel any length; the bar shows how it compares.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("The recipe sets no length.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func meter(whole: Bool) -> some View {
        let nano = store.nano
        let reading = NanoPassagePick.meter(seconds: nano.draft.duration, target: nano.settings.targetSeconds,
                                            recorded: video.duration, wholeClip: whole)
        let tint: Color = switch reading.fit {
        case .none: .accentColor
        case .short: .yellow
        case .onLength: .green
        case .long: .red
        }
        return VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: reading.fraction)
                .progressViewStyle(.linear)
                .tint(tint)
                .accessibilityLabel("Reel length")
                .accessibilityValue("\(nano.draft.duration.timecode), \(reading.caption)")
            HStack {
                Text(nano.draft.duration.timecode).font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(reading.fit == .none ? Color.primary : tint)
                Spacer(minLength: 0)
                Text(reading.caption)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
    }

}

/// The reel's own transcript (docs/Nano-BRoll-Redesign-Plan.md): the kept
/// words of each passage in reel order. Dragging across them, over
/// speakers and cuts alike, offers Add B-roll; a click on a B-roll's
/// coloured words selects it for Edit, Change Scene or Remove.
private struct NanoReelWords: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    /// The panel seeks this on a word click; the reel clock is not the
    /// recording's, so it plays nothing. Play goes through the store.
    @State private var idle = PodcastHighlightTrimPlayback()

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
                TranscriptUnderline(range: NanoBRollRules.coveredRange(item.broll.range, words: transcript.words),
                                    color: NanoBRollPalette.color(item.number), label: "B\(item.number)")
            },
            footer: AnyView(strip(transcript)),
            showsChrome: false)
    }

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
                    Button("Clear") { nano.reelRange = nil }.lineLimit(1).fixedSize()
                }
            }
            .controlSize(.small)
        } else {
            Label("Drag across the reel’s words to put B-roll on them. Click coloured words to edit a B-roll.",
                  systemImage: "film")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// "4.1 s · 2 speakers · passages 1–2".
    private func meta(_ range: ClosedRange<Double>, transcript: TranscriptQATrim.Transcript, speakers: Bool) -> String {
        let pieces = NanoReelClock.pieces(range, in: store.nano.draft.clips)
        var parts = [String(format: "%.1f s", range.upperBound - range.lowerBound)]
        if speakers {
            let names = Set(transcript.lines.filter { TranscriptQATrim.touches(range, line: $0) }.compactMap { line in
                line.speaker.map { $0.components(separatedBy: " · ").last ?? $0 }
            })
            if names.count > 1 { parts.append("\(names.count) speakers") }
        }
        if let first = pieces.first?.index, let last = pieces.last?.index {
            parts.append(first == last ? "passage \(first + 1)" : "passages \(first + 1)–\(last + 1)")
        }
        return parts.joined(separator: " · ")
    }
}

/// The reel's passages, one line each: number, words, B-roll badges,
/// length and Remove. Drag a line to reorder; a line marks where it lands.
/// Moving or removing a passage carrying B-roll asks first, since its
/// B-roll goes.
private struct NanoPassageList: View {
    @Environment(AppStore.self) private var store
    @State private var dragging: UUID?
    @State private var offset: CGFloat = 0
    private let rowHeight: CGFloat = 26
    private let spacing: CGFloat = 2
    private var pitch: CGFloat { rowHeight + spacing }
    private static let space = "nanoPassages"

    /// The list's height with `count` lines, its padding included.
    static func height(count: Int) -> CGFloat {
        CGFloat(count) * 28 - 2 + Theme.spaceS * 2
    }

    static func names(_ numbers: [Int]) -> String {
        let names = numbers.map { "B\($0)" }
        return names.count <= 1 ? (names.first ?? "") : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    /// The gap (0…count) a line dragged from `index` would drop into.
    private func gap(from index: Int, count: Int) -> Int {
        let center = CGFloat(index) * pitch + rowHeight / 2 + offset
        return min(count, max(0, Int((center / pitch).rounded())))
    }

    var body: some View {
        let nano = store.nano
        let clips = nano.draft.clips
        let from = dragging.flatMap { id in clips.firstIndex { $0.id == id } }
        let landing = from.map { gap(from: $0, count: clips.count) }
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                row(clip, index: index, count: clips.count, brolls: NanoBRollRules.touching(clip.id, in: clips).map(\.number))
                    .offset(y: dragging == clip.id ? offset : 0)
                    .zIndex(dragging == clip.id ? 1 : 0)
                    .opacity(dragging == clip.id ? 0.75 : 1)
                    // Measured in the list's space: the row moves under the
                    // pointer, so its own space would shift with every frame.
                    .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
                        .onChanged { value in
                            dragging = clip.id
                            offset = value.translation.height
                        }
                        .onEnded { value in
                            offset = value.translation.height
                            let target = gap(from: index, count: clips.count)
                            let place = target > index ? target - 1 : target
                            dragging = nil
                            offset = 0
                            if place != index { store.nanoChangePassage(clip.id, .move(place - index)) }
                        })
            }
        }
        .coordinateSpace(.named(Self.space))
        .overlay(alignment: .topLeading) {
            // Where the dragged line will land; none when it would stay put.
            if let from, let landing, landing != from, landing != from + 1 {
                Capsule().fill(Color.accentColor).frame(height: 3)
                    .offset(y: CGFloat(landing) * pitch - spacing / 2 - 1.5)
                    .allowsHitTesting(false)
            }
        }
        .padding(.vertical, Theme.spaceS)
    }

    private func row(_ clip: NanoClip, index: Int, count: Int, brolls: [Int]) -> some View {
        let nano = store.nano
        let selected = nano.selectedClipID == clip.id
        let warning = brolls.isEmpty ? "" : " \(Self.names(brolls)) on it will be removed."
        return HStack(spacing: Theme.spaceS) {
            Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary)
            Text("\(index + 1)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.white)
                .frame(minWidth: 18, minHeight: 18)
                .background(RangeReviewPalette.bar(RangeReviewPalette.slot(index, family: .transcript)),
                            in: RoundedRectangle(cornerRadius: 4))
            Text(NanoPlan.label(clip, words: nano.words, number: index + 1))
                .font(.callout).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            ForEach(brolls, id: \.self) { NanoBRollBadge(number: $0) }
            Text(clip.duration.timecode).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            Button("Remove passage \(index + 1)", systemImage: "xmark") { store.nanoChangePassage(clip.id, .remove) }
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
                .help("Take this passage out of the reel.\(warning) Undo brings it back.")
        }
        .frame(height: rowHeight)
        .padding(.horizontal, Theme.spaceXS)
        .background(dragging == clip.id ? Color.primary.opacity(0.12) : selected ? Color.accentColor.opacity(0.16) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture { store.nanoSelect(clip.id) }
        .help("Drag to reorder.\(warning)")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Passage \(index + 1)" + (brolls.isEmpty ? "" : ", with B-roll \(Self.names(brolls))"))
        .accessibilityAction(named: "Move Earlier") { if index > 0 { store.nanoChangePassage(clip.id, .move(-1)) } }
        .accessibilityAction(named: "Move Later") { if index < count - 1 { store.nanoChangePassage(clip.id, .move(1)) } }
    }
}

/// Each language the reel uses, reviewed or not, and the way to the
/// transcript sheet where reviews are made.
struct NanoReviewChips: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    @State private var lines: [UnreviewedTranscriptNotice.Line] = []
    @State private var reviewing = false
    /// The chip pressed: the sheet opens on its language alone.
    @State private var focus: [String]? = nil

    private struct Key: Equatable {
        var video: Int64
        var languages: [String]
        var captions: Bool
        var reviews: Int
        var transcripts: Int
    }

    var body: some View {
        let options = store.nanoOptions(store.nano.settings, video: video)
        let dubs = options.effectiveDubLanguages
        let open = lines.filter { $0.state != .reviewed }
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            SectionLabel("Transcript")
            if lines.isEmpty {
                Text("Nothing in this reel uses the transcript's words.").font(.caption).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: Theme.spaceXS) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in chip(line) }
                }
            }
            if let first = open.first {
                Label(warning(first), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Theme.spaceS)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            }
            if !open.isEmpty {
                Button("Review Transcript…") { focus = nil; reviewing = true }
                    .lineLimit(1).fixedSize()
                    .help("Open the transcript sheet on the languages not reviewed. Reviews are made there, per language.")
            }
        }
        .task(id: Key(video: video.id, languages: dubs, captions: options.addCaptions,
                      reviews: store.transcriptReviewsVersion, transcripts: store.transcriptCountsVersion)) {
            let states = await store.transcriptReviewState(videos: [video.id], languages: dubs)
            guard !Task.isCancelled else { return }
            lines = UnreviewedTranscriptNotice.lines(states: states[video.id] ?? [:], captions: options.addCaptions,
                                                     dubLanguages: dubs)
        }
        .sheet(isPresented: $reviewing) {
            TranscriptSheet(video: video, focusLanguages: focus ?? UnreviewedTranscriptNotice.focusLanguages(lines))
                .environment(store)
        }
    }

    private func name(_ line: UnreviewedTranscriptNotice.Line) -> String {
        let language = line.code.isEmpty ? "Transcript" : DubLanguageChoices.languageName(line.code)
        return line.isOriginal ? language : "\(language) dub"
    }

    @ViewBuilder
    private func chip(_ line: UnreviewedTranscriptNotice.Line) -> some View {
        if line.state == .reviewed || line.code.isEmpty {
            chipLabel(line)
        } else {
            Button {
                focus = [line.code]
                reviewing = true
            } label: { chipLabel(line) }
            .buttonStyle(.borderlessHover)
            .help("Open the transcript to review \(name(line))")
        }
    }

    private func chipLabel(_ line: UnreviewedTranscriptNotice.Line) -> some View {
        let reviewed = line.state == .reviewed
        return Label("\(name(line)) \(UnreviewedTranscriptNotice.stateText(line))",
                     systemImage: reviewed ? "checkmark" : "exclamationmark.triangle")
            .font(.caption).lineLimit(1).fixedSize()
            .foregroundStyle(reviewed ? Color.accentColor : Color.orange)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .overlay { Capsule().strokeBorder(reviewed ? Color.accentColor.opacity(0.5) : Color.orange.opacity(0.4)) }
    }

    private func warning(_ line: UnreviewedTranscriptNotice.Line) -> String {
        let name = line.code.isEmpty ? "The transcript" : DubLanguageChoices.languageName(line.code)
        return line.isOriginal ? "\(name) is \(UnreviewedTranscriptNotice.stateText(line)). Captions show these words as they are."
            : "The \(name) dub is \(UnreviewedTranscriptNotice.stateText(line)). It speaks the AI's translation as it is."
    }
}
