import SwiftUI

/// Step 3 (mockups 03-transcript, 03b-transcript-talking-head): the
/// transcript with the reel's passages marked, and beside it the reel: its
/// passages with their words (where B-roll is made), a length meter,
/// Suggest Again, and a tab per language. Nano never marks a review; Review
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
            // Wide enough for its header (Play, Suggest Again, Languages)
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
            Text("\(NanoBRollBadge.names(change.brolls)) \(change.brolls.count == 1 ? "lies" : "lie") on passage \(change.number). \(change.kind == .remove ? "Removing" : "Moving") the passage removes \(change.brolls.count == 1 ? "it" : "them"). Undo brings \(change.brolls.count == 1 ? "it" : "them") back.")
        }
    }

    private var passageQuestion: String {
        guard let change = store.nano.passageChange else { return "" }
        return change.kind == .remove ? "Remove passage \(change.number)?" : "Move passage \(change.number)?"
    }
}

/// "Your reel" (docs/Nano-Step3-Plan.md): the length against what it aims
/// for, a tab per language, and one list of passages with all their words,
/// where they are put in order, taken out and given B-roll.
private struct NanoPassagePanel: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    /// Passages as one line each; here, so a look at a dub keeps it.
    @State private var folded = false
    @State private var prompting = false
    @State private var choosingModel = false
    @State private var gaps = NanoVoiceGaps()

    var body: some View {
        let nano = store.nano
        let whole = store.nanoUsesWholeClip
        let clips = nano.draft.clips
        let tabs = store.nanoLanguageTabs(video)
        let language = nano.language
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            // A mood's name makes the suggest button wide: the other
            // buttons shorten, before the header can outgrow the column.
            // What opens a popover stays outside: one would close when
            // the width picks another copy.
            HStack(spacing: Theme.spaceS) {
                ViewThatFits(in: .horizontal) {
                    header(whole: whole, .full)
                    header(whole: whole, .iconPlay)
                    header(whole: whole, .shortTitle)
                    header(whole: whole, .noMood)
                }
                NanoLanguagesButton(video: video, gaps: $gaps)
            }
            .popover(isPresented: $prompting, attachmentAnchor: .point(UnitPoint(x: 0.6, y: 1)), arrowEdge: .bottom) {
                NanoPromptPanel(example: Self.promptExample, text: nano.passageDirection.prompt ?? "",
                                close: { prompting = false },
                                run: { store.nanoSuggestPassages(direction: NanoAIDirection(prompt: $0)) })
            }
            .background {
                Color.clear.popover(isPresented: $choosingModel, attachmentAnchor: .point(UnitPoint(x: 0.6, y: 1)), arrowEdge: .bottom) {
                    MiniModelPanel(tasks: [AITask.soundbites.rawValue, AITask.moodPassages.rawValue])
                }
            }
            if tabs.count > 1 { NanoLanguageTabs(video: video, languages: tabs) }
            NanoVoiceRow(video: video, gaps: gaps)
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
            Group {
                if clips.isEmpty {
                    Text(store.nanoIsSuggesting ? "The AI is reading the transcript…"
                         : whole ? "The reel is empty. Press Whole Clip to use all of it, or drag across words in the transcript."
                         : "No passages yet. Drag across words in the transcript, or press Suggest Passages.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView { NanoFoundList() }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: .infinity, alignment: .top)
                } else if let language {
                    ScrollView { NanoDubPassages(video: video, language: language) }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text("Changes only \(DubLanguageChoices.languageName(language)). Add or reorder in \(store.nanoLanguageName(nil, video: video)).")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .help("What you change here changes only the \(DubLanguageChoices.languageName(language)) version. Passages are added, removed and reordered in the \(store.nanoLanguageName(nil, video: video)) tab.")
                } else {
                    NanoReelCards(video: video, folded: $folded)
                }
            }
            .padding(.top, Theme.spaceXS)
        }
        .padding([.vertical, .leading], Theme.spaceM)
        // The cards' scroller sits in this margin.
        .padding(.trailing, Theme.spaceL)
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
        case full, iconPlay, shortTitle, noMood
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
                        help: "Let the AI pick passages that fit the length beside the bar. The menu sets the mood, or Prompt… says what to look for. A mood with a number has that many passages ready, no AI needed; pressing the button goes round them. Find More asks the AI for others. Find All Moods looks for every mood at once, in about a minute. Undo brings the previous ones back.",
                        ready: store.nanoPickCounts,
                        askAgain: { store.nanoSuggestPassages(askAI: true) },
                        findAll: { store.nanoFindAllMoods() }, findingAll: store.nanoIsFindingAllMoods,
                        showsMood: fit != .noMood, onPrompt: { prompting = true }, onModel: { choosingModel = true },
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
        return HStack(spacing: Theme.spaceS) {
            Text(seconds.timecode).font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(reading.fit == .none ? Color.primary : tint)
                .lineLimit(1).fixedSize()
            NanoLengthBar(fraction: reading.fraction, tint: tint, added: nextReading?.fraction, addedTint: nextTint.opacity(0.6),
                          showsTarget: reading.fit != .none)
                .contentShape(Rectangle())
                .accessibilityElement()
                .accessibilityLabel("Reel length")
                .help(whole ? "This reel uses the whole clip. Small talk at the start and end is left out."
                      : nano.targetSeconds.map { "\(reading.caption). Any length is fine; the bar compares the reel with \(nano.customLength == nil ? "the recipe's" : "your") \(Int($0.rounded())) s." }
                      ?? "The recipe sets no length.")
                .accessibilityValue("\(seconds.timecode), \(reading.caption)")
            if let next {
                Text("+\(String(format: "%.1f", max(0, next - nano.draft.duration))) s → \(NanoPassagePick.clock(next))")
                    .font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(nextTint)
                    .lineLimit(1).fixedSize()
                    .help("The reel's length with the selected words added")
            } else if whole || !reading.short.isEmpty {
                Text(whole ? "whole clip, \(reading.short)" : reading.short)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            // A whole-clip reel has no length to aim for.
            if !whole { NanoLengthMenu() }
        }
    }
}

/// "of 45 s": the length Suggest Passages fits this video's reel to.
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
            Text(nano.targetSeconds.map { "of \(Self.label($0))" } ?? "Any length").lineLimit(1)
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
