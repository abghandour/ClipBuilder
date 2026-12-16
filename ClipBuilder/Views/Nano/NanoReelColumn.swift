import SwiftUI

/// Step 3 (mockups 03-transcript, 03b-transcript-talking-head): the
/// transcript with the reel's passages marked, and beside it the reel: the
/// passages the AI chose to fit the recipe, a length meter, Suggest Again,
/// and each language's review state. Nano never marks a review; Review
/// Transcript… opens the transcript sheet, where reviews are made.
struct NanoTranscriptStep: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                HStack(spacing: Theme.spaceS) {
                    Text("Drag across words to add a passage. Click a word to hear it.")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: Theme.spaceS)
                    undoRedo
                }
                NanoTranscriptColumn(video: video)
            }
            .padding(Theme.spaceM)
            .frame(maxWidth: .infinity)
            Divider()
            NanoPassagePanel(video: video)
                .frame(width: 340)
        }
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
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                HStack(spacing: Theme.spaceS) {
                    Text("Your reel").font(.headline).lineLimit(1).fixedSize()
                    Spacer(minLength: Theme.spaceS)
                    if store.nanoIsSuggesting {
                        ProgressView().controlSize(.small)
                        Text("Picking…").font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    } else {
                        Button { store.nanoSuggestPassages() } label: {
                            Label(whole ? "Whole Clip Again" : "Suggest Again", systemImage: "sparkles").lineLimit(1).fixedSize()
                        }
                        .disabled(nano.draftKey == nil || nano.content.rows.isEmpty)
                        .help(whole ? "Keep the whole clip again, without the small talk at the start and end"
                              : "Let the AI pick the passages again to fit the recipe. Undo brings these back.")
                    }
                }
                explanation(whole: whole)
                meter(whole: whole)
                if let error = nano.suggestError {
                    FormCaption("Could not pick passages: \(error)", tone: .warning)
                }
                Divider()
                passages
                NanoReviewChips(video: video)
            }
            .padding(Theme.spaceL)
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
            Text("Picked by AI to fit the recipe: about \(Int(target.rounded())) s.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Picked by AI. The recipe sets no length.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func meter(whole: Bool) -> some View {
        let nano = store.nano
        let reading = NanoPassagePick.meter(seconds: nano.draft.duration, target: nano.settings.targetSeconds,
                                            recorded: video.duration, wholeClip: whole)
        return VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: reading.fraction)
                .progressViewStyle(.linear)
                .tint(reading.isOver ? .orange : .accentColor)
                .accessibilityLabel("Reel length")
                .accessibilityValue(nano.draft.duration.timecode)
            HStack {
                Text(nano.draft.duration.timecode).font(.callout.monospacedDigit().weight(.semibold))
                Spacer(minLength: 0)
                Text(reading.isOver ? "Longer than the recipe allows" : reading.caption)
                    .font(.caption).foregroundStyle(reading.isOver ? .orange : .secondary).lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var passages: some View {
        let nano = store.nano
        if nano.draft.clips.isEmpty {
            Text(store.nanoIsSuggesting ? "The AI is reading the transcript…"
                 : "No passages yet. Drag across words in the transcript, or press Suggest Again.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            ForEach(Array(nano.draft.clips.enumerated()), id: \.element.id) { index, clip in
                NanoPassageRow(clip: clip, index: index)
            }
        }
    }
}

private struct NanoPassageRow: View {
    @Environment(AppStore.self) private var store
    let clip: NanoClip
    let index: Int

    var body: some View {
        let nano = store.nano
        let selected = nano.selectedClipID == clip.id
        let label = NanoPlan.label(clip, words: nano.words, number: index + 1)
        let speaker = speakerName
        HStack(alignment: .top, spacing: Theme.spaceS) {
            Text("\(index + 1)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.white)
                .frame(minWidth: 18, minHeight: 18)
                .background(RangeReviewPalette.bar(RangeReviewPalette.slot(index, family: .transcript)),
                            in: RoundedRectangle(cornerRadius: 4))
            Text("\(Text(speaker.map { "\($0) " } ?? "").fontWeight(.semibold))\(label)")
            Spacer(minLength: 0)
            Text(clip.duration.timecode).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            Button("Remove passage \(index + 1)", systemImage: "xmark") { store.nanoEdit { $0.remove(clip.id) } }
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
                .help("Take this passage out of the reel. Undo brings it back.")
        }
        .font(.callout)
        .lineLimit(2)
        .padding(Theme.spaceS)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .contentShape(Rectangle())
        .onTapGesture { store.nanoSelect(clip.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Passage \(index + 1): \(label)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { store.nanoSelect(clip.id) }
    }

    /// Who says the passage's first line.
    private var speakerName: String? {
        let nano = store.nano
        guard let row = NanoWords.row(at: clip.start + 0.01, rows: nano.content.rows),
              let label = nano.content.labels[row.id], !label.isEmpty else { return nil }
        return label.split(separator: " ").first.map(String.init) ?? label
    }
}

/// Each language the reel uses, reviewed or not, and the way to the
/// transcript sheet where reviews are made.
struct NanoReviewChips: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    @State private var lines: [UnreviewedTranscriptNotice.Line] = []
    @State private var reviewing = false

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
                Button("Review Transcript…") { reviewing = true }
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
            TranscriptSheet(video: video, focusLanguages: UnreviewedTranscriptNotice.focusLanguages(lines))
                .environment(store)
        }
    }

    private func name(_ line: UnreviewedTranscriptNotice.Line) -> String {
        let language = line.code.isEmpty ? "Transcript" : DubLanguageChoices.languageName(line.code)
        return line.isOriginal ? language : "\(language) dub"
    }

    private func chip(_ line: UnreviewedTranscriptNotice.Line) -> some View {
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
