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
            NanoTranscriptColumn(video: video)
                .padding(Theme.spaceM)
            .frame(maxWidth: .infinity)
            Divider()
            // Wide enough for its header (Play, Clear, Suggest Again, model)
            // inside the padding.
            NanoPassagePanel(video: video)
                .frame(width: 460, alignment: .leading)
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
}

/// "Your reel": the meter against the recipe's length, Suggest Again, and
/// one card switched between the passages (order, remove) and the reel's
/// own words (B-roll). No dividers: spacing separates the parts.
private struct NanoPassagePanel: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    enum Tab: Hashable { case passages, words }
    /// Whole-clip reels have one passage, so they open on the words.
    @State private var tab: Tab?
    @State private var prompting = false

    var body: some View {
        let nano = store.nano
        let whole = store.nanoUsesWholeClip
        let clips = nano.draft.clips
        let shown = tab ?? (whole ? .words : .passages)
        let tabs = store.nanoLanguageTabs(video)
        let language = nano.language
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                // A mood's name makes the suggest button wide: the other
                // buttons shorten, before the header can outgrow the column.
                // What opens a popover stays outside: one would close when
                // the width picks another copy.
                HStack(spacing: Theme.spaceS) {
                    ViewThatFits(in: .horizontal) {
                        header(whole: whole, .full)
                        header(whole: whole, .iconClear)
                        header(whole: whole, .shortTitle)
                        header(whole: whole, .iconPlay)
                        header(whole: whole, .noMood)
                    }
                    if !whole, !store.nanoIsSuggesting, language == nil {
                        MiniModelButton(tasks: [AITask.soundbites.rawValue, AITask.moodPassages.rawValue])
                    }
                }
                .popover(isPresented: $prompting, attachmentAnchor: .point(UnitPoint(x: 0.8, y: 1)), arrowEdge: .bottom) {
                    NanoPromptPanel(example: Self.promptExample, text: nano.passageDirection.prompt ?? "",
                                    close: { prompting = false },
                                    run: { store.nanoSuggestPassages(direction: NanoAIDirection(prompt: $0)) })
                }
                if tabs.count > 1 { NanoLanguageTabs(video: video, languages: tabs) }
                explanation(whole: whole && !clips.isEmpty && language == nil)
                meter(whole: whole)
                if tabs.count > 1, !clips.isEmpty { NanoCheckRow() }
                if store.nanoIsFindingAllMoods {
                    HStack(spacing: Theme.spaceXS) {
                        ProgressView().controlSize(.mini)
                        Text("Finding all moods… you can keep working.")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
                if let error = nano.suggestError {
                    FormCaption("Could not pick passages: \(error)", tone: .warning)
                }
            }
            if clips.isEmpty {
                Text(store.nanoIsSuggesting ? "The AI is reading the transcript…"
                     : whole ? "The reel is empty. Press Whole Clip to use all of it, or drag across words in the transcript."
                     : "No passages yet. Drag across words in the transcript, or press Suggest Passages.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView { NanoFoundList().padding(.horizontal, Theme.spaceS) }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if let language {
                ScrollView {
                    NanoDubPassages(video: video, language: language).padding(.horizontal, Theme.spaceS)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                Text("What you change here changes only the \(DubLanguageChoices.languageName(language)) version. Add, remove and reorder passages in the \(store.nanoLanguageName(nil, video: video)) tab.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
            } else {
                let brolls = NanoBRollRules.numbered(clips).count
                Picker("Show", selection: Binding(get: { shown }, set: { tab = $0 })) {
                    Text("Passages (\(clips.count))").tag(Tab.passages)
                    Text(brolls == 0 ? "Words & B-roll" : "Words & B-roll (\(brolls))").tag(Tab.words)
                }
                .pickerStyle(.segmented).labelsHidden()
                .help("Passages: their order and length. Words & B-roll: the reel's words, to put B-roll on them.")
                Group {
                    switch shown {
                    case .passages:
                        VStack(alignment: .leading, spacing: 0) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 0) {
                                    NanoPassageList()
                                    NanoFoundList()
                                }
                                .padding(.horizontal, Theme.spaceS)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            NanoOriginalWarnings()
                            NanoSpeakerTimeRow(entries: NanoSpeakerTime.entries(clips, source: nano.content.transcript))
                                .padding(.horizontal, Theme.spaceS)
                            Text("Drag a row to reorder. Click one to adjust its start and end in the transcript.")
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                .padding(Theme.spaceS)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    case .words:
                        NanoReelWords(video: video)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            }
        }
        .padding(Theme.spaceM)
        .onChange(of: tabs) { store.nanoCloseMissingLanguage(video) }
        // Opening a language asks once about passages nobody has checked
        // (docs/Nano-Languages-Plan.md); later changes wait for Check.
        .task(id: CheckKey(video: nano.contentVideoID, language: language, tabs: tabs.count > 1)) {
            guard tabs.count > 1, nano.contentVideoID == video.id, !store.nanoUnchecked(language).isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            store.nanoCheckPassages()
        }
    }

    private struct CheckKey: Equatable {
        var video: Int64?
        var language: String?
        var tabs: Bool
    }

    private static let promptExample = "e.g. moments where he talks about his family, nothing about the fight"

    /// The header's steps from wide to narrow, each keeping the ones before.
    private enum HeaderFit: Int {
        case full, iconClear, shortTitle, iconPlay, noMood
        func reached(_ step: HeaderFit) -> Bool { rawValue >= step.rawValue }
    }

    private func header(whole: Bool, _ fit: HeaderFit) -> some View {
        let nano = store.nano
        let empty = nano.draft.clips.isEmpty
        return HStack(spacing: Theme.spaceS) {
            Text("Your reel").font(.headline).lineLimit(1).fixedSize()
            Spacer(minLength: Theme.spaceS)
            if store.nanoIsSuggesting {
                ProgressView().controlSize(.small)
                Text("Picking…").font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            } else {
                if !empty {
                    let playing = nano.playback.isPlaying
                    Button {
                        if playing { store.nanoStopReelPlay() }
                        else { store.nanoPlayReel(0...NanoReelClock.length(nano.shownClips)) }
                    } label: {
                        headerLabel(playing ? "Stop" : "Play", playing ? "stop.fill" : "play.fill", iconOnly: fit.reached(.iconPlay))
                    }
                    .fixedSize()
                    .help(playing ? "Stop playing" : "Play the passages one after another, as the reel will run")
                    .accessibilityLabel(playing ? "Stop" : "Play Reel")
                }
                if !empty, nano.language == nil {
                    Button { store.nanoClearReel() } label: {
                        headerLabel("Clear", "xmark.circle", iconOnly: fit.reached(.iconClear))
                    }
                    .buttonStyle(.borderlessHover)
                    .disabled(nano.draftKey == nil)
                    .help("Clear: take every passage out of the reel, with their B-roll. Undo brings them back.")
                    .accessibilityLabel("Clear")
                }
                if nano.language != nil {
                    // The passages are the original's: suggested in its tab.
                    EmptyView()
                } else if whole {
                    Button { store.nanoSuggestPassages() } label: {
                        Label(empty ? "Whole Clip" : "Whole Clip Again", systemImage: "sparkles").lineLimit(1).fixedSize()
                    }
                    .disabled(nano.draftKey == nil || nano.content.rows.isEmpty)
                    .help(empty ? "Use the whole clip, without the small talk at the start and end"
                          : "Keep the whole clip again, without the small talk at the start and end")
                } else {
                    NanoAIDirectionMenu(
                        title: fit == .noMood || !fit.reached(.shortTitle) ? (empty ? "Suggest Passages" : "Suggest Again")
                            : (empty ? "Suggest" : "Again"),
                        current: nano.passageDirection,
                        promptExample: Self.promptExample,
                        help: "Let the AI pick passages that fit the length under the bar. The menu sets the mood, or Prompt… says what to look for. A mood with a number has that many passages ready, no AI needed; pressing the button goes round them. Find More asks the AI for others. Find All Moods looks for every mood at once, in about a minute. Undo brings the previous ones back.",
                        ready: store.nanoPickCounts,
                        askAgain: { store.nanoSuggestPassages(askAI: true) },
                        findAll: { store.nanoFindAllMoods() }, findingAll: store.nanoIsFindingAllMoods,
                        showsMood: fit != .noMood, onPrompt: { prompting = true },
                        run: { store.nanoSuggestPassages(direction: $0) })
                    .disabled(nano.draftKey == nil || nano.content.rows.isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private func headerLabel(_ title: String, _ icon: String, iconOnly: Bool) -> some View {
        if iconOnly { Image(systemName: icon) } else { Label(title, systemImage: icon).lineLimit(1).fixedSize() }
    }

    @ViewBuilder
    private func explanation(whole: Bool) -> some View {
        if whole {
            Label("Uses the whole clip, small talk at the start and end left out.", systemImage: "sparkles")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .help("Talking Head reels use the whole clip. Small talk at the start and end is left out.")
        }
    }

    private static func tint(_ fit: NanoPassagePick.Meter.Fit) -> Color {
        switch fit {
        case .none: .accentColor
        case .short: .yellow
        case .onLength: .green
        case .long: .red
        }
    }

    private func meter(whole: Bool) -> some View {
        let nano = store.nano
        let seconds = nano.shownClips.reduce(0) { $0 + $1.duration }
        let reading = NanoPassagePick.meter(seconds: seconds, target: nano.targetSeconds, recorded: video.duration,
                                            wholeClip: whole, custom: nano.customLength != nil)
        let tint = Self.tint(reading.fit)
        // What the selected words would make it, before they are added.
        let next = whole ? nil : store.nanoLengthWithSelection
        let nextReading = next.map {
            NanoPassagePick.meter(seconds: $0, target: nano.targetSeconds, recorded: video.duration,
                                  wholeClip: false, custom: nano.customLength != nil)
        }
        let nextTint: Color = nextReading?.fit == .long ? .red : nextReading?.fit == NanoPassagePick.Meter.Fit.none ? .accentColor : .green
        let shown = nextReading ?? reading
        return VStack(alignment: .leading, spacing: 4) {
            NanoLengthBar(fraction: reading.fraction, tint: tint, added: nextReading?.fraction, addedTint: nextTint.opacity(0.6),
                          showsTarget: reading.fit != .none)
                .contentShape(Rectangle())
                .accessibilityElement()
                .accessibilityLabel("Reel length")
                .help(nano.targetSeconds.map { "Any length is fine; the bar compares the reel with \(nano.customLength == nil ? "the recipe's" : "your") \(Int($0.rounded())) s." }
                      ?? "The recipe sets no length.")
                .accessibilityValue("\(seconds.timecode), \(reading.caption)")
            HStack(spacing: Theme.spaceS) {
                Text(seconds.timecode).font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(reading.fit == .none ? Color.primary : tint)
                    .lineLimit(1).fixedSize()
                if let next {
                    Text("+\(String(format: "%.1f", max(0, next - nano.draft.duration))) s → \(NanoPassagePick.clock(next))")
                        .font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(nextTint)
                        .lineLimit(1).fixedSize()
                        .help("The reel's length with the selected words added")
                }
                Text(shown.caption)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                // A whole-clip reel has no length to aim for.
                if !whole { NanoLengthMenu() }
            }
        }
    }

}

/// Under the original's list: its passages that stop or start inside a
/// sentence. Only said, never changed.
private struct NanoOriginalWarnings: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let nano = store.nano
        let found = nano.reading(nil).warnings(notes: nano.passageNotes, isDub: false)
        if !found.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(found.prefix(3), id: \.number) { item in
                    Button { if let clip = nano.draft.clips[safe: item.number - 1] { store.nanoSelect(clip.id) } } label: {
                        Label("\(item.number): \(item.text)", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange).lineLimit(1).truncationMode(.tail)
                    }
                    .buttonStyle(.borderlessHover)
                    .help("Passage \(item.number). \(item.text) Click to adjust it.")
                }
                if found.count > 3 { Text("and \(found.count - 3) more").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, Theme.spaceS).padding(.top, Theme.spaceXS)
        }
    }
}

/// "Aim for 45 s": the length Suggest Passages fits this video's reel to.
/// Starts on the recipe's; a pick here is this video's alone and leaves
/// the recipe as it is.
private struct NanoLengthMenu: View {
    @Environment(AppStore.self) private var store
    @State private var typing = false

    var body: some View {
        let nano = store.nano
        let recipe = nano.settings.targetSeconds
        let custom = nano.customLength
        Menu {
            Toggle(recipe.map { "Recipe's length (\(Self.label($0)))" } ?? "Recipe's length (any)",
                   isOn: Binding(get: { custom == nil }, set: { _ in store.nanoSetLength(nil) }))
            Divider()
            ForEach(NanoPassagePick.lengths, id: \.self) { length in
                Toggle(Self.label(length), isOn: Binding(get: { custom == length }, set: { _ in store.nanoSetLength(length) }))
            }
            Divider()
            Toggle(custom.flatMap { NanoPassagePick.lengths.contains($0) ? nil : "Other (\(Self.label($0)))…" } ?? "Other…",
                   isOn: Binding(get: { custom.map { !NanoPassagePick.lengths.contains($0) } ?? false }, set: { _ in
                typing = true
            }))
        } label: {
            Text(nano.targetSeconds.map { "Aim for \(Self.label($0))" } ?? "Any length").lineLimit(1)
        }
        .menuStyle(.button).controlSize(.small).fixedSize()
        .disabled(nano.draftKey == nil || store.nanoIsSuggesting)
        .help("The length Suggest Passages aims for on this video. The recipe keeps its own.")
        .accessibilityLabel("Length to aim for")
        .popover(isPresented: $typing, arrowEdge: .bottom) {
            NanoLengthPanel(starting: nano.targetSeconds ?? NanoPassagePick.defaultTarget)
        }
    }

    /// "45 s", "1:30" from a minute up.
    private static func label(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds.rounded())) s" : NanoPassagePick.clock(seconds)
    }
}

/// Other…: a typed length. Its own view, so Set reads what is in the
/// field now; text rather than a number field, which hands its value over
/// only after Return has already pressed Set.
private struct NanoLengthPanel: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var typed: String

    init(starting seconds: Double) {
        _typed = State(initialValue: String(Int(seconds.rounded())))
    }

    private func set() {
        guard let seconds else { return }
        store.nanoSetLength(seconds)
        dismiss()
    }

    private var seconds: Double? {
        Double(typed.trimmingCharacters(in: .whitespaces)).flatMap { NanoPassagePick.lengthLimits.contains($0) ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Text("Length for this video").font(.headline)
            HStack(spacing: Theme.spaceXS) {
                TextField("Seconds", text: $typed)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 72)
                    .accessibilityLabel("Length in seconds")
                    .onSubmit(set)
                Text("seconds").foregroundStyle(.secondary)
            }
            Text("From \(Int(NanoPassagePick.lengthLimits.lowerBound)) to \(Int(NanoPassagePick.lengthLimits.upperBound)).")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set", action: set)
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(seconds == nil)
            }
        }
        .padding(Theme.spaceM)
        .frame(width: 240)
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
            showsChrome: false, showsTurnLengths: true)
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
            Label(NanoBRollRules.numbered(clips).isEmpty ? "Drag across words to add B-roll."
                  : "Drag across words to add B-roll. Click coloured words to edit one.",
                  systemImage: "film")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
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

/// How long each person speaks in the reel: "● Marcello Spinelli 0:38".
private struct NanoSpeakerTimeRow: View {
    let entries: [NanoSpeakerTime.Entry]

    var body: some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                Text("Speaking time").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .textCase(.uppercase)
                FlowLayout(spacing: Theme.spaceM) {
                    ForEach(entries, id: \.name) { entry in
                        HStack(spacing: 5) {
                            Circle().fill(SpeakerColors.color(for: entry.name)).frame(width: 7, height: 7)
                            Text(entry.name).lineLimit(1)
                            Text(NanoPassagePick.clock(entry.seconds)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout).fixedSize()
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("How long each person speaks in the reel, pauses between them left out")
        }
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
            Text("\(index + 1)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.black)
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

/// "2 to review" beside the transcript's title: how many of the reel's
/// languages nobody reviewed. It opens the transcript sheet on them, where
/// reviews are made; its tooltip names each one.
struct NanoReviewButton: View {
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
        // A stack, not a Group: with nothing to show yet a Group has no view
        // for the task below to run on.
        HStack(spacing: 0) {
            if !open.isEmpty {
                Button { reviewing = true } label: {
                    Label("\(open.count) to review", systemImage: "exclamationmark.triangle")
                        .font(.caption).lineLimit(1).fixedSize()
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .overlay { Capsule().strokeBorder(Color.orange.opacity(0.4)) }
                }
                .buttonStyle(.borderlessHover)
                .help(open.map { "\(name($0)) \(UnreviewedTranscriptNotice.stateText($0)). \(warning($0))" }.joined(separator: "\n")
                      + "\nClick to open the transcript on what is not reviewed.")
            } else if !lines.isEmpty {
                Label("Reviewed", systemImage: "checkmark")
                    .font(.caption).lineLimit(1).fixedSize().foregroundStyle(.secondary)
                    .help(lines.map { "\(name($0)) \(UnreviewedTranscriptNotice.stateText($0))" }.joined(separator: "\n"))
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

    private func warning(_ line: UnreviewedTranscriptNotice.Line) -> String {
        let name = line.code.isEmpty ? "The transcript" : DubLanguageChoices.languageName(line.code)
        return line.isOriginal ? "Captions show \(name) words as they are."
            : "The \(name) dub speaks the AI's translation as it is."
    }
}
