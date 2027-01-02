import SwiftUI

/// Full-recording transcript; only visible lines are laid out. The two anchors
/// live above the scroll content, so moving a cut never replaces its gesture.
struct TranscriptQAWordPanel<SelectionID: Hashable>: View {
    @Environment(\.isEnabled) private var isEnabled
    let transcript: TranscriptQATrim.Transcript
    let videoID: Int64
    let translationLanguages: [String]
    let translationsByLanguage: [String: [Int: String]]
    let preferredTranslationLanguage: String?
    /// One language's words under every line, with no switch of their own
    /// (Nano's language tabs); nil shows none.
    var lineTranslations: [Int: String]? = nil
    let sectionID: SelectionID
    let range: ClosedRange<Double>
    /// Saved picks' ranges with their palette index; their words show as
    /// pastel blocks and the first word carries the list row's bar.
    let otherRanges: [RangeReviewMarkedRange]
    let playback: PodcastHighlightTrimPlayback
    let canTrim: Bool
    let onSelect: (TranscriptQATrim.Word) -> Void
    let onPreview: (TranscriptQATrim.Edge, TranscriptQATrim.Word) -> Void
    let onCommit: () -> Void
    let onCancel: () -> Void
    /// Press a word and drag to select; a click on the selection clears it.
    /// Word clicks then no longer move the nearer end; the anchors still adjust.
    var spanSelection = false
    /// With nothing selected `range` is an empty anchor on the first painted
    /// passage; follow it when it moves. Off while an item is selected: a pick
    /// click commits an empty range on its way to the word and must not jump.
    var followsEmptyAnchor = false
    var onSpanPreview: ((ClosedRange<Double>) -> Void)? = nil
    /// The other passages of a selection made of several (span selection
    /// only); `range` is the one being edited.
    var draftSpans: [TranscriptDraftSpan] = []
    /// False when the passages are saved items that `otherRanges` already paints.
    var paintsDraftSpans = true
    /// A passage keeps its number when it is the only one.
    var numbersLoneSpan = false
    /// What a passage is called in tooltips.
    var spanNoun = "Selection"
    /// False: only a passage's number selects it; a click on its words picks the word.
    var clickSelectsSpan = true
    /// The number of `range` among them; nil while it is the only passage.
    var currentSpanNumber: Int? = nil
    /// A press with Shift held: the next span is another passage, not a
    /// change to the current one.
    var onBeginSpan: (() -> Void)? = nil
    /// A click on another passage makes it the one being edited.
    var onSelectSpan: ((Int) -> Void)? = nil
    var onDeleteSpan: ((Int) -> Void)? = nil
    /// Shown after the Translation controls (Express puts its Add button here).
    var accessory: AnyView? = nil
    /// Words carrying something placed over them (Nano's B-roll): a coloured
    /// underline, and a badge on the first word.
    var underlines: [TranscriptUnderline] = []
    /// A row pinned under the words (the range review puts Add / Clear / Reset here).
    var footer: AnyView? = nil
    /// False: no Transcript title, Translation toggle or Find row (Nano's reel
    /// column, a short transcript in a narrow pane).
    var showsChrome = true
    /// False: no "Transcript" title row, for a host that titles the panel
    /// itself (Nano step 3). The Translation controls still show when there are any.
    var showsTitle = true
    /// The length of each speaker turn beside its name ("Carlos Prates · 10 s").
    var showsTurnLengths = false
    /// The dense layouts put the speaker in a margin or in the words' colour.
    var layout = TranscriptWordLayout.standard
    /// Given, clicks select more than a word without committing it: a double
    /// click its sentence, a third the turn, the margin a turn, and Shift
    /// extends what is selected. A drag down the margin commits whole turns.
    var onSelectRange: ((_ range: ClosedRange<Double>, _ extends: Bool) -> Void)? = nil
    /// Given, the lines sit in cards, one per section (Nano's reel: a card per passage).
    var cards: TranscriptCards? = nil

    /// Playback keeps the line being spoken in view until the user scrolls
    /// the transcript; the next Play follows again. No control: it is automatic.
    @State private var followsPlayback = true
    @AppStorage("transcriptQA.showTranslation") private var showTranslation = false
    @State private var selectedTranslationLanguages: [Int64: String] = [:]
    @State private var store = TranscriptQAWordFrames()
    private var frames: [Int: CGRect] { store.frames }
    @State private var dragging: TranscriptQATrim.Edge?
    /// The word the span drag started on.
    @State private var spanAnchor: Int?
    /// The line a drag down the margin started on.
    @State private var turnAnchor: Int?
    /// The first word on each wrapped line of each saved pick, from the measured frames.
    @State private var lineActions = TranscriptQALineActions()
    @State private var spanMoved = false
    /// The span under way began with Shift held: it is a new passage.
    @State private var spanAdds = false
    @State private var pointer: CGPoint?
    @State private var dragFrame: CGRect?
    @State private var scrollDirection = 0
    @State private var lastPreviewedWord: Int?
    // Find and the one-speaker filter, as in the Transcript editor.
    @State private var searchText = ""
    @State private var speakerFilter: String?
    @State private var searchMatches: [WordMatch] = []
    @State private var matchedWords: Set<Int> = []
    @State private var currentMatch: Int?
    @FocusState private var searchFocused: Bool
    /// Bumped to scroll to the selection. The scroll runs in the change
    /// handler, which reads the range of that moment: a task started when
    /// the item changed still holds the range of the item before.
    @State private var scrollRequest = 0

    /// One search match: the line it is on and the words it touches.
    private struct WordMatch: Equatable, Sendable {
        var lineID: Int
        var wordIDs: [Int]
    }

    /// Every line on screen asks for its turn's length, which takes a look at
    /// all lines: worked out once per transcript.
    @State private var turnLengthsMemo = MemoBox<[TranscriptQATrim.Line], [Int: Double]>()
    private var turnLengths: [Int: Double] {
        showsTurnLengths ? turnLengthsMemo(transcript.lines) { TranscriptQATrim.turnLengths(transcript.lines) } : [:]
    }

    /// The lines on show: everyone's, or one speaker's.
    private var shownLines: [TranscriptQATrim.Line] {
        guard let speakerFilter else { return transcript.lines }
        return transcript.lines.filter { ($0.speaker ?? TranscriptLineFilter.unknown) == speakerFilter }
    }

    private var duration: Double { transcript.lines.last?.end ?? 0 }
    /// Left of this is the margin. A little short of the words, so a drag
    /// begun just before a row's first word still starts on that word.
    private var wordsMinX: CGFloat { layout.isDense ? Theme.spaceS + layout.marginWidth(duration: duration) - 5 : 0 }

    /// The speakers in order of appearance with their line counts, Unknown last.
    @State private var speakersMemo = MemoBox<[TranscriptQATrim.Line], [TranscriptLineFilter.Speaker]>()
    private var speakers: [TranscriptLineFilter.Speaker] { speakersMemo(transcript.lines) { speakersInOrder() } }

    private func speakersInOrder() -> [TranscriptLineFilter.Speaker] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for line in transcript.lines {
            let name = line.speaker ?? TranscriptLineFilter.unknown
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        let named = order.filter { $0 != TranscriptLineFilter.unknown }
        return (named + (counts[TranscriptLineFilter.unknown] == nil ? [] : [TranscriptLineFilter.unknown]))
            .map { .init(name: $0, count: counts[$0] ?? 0) }
    }

    /// Find again: the text, the speaker on show or the transcript changed.
    /// The matching runs off the main actor (a long podcast is many words).
    private func refreshSearch() {
        let query = TranscriptSearchRules.query(searchText)
        guard !query.isEmpty else {
            searchMatches = []; matchedWords = []; currentMatch = nil
            return
        }
        let lines = shownLines.map { (id: $0.id, words: $0.words.map { (id: $0.id, text: $0.text) }) }
        let filter = speakerFilter
        Task {
            let found = await Task.detached {
                lines.flatMap { line in
                    TranscriptSearchRules.wordMatches(query: query, words: line.words.map(\.text)).map { positions in
                        WordMatch(lineID: line.id, wordIDs: positions.map { line.words[$0].id })
                    }
                }
            }.value
            guard query == TranscriptSearchRules.query(searchText), filter == speakerFilter else { return }
            searchMatches = found
            matchedWords = Set(found.flatMap(\.wordIDs))
            currentMatch = found.isEmpty ? nil : 0
        }
    }

    private func stepMatch(forward: Bool) {
        currentMatch = TranscriptSearchRules.step(from: currentMatch, count: searchMatches.count, forward: forward)
    }

    private var currentMatchWords: Set<Int> {
        currentMatch.flatMap { searchMatches.indices.contains($0) ? Set(searchMatches[$0].wordIDs) : nil } ?? []
    }

    /// The scroller's room at the right.
    static var gutter: CGFloat { 16 }
    private static var scrollSpace: String { "qaWordViewport" }

    private var firstWord: TranscriptQATrim.Word? { transcript.words.first { TranscriptQATrim.contains($0, in: range) } }
    private var lastWord: TranscriptQATrim.Word? { transcript.words.last { TranscriptQATrim.contains($0, in: range) } }
    private var translationLanguage: String? {
        TranscriptQATrim.translationLanguage(available: translationLanguages,
            selected: selectedTranslationLanguages[videoID], preferred: preferredTranslationLanguage)
    }
    private var showsTranslation: Bool { showTranslation && translationLanguage != nil }

    private func transcriptChanged() {
        cancelDrag()
        store.keep(wordIDs: Set(transcript.words.map(\.id)))
        // A speaker the new transcript does not have shows everyone again.
        if let speakerFilter, !speakers.contains(where: { $0.name == speakerFilter }) { self.speakerFilter = nil }
        refreshSearch()
    }

    var body: some View {
        let time = playback.time
        let spokenWordID = transcript.spokenWordID(at: time, isPlaying: playback.isPlaying)
        let currentLine = transcript.lineID(at: time)
        // The equatable lines retain this reference, so even an unchanged line
        // invokes the current selection's callbacks after Clear or a pick switch.
        let actions = lineActions.update(onSelect: onSelect, onSeek: { [playback] in playback.seek(to: $0) },
                                         // Values, not self: the panel holds this
                                         // object, which would then hold the panel.
                                         onSelectTurn: { [isEnabled, canTrim, transcript, onSelectRange, onCancel] line in
                                             Self.selectTurn(line, in: transcript, allowed: isEnabled && canTrim,
                                                             select: onSelectRange, cancel: onCancel)
                                         })
        VStack(alignment: .leading, spacing: 0) {
            if showsChrome {
            if showsTitle || translationLanguage != nil || accessory != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.spaceS) {
                    if showsTitle { SectionLabel("Transcript") }
                    Spacer(minLength: 0)
                    transcriptControls
                    if let accessory { accessory }
                }
                // Narrow column: the accessory keeps the title row, the toggles get their own.
                VStack(alignment: .leading, spacing: Theme.spaceS) {
                    HStack(spacing: Theme.spaceS) {
                        if showsTitle { SectionLabel("Transcript") }
                        Spacer(minLength: 0)
                        if let accessory { accessory }
                    }
                    ScrollView(.horizontal) { transcriptControls }
                        .scrollIndicators(.hidden)
                        .frame(height: 24)
                }
            }
            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
            .padding(Theme.spaceS)
            }
            if !transcript.lines.isEmpty {
                TranscriptFindRow(searchText: $searchText, matchCount: searchMatches.count, currentMatch: currentMatch,
                                  focused: $searchFocused, speakers: speakers, speakerFilter: $speakerFilter,
                                  onStep: stepMatch, compact: layout.isDense)
                    .controlSize(.small)
                    .padding(.horizontal, Theme.spaceS).padding(.bottom, Theme.spaceS)
                    // With no title row above it the field sits at the panel's top edge.
                    .padding(.top, layout.isDense ? Theme.spaceS : 0)
            }
            }
            // Cards show even without a word: a passage of silence can be removed.
            if transcript.lines.isEmpty, cards?.sections.isEmpty ?? true {
                FormCaption("No transcript for this recording. Use the filmstrip handles to adjust the exchange.")
                    .padding(Theme.spaceM)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                transcriptScroll(spokenWordID: spokenWordID, currentLine: currentLine, actions: actions)
            }
            if let footer {
                // A dense layout runs its words close to the footer: a line
                // and a tone keep the two apart.
                if layout.isDense { Divider() }
                footer
                    .lineLimit(1).fixedSize(horizontal: false, vertical: true)
                    .padding(cards == nil ? EdgeInsets(top: Theme.spaceS, leading: Theme.spaceS, bottom: Theme.spaceS, trailing: Theme.spaceS)
                             : EdgeInsets(top: Theme.spaceS, leading: 0, bottom: 0, trailing: Self.gutter))
                    .background(layout.isDense ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear),
                                in: UnevenRoundedRectangle(bottomLeadingRadius: Theme.cardRadius, bottomTrailingRadius: Theme.cardRadius))
            }
        }
        .onChange(of: sectionID) { _, _ in cancelDrag() }
        .onChange(of: isEnabled) { _, enabled in if !enabled { cancelDrag() } }
        .onChange(of: transcript) { _, _ in transcriptChanged() }
        .onChange(of: searchText) { _, _ in refreshSearch() }
        .onChange(of: speakerFilter) { _, _ in
            // Lines leave and come back: an edge drag in flight has lost its words.
            cancelDrag()
            refreshSearch()
        }
        // The lines report their frames again if translation changes the
        // layout; clearing them would lose anchors when the layout stays equal.
        .onChange(of: showsTranslation) { _, _ in cancelDrag() }
        .onChange(of: translationLanguage) { _, _ in cancelDrag() }
        .onDisappear { cancelDrag() }
    }

    private var transcriptControls: some View {
        HStack(spacing: Theme.spaceS) {
            if let language = translationLanguage {
                Toggle("Translation", isOn: $showTranslation)
                    .toggleStyle(.checkbox).controlSize(.small)
                    .lineLimit(1).fixedSize()
                    .help("Show the translation beside each line")
                if translationLanguages.count > 1 {
                    Menu {
                        ForEach(translationLanguages, id: \.self) { option in
                            Button {
                                selectedTranslationLanguages[videoID] = option
                            } label: {
                                if option == language {
                                    Label(languageName(option), systemImage: "checkmark")
                                } else {
                                    Text(languageName(option))
                                }
                            }
                        }
                    } label: {
                        Text(languageName(language)).lineLimit(1).fixedSize()
                    }
                    .controlSize(.small).fixedSize()
                    .help("Translation language")
                    .accessibilityLabel("Translation language")
                    .accessibilityValue(languageName(language))
                }
            }
        }
        .fixedSize()
    }

    private func languageName(_ language: String) -> String {
        Locale.current.localizedString(forLanguageCode: language) ?? language
    }

    private func transcriptScroll(spokenWordID: Int?, currentLine: Int?, actions: TranscriptQALineActions) -> some View {
        GeometryReader { geometry in
            // Both columns always fit the pane (the scroller's gutter included):
            // text wraps in a narrow pane and the user widens the column for
            // more room. Sideways scrolling would hide the translation.
            let contentWidth = max(120, geometry.size.width - Self.gutter)
            let columnWidth = max(40, (contentWidth - 5 * Theme.spaceS) / 2)
            let names = layout.isDense ? speakers.map(\.name) : []
            let namesAnyone = names.contains { $0 != TranscriptLineFilter.unknown }
            ScrollViewReader { proxy in
                ZStack(alignment: .topLeading) {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: layout.isDense || cards != nil ? 0 : 2) {
                            if let cards {
                                cardItems(cards, spokenWordID: spokenWordID, columnWidth: columnWidth, actions: actions)
                            } else {
                            ForEach(shownLines, id: \.scrollID) { line in
                                lineView(line, spokenWordID: spokenWordID, columnWidth: columnWidth, names: names,
                                         namesAnyone: namesAnyone, actions: actions)
                            }
                            }
                        }
                        .padding(cards == nil ? Theme.spaceS : 0)
                        .frame(width: contentWidth, alignment: .leading)
                        .contentShape(Rectangle())
                        .gesture(spanGesture(viewportHeight: geometry.size.height),
                                 including: spanSelection && canTrim && isEnabled ? .all : .subviews)
                        // Word clicks outside span mode: the word under the
                        // pointer, found by its frame (words are not buttons).
                        .gesture(SpatialTapGesture(coordinateSpace: .named(Self.scrollSpace)).onEnded { value in
                            guard isEnabled, canTrim, !spanSelection,
                                  let id = TranscriptQATrim.word(at: value.location, frames: frames),
                                  transcript.words.indices.contains(id) else { return }
                            actions.onSelect(transcript.words[id])
                        }, including: !spanSelection && canTrim && isEnabled ? .all : .subviews)
                        // Outside the words' gestures: its rows have their own.
                        if let after = cards?.after { after.frame(width: contentWidth, alignment: .leading) }
                        }
                    }
                    // Scrolling changes the word under a stationary pointer.
                    .onChange(of: store.frames) { _, _ in previewAtPointer() }
                    // The user scrolled to read elsewhere: playback stops pulling
                    // the view back until the next Play.
                    .onScrollPhaseChange { _, phase in
                        if phase == .interacting || phase == .tracking { followsPlayback = false }
                    }
                    anchor(.start, word: firstWord, viewportHeight: geometry.size.height)
                    anchor(.end, word: lastWord, viewportHeight: geometry.size.height)
                    // Keyed by text, never the bare number: a line's ID is
                    // its index, and `scrollTo(1)` would find passage #1's
                    // badge here instead of line 1 and scroll nowhere.
                    ForEach(numberedSpans.map { (key: "span-\($0.number)", span: $0) }, id: \.key) {
                        spanControls($0.span, among: numberedSpans)
                    }
                    if cards == nil {
                        TranscriptOverviewMarks(transcript: transcript, range: range, otherRanges: paintedRanges)
                            .frame(width: TranscriptOverviewMarks.width, height: geometry.size.height)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .coordinateSpace(name: Self.scrollSpace)
                .clipped()
                .onAppear { scrollToSelection(proxy) }
                .onChange(of: sectionID) { _, _ in
                    // A word click on another item selects it with that word;
                    // the new range arrives with the next update, so scroll then.
                    // Once more a moment later: a passage far down the lazy
                    // stack has no row yet on the first try, and the scroll
                    // stops short of it.
                    Task { @MainActor in
                        scrollRequest += 1
                        // A far passage takes more than one pass: each scroll
                        // lays out more of the lazy stack and lands nearer.
                        for delay in [60, 150, 300, 500] {
                            try? await Task.sleep(for: .milliseconds(delay))
                            scrollRequest += 1
                        }
                    }
                }
                .onChange(of: cards?.focus) { _, id in
                    // Only as far as it takes to see the card.
                    guard let id else { return }
                    Task { @MainActor in proxy.scrollTo(TranscriptCardItemID(section: id, part: .header)) }
                }
                .onChange(of: layout) { _, _ in
                    // The other layout has other row heights: keep the line
                    // that was at the top there.
                    cancelDrag()
                    let top = frames.filter { $0.value.maxY > 0 }.keys.min()
                    guard let top, transcript.lineOfWord.indices.contains(top) else { return }
                    let id = TranscriptLineScrollID(line: transcript.lineOfWord[top])
                    Task { @MainActor in proxy.scrollTo(id, anchor: .top) }
                }
                .onChange(of: scrollRequest) { _, _ in
                    if dragging == nil, spanAnchor == nil { scrollToSelection(proxy) }
                }
                .onChange(of: range) { old, new in
                    // With nothing selected the range is an empty anchor on the
                    // first painted passage; it moves when the kept items load
                    // after the words. Edits of a real range never scroll.
                    if followsEmptyAnchor, new.lowerBound == new.upperBound, old != new { scrollToSelection(proxy) }
                }
                .onChange(of: transcript) { _, _ in
                    // An edited reel stays where it was scrolled to.
                    guard cards == nil else { return }
                    // The new lines are not laid out in this update yet, so a
                    // scroll issued now finds no target and the words stay at
                    // the top. Scroll once the lazy stack has them.
                    Task { @MainActor in scrollToSelection(proxy) }
                }
                .onChange(of: currentMatch) { _, index in
                    guard let index, searchMatches.indices.contains(index) else { return }
                    proxy.scrollTo(TranscriptLineScrollID(line: searchMatches[index].lineID), anchor: .center)
                }
                .onChange(of: searchMatches) { _, found in
                    // A new search opens on its first match.
                    if currentMatch == 0, let first = found.first { proxy.scrollTo(TranscriptLineScrollID(line: first.lineID), anchor: .center) }
                }
                .onChange(of: currentLine) { _, id in
                    guard followsPlayback, playback.isPlaying, dragging == nil, let id else { return }
                    proxy.scrollTo(TranscriptLineScrollID(line: id), anchor: .center)
                }
                .onChange(of: playback.isPlaying) { _, playing in
                    guard playing else { return }
                    followsPlayback = true
                    if dragging == nil, let currentLine { proxy.scrollTo(TranscriptLineScrollID(line: currentLine), anchor: .center) }
                }
                .task(id: scrollDirection) {
                    guard scrollDirection != 0 else { return }
                    while !Task.isCancelled, dragging != nil || spanAnchor != nil, isEnabled {
                        let words = scrollOneLine(proxy, viewportHeight: geometry.size.height)
                        // A longer line moves the text further: wait longer after it.
                        do { try await Task.sleep(for: .milliseconds(max(120, words * 2))) }
                        catch { return }
                    }
                }
            }
        }
    }

    private func lineView(_ line: TranscriptQATrim.Line, spokenWordID: Int?, columnWidth: CGFloat, names: [String],
                          namesAnyone: Bool, namesTurn: Bool = false, actions: TranscriptQALineActions) -> some View {
        TranscriptQALineView(
            line: line,
            matchedWordIDs: matchedWords.isEmpty ? [] : matchedWords.intersection(line.words.map(\.id)),
            currentMatchWordIDs: currentMatchWords.isEmpty ? []
                : currentMatchWords.intersection(line.words.map(\.id)),
            columnWidth: columnWidth,
            selection: TranscriptQATrim.selectionRange(range, in: line),
            startEdgeWordIDs: spanSelection ? [] : TranscriptQATrim.startEdgeWordIDs(in: line, range: range),
            otherRanges: paintedRanges.filter { TranscriptQATrim.touches($0.range, line: line) },
            underlines: underlines.filter { TranscriptQATrim.touches($0.range, line: line) },
            spokenWordID: spokenWordID.flatMap { id in line.words.contains { $0.id == id } ? id : nil },
            showsTranslation: showsTranslation || lineTranslations != nil,
            translation: lineTranslations?[line.id]
                ?? translationLanguage.flatMap { translationsByLanguage[$0]?[line.id] },
            canTrim: canTrim,
            spanSelection: spanSelection, addsSpans: onBeginSpan != nil,
            turnSeconds: turnLengths[line.id],
            layout: layout,
            shortName: line.speaker.map { SpeakerShortNames.short($0, among: names) },
            marksUnknown: namesAnyone,
            timeWidth: TranscriptWordLayout.timeWidth(duration: duration),
            selectsTurns: onSelectRange != nil,
            isWholeTurn: !line.continuesSpeaker && transcript.lines[safe: line.id + 1]?.continuesSpeaker != true,
            showsLineHeader: cards == nil, namesTurn: namesTurn,
            store: store,
            onSelectTurn: { actions.onSelectTurn(line.id) },
            onSelect: { actions.onSelect($0) },
            onSeek: { actions.onSeek($0) })
            .equatable()
    }

    /// The passages as cards: a header, the words, and what there is to say
    /// about them. Header, lines and foot are items of their own, so a long
    /// passage is still laid out line by line; together they draw one card.
    /// An item is known by its card: by position alone, two passages that
    /// trade places would keep each other's words on screen.
    private func cardItems(_ cards: TranscriptCards, spokenWordID: Int?, columnWidth: CGFloat, actions: TranscriptQALineActions) -> some View {
        ForEach(cards.items(lineCount: transcript.lines.count), id: \.id) { item in
            let section = cards.sections[item.index]
            let fill = cards.fill(item.index)
            switch item.id.part {
            case .header:
                cards.header(item.index)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.spaceS).padding(.vertical, cards.folded ? 4 : 6)
                    .background(fill, in: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
                    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("qaWordViewport")).minY }) {
                        cards.frames?.tops[section.id] = $0
                    }
            case .line(let offset):
                lineView(transcript.lines[section.lines.lowerBound + offset], spokenWordID: spokenWordID, columnWidth: columnWidth,
                         names: [], namesAnyone: false, namesTurn: section.namesTurns, actions: actions)
                    .padding(.horizontal, Theme.spaceXS)
                    // A point over the neighbours: no seam between items.
                    .background { Rectangle().fill(fill).padding(.vertical, -0.5) }
            case .foot:
                VStack(alignment: .leading, spacing: 0) { cards.note(item.index) }
                    .frame(maxWidth: .infinity, minHeight: cards.folded ? 1 : 6, alignment: .leading)
                    .background(fill, in: UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6))
                    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("qaWordViewport")).maxY }) {
                        cards.frames?.bottoms[section.id] = $0
                    }
                    .padding(.bottom, cards.folded ? 4 : Theme.spaceS)
            }
        }
    }

    /// Scroll to a line, wherever it is drawn.
    private func scroll(_ proxy: ScrollViewProxy, toLine line: Int, anchor: UnitPoint) {
        if let cards {
            if let id = cards.itemID(ofLine: line) { proxy.scrollTo(id, anchor: anchor) }
        } else {
            proxy.scrollTo(TranscriptLineScrollID(line: line), anchor: anchor)
        }
    }

    @ViewBuilder
    private func anchor(_ edge: TranscriptQATrim.Edge, word: TranscriptQATrim.Word?, viewportHeight: CGFloat) -> some View {
        let frame = word.flatMap { frames[$0.id] } ?? (dragging == edge ? dragFrame : nil)
        if let frame {
            Rectangle().fill(Color.accentColor)
                .frame(width: 3, height: max(18, frame.height))
                .overlay(alignment: edge == .start ? .top : .bottom) {
                    Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                }
                .frame(width: 20, height: max(28, frame.height + 8))
                .contentShape(Rectangle())
                .position(x: edge == .start ? frame.minX : frame.maxX, y: frame.midY)
                .onHover { hovering in
                    guard canTrim else { return }
                    // An open hand over the handle, a closed one while dragging.
                    if hovering { if dragging == nil { TranscriptQAWordCursor.set(.openHand) } }
                    else if dragging == nil { TranscriptQAWordCursor.set(nil) }
                }
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.scrollSpace))
                    .onChanged { value in
                        guard isEnabled, canTrim else { return }
                        if dragging == nil {
                            dragging = edge
                            dragFrame = frame
                            lastPreviewedWord = nil
                            playback.pause()
                            TranscriptQAWordCursor.set(.closedHand)
                        }
                        pointer = value.location
                        scrollDirection = value.location.y < 32 ? -1 : value.location.y > viewportHeight - 32 ? 1 : 0
                        // The handle is wider than the word's edge: a press
                        // without movement must not take the neighbouring word.
                        if abs(value.translation.width) > 3 || abs(value.translation.height) > 3 { previewAtPointer() }
                    }
                    .onEnded { _ in
                        guard dragging != nil else { return }
                        clearDrag()
                        TranscriptQAWordCursor.set(nil)
                        if isEnabled { onCommit() } else { onCancel() }
                    })
                .help(edge == .start ? "Drag to move the start" : "Drag to move the end")
                .accessibilityElement()
                .accessibilityLabel(edge == .start ? "Selection start" : "Selection end")
                .accessibilityValue((edge == .start ? range.lowerBound : range.upperBound).timecode)
                .accessibilityAdjustableAction { direction in
                    guard isEnabled, canTrim, let word,
                          let index = transcript.words.firstIndex(where: { $0.id == word.id }) else { return }
                    let next: Int
                    switch direction {
                    case .increment: next = index + 1
                    case .decrement: next = index - 1
                    @unknown default: return
                    }
                    guard transcript.words.indices.contains(next) else { return }
                    onPreview(edge, transcript.words[next])
                    onCommit()
                }
                .disabled(!canTrim)
        }
    }

    /// Saved items' passages plus the selection's other passages.
    private var paintedRanges: [RangeReviewMarkedRange] {
        guard paintsDraftSpans else { return otherRanges }
        return otherRanges + draftSpans.map { RangeReviewMarkedRange(range: $0.range, paletteIndex: RangeReviewMarkedRange.draftSlot) }
    }

    /// Every passage of a selection made of several, the current one included.
    private var numberedSpans: [TranscriptDraftSpan] {
        guard spanSelection, !draftSpans.isEmpty || (numbersLoneSpan && currentSpanNumber != nil) else { return [] }
        let current = currentSpanNumber.flatMap { number in
            range.upperBound > range.lowerBound ? TranscriptDraftSpan(number: number, range: range) : nil
        }
        return (draftSpans + [current].compactMap { $0 }).sorted { $0.number < $1.number }
    }

    /// "#2" at the passage's first word and a delete button at its last.
    @ViewBuilder
    private func spanControls(_ span: TranscriptDraftSpan, among spans: [TranscriptDraftSpan]) -> some View {
        let firstWord = transcript.words.first { TranscriptQATrim.contains($0, in: span.range) }
        let lastWord = transcript.words.last { TranscriptQATrim.contains($0, in: span.range) }
        let first = firstWord.flatMap { frames[$0.id] }
        let last = lastWord.flatMap { frames[$0.id] }
        // Overlapping passages can start or end on the same word: their
        // controls sit side by side, in number order, not on top of each other.
        let earlier = spans.filter { $0.number < span.number }
        let badgeShift = CGFloat(earlier.filter { other in
            transcript.words.first { TranscriptQATrim.contains($0, in: other.range) }?.id == firstWord?.id
        }.count) * 26
        let deleteShift = CGFloat(earlier.filter { other in
            transcript.words.last { TranscriptQATrim.contains($0, in: other.range) }?.id == lastWord?.id
        }.count) * 20
        let isCurrent = span.number == currentSpanNumber
        if let first {
            Button { onSelectSpan?(span.number) } label: {
                Text("\(span.number)")
                    .font(.caption2.weight(.bold)).monospacedDigit().lineLimit(1).fixedSize()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(isCurrent ? Color.accentColor : Color.secondary, in: .capsule)
            }
            .buttonStyle(.plain)
            .position(x: first.minX + 4 + badgeShift, y: first.minY - 5)
            .disabled(!isEnabled || !canTrim)
            .help(isCurrent ? "\(spanNoun) \(span.number): the one being adjusted" : "Adjust \(spanNoun.lowercased()) \(span.number)")
            .accessibilityLabel("\(spanNoun) \(span.number)")
        }
        if let last, let onDeleteSpan {
            Button { onDeleteSpan(span.number) } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isCurrent ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
            .position(x: last.maxX + 12 + deleteShift, y: last.minY - 5)
            .disabled(!isEnabled || !canTrim)
            .help("Remove \(spanNoun.lowercased()) \(span.number)")
            .accessibilityLabel("Remove \(spanNoun.lowercased()) \(span.number)")
        }
    }

    private func previewAtPointer() {
        guard isEnabled, let pointer,
              let id = turnAnchor == nil ? TranscriptQATrim.nearestWord(at: pointer, frames: frames)
                : TranscriptTurns.line(atY: pointer.y, frames: frames, lineOfWord: transcript.lineOfWord)
                    .flatMap({ transcript.lines[$0].words.first?.id }), id != lastPreviewedWord,
              transcript.words.indices.contains(id) else { return }
        if let turnAnchor {
            let from = TranscriptTurns.words(ofLine: turnAnchor, in: transcript.lines)
            let to = TranscriptTurns.words(ofLine: transcript.lineOfWord[id], in: transcript.lines)
            // Within one turn it is a click, however the pointer trembles:
            // the turn is selected. Reaching another makes it a drag.
            let reachesAnother = from.first?.id != to.first?.id
            guard reachesAnother || spanMoved else { return }
            spanMoved = reachesAnother
            lastPreviewedWord = id
            if let range = TranscriptTurns.range(from + to) { onSpanPreview?(range) }
            return
        }
        if let spanAnchor, transcript.words.indices.contains(spanAnchor) {
            lastPreviewedWord = id
            onSpanPreview?(Self.span(from: transcript.words[spanAnchor], to: transcript.words[id]))
        } else if let dragging {
            lastPreviewedWord = id
            onPreview(dragging, transcript.words[id])
        }
    }

    /// The words between two ends, whichever order they were dragged in.
    nonisolated static func span(from a: TranscriptQATrim.Word, to b: TranscriptQATrim.Word) -> ClosedRange<Double> {
        min(a.start, b.start)...max(a.end, b.end)
    }

    private func spanGesture(viewportHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.scrollSpace))
            .onChanged { value in
                guard isEnabled, canTrim, spanSelection else { return }
                if spanAnchor == nil, dragging == nil, onSelectRange != nil, value.startLocation.x < wordsMinX {
                    // The margin: whole turns, as they are dragged over.
                    guard let line = TranscriptTurns.line(atY: value.startLocation.y, frames: frames, lineOfWord: transcript.lineOfWord),
                          let first = transcript.lines[line].words.first?.id else { return }
                    turnAnchor = line
                    spanAnchor = first
                    spanMoved = false
                    lastPreviewedWord = nil
                    playback.pause()
                }
                if spanAnchor == nil {
                    guard dragging == nil,
                          let id = TranscriptQATrim.nearestWord(at: value.startLocation, frames: frames)
                            ?? TranscriptQATrim.nearestWord(at: value.location, frames: frames) else { return }
                    // Shift adds a passage to the selection; without it the
                    // span replaces the current passage.
                    spanAdds = onBeginSpan != nil && NSEvent.modifierFlags.contains(.shift) && range.upperBound > range.lowerBound
                    if spanAdds { onBeginSpan?() }
                    spanAnchor = id
                    spanMoved = false
                    lastPreviewedWord = nil
                    playback.pause()
                }
                let dragged = abs(value.translation.width) > 3 || abs(value.translation.height) > 3
                if turnAnchor == nil, dragged { spanMoved = true }
                pointer = value.location
                if spanMoved || turnAnchor != nil { previewAtPointer() }
                // A press near an edge must not scroll another turn under it.
                scrollDirection = !(dragged || spanMoved) ? 0 : value.location.y < 32 ? -1 : value.location.y > viewportHeight - 32 ? 1 : 0
            }
            .onEnded { value in
                guard let anchor = spanAnchor else { return }
                let moved = spanMoved
                let added = spanAdds, turn = turnAnchor
                clearDrag()
                guard isEnabled, transcript.words.indices.contains(anchor) else { onCancel(); return }
                let word = transcript.words[anchor]
                if moved {
                    onCommit()
                } else if let turn {
                    selectTurn(turn)
                } else if let onSelectRange, let wider = widerClick(on: word) {
                    onSelectRange(wider.range, wider.extends)
                } else if !added, clickSelectsSpan, let onSelectSpan,
                          let other = draftSpans.filter({ TranscriptQATrim.contains(word, in: $0.range) })
                            .min(by: { ($0.range.upperBound - $0.range.lowerBound) < ($1.range.upperBound - $1.range.lowerBound) }) {
                    // A click on another passage of the selection edits that one.
                    onSelectSpan(other.number)
                    onCancel()
                } else if word.end > word.start {
                    // A click, inside or outside the current selection, drops
                    // it and starts a new one at this word; Clear empties it.
                    onSpanPreview?(Self.span(from: word, to: word))
                    onCommit()
                } else {
                    onCancel()
                }
            }
    }

    /// What a click selects beyond its word: Shift extends the selection to
    /// it, a second click takes the sentence and a third the turn. Nil for a
    /// plain click.
    private func widerClick(on word: TranscriptQATrim.Word) -> (range: ClosedRange<Double>, extends: Bool)? {
        // The click's own flags, not the keyboard's now: Shift may be up again.
        if (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.shift), range.upperBound > range.lowerBound {
            return (TranscriptTurns.extending(range, to: word), true)
        }
        let clicks = NSApp.currentEvent?.clickCount ?? 1
        guard clicks > 1 else { return nil }
        let words = clicks == 2 ? TranscriptTurns.sentence(around: word.id, in: transcript)
            : TranscriptTurns.words(ofLine: transcript.lineOfWord[word.id], in: transcript.lines)
        return TranscriptTurns.range(words).map { ($0, false) }
    }

    private func selectTurn(_ line: Int) {
        Self.selectTurn(line, in: transcript, allowed: isEnabled && canTrim, select: onSelectRange, cancel: onCancel)
    }

    private static func selectTurn(_ line: Int, in transcript: TranscriptQATrim.Transcript, allowed: Bool,
                                   select: ((ClosedRange<Double>, Bool) -> Void)?, cancel: () -> Void) {
        guard allowed, let range = TranscriptTurns.range(TranscriptTurns.words(ofLine: line, in: transcript.lines))
        else { cancel(); return }
        select?(range, false)
    }

    /// Advance one visible line per tick; the gesture and pointer stay in the
    /// fixed viewport while newly materialized LazyVStack words update frames.
    /// Returns how many words the line scrolled to has.
    private func scrollOneLine(_ proxy: ScrollViewProxy, viewportHeight: CGFloat) -> Int {
        let visible = frames.filter { $0.value.maxY > 0 && $0.value.minY < viewportHeight }
        let id = scrollDirection < 0 ? visible.keys.min() : visible.keys.max()
        // Only the lines on show have a place to scroll to.
        let lines = shownLines
        guard let id, let index = lines.firstIndex(where: { $0.words.contains { $0.id == id } }) else { return 0 }
        let next = min(lines.count - 1, max(0, index + scrollDirection))
        scroll(proxy, toLine: lines[next].id, anchor: scrollDirection < 0 ? .top : .bottom)
        return lines[next].words.count
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy) {
        // With nothing selected the first card's header stays in view.
        if cards != nil, range.upperBound <= range.lowerBound { return }
        let line = transcript.lines.first { $0.words.contains { TranscriptQATrim.contains($0, in: range) } }
            ?? transcript.lines.first { $0.end > range.lowerBound }
        guard let line else { return }
        // The passage is another speaker's than the one on show: show everyone.
        if let speakerFilter, (line.speaker ?? TranscriptLineFilter.unknown) != speakerFilter { self.speakerFilter = nil }
        scroll(proxy, toLine: line.id, anchor: .top)
    }

    private func clearDrag() {
        if dragging != nil { TranscriptQAWordCursor.set(nil) }
        dragging = nil
        spanAnchor = nil
        turnAnchor = nil
        spanMoved = false
        spanAdds = false
        pointer = nil
        dragFrame = nil
        scrollDirection = 0
        lastPreviewedWord = nil
    }

    private func cancelDrag() {
        guard dragging != nil || spanAnchor != nil else { return }
        clearDrag()
        onCancel()
    }
}

/// Constants and the anchor cursor shared by every word panel instance.
enum TranscriptQAWordCursor {
    /// Gap between word tokens on a line; a selected block fills it.
    static let wordSpacing: CGFloat = 3
    /// Gap between wrapped rows of one line; a selected block fills it too.
    static let rowSpacing: CGFloat = 2

    /// The accent toned down over the window background, opaque so adjoining
    /// word rectangles join without seams.
    /// The selection's other passages: lighter than the one being edited.
    static var draftColor: Color {
        Color(nsColor: NSColor.controlAccentColor.blended(withFraction: 0.85, of: .windowBackgroundColor)
              ?? NSColor.controlAccentColor.withAlphaComponent(0.15))
    }

    static var selectionColor: Color {
        Color(nsColor: NSColor.controlAccentColor.blended(withFraction: 0.7, of: .windowBackgroundColor)
              ?? NSColor.controlAccentColor.withAlphaComponent(0.3))
    }

    /// One pushed cursor at a time: nil restores the arrow.
    private static var pushed = false
    static func set(_ cursor: NSCursor?) {
        if pushed { NSCursor.pop(); pushed = false }
        if let cursor { cursor.push(); pushed = true }
    }
}

/// Non-observable callback storage: refreshing callbacks must not invalidate
/// every line, and an equatable line must not keep a previous pick's action.
private final class TranscriptQALineActions {
    var onSelect: (TranscriptQATrim.Word) -> Void = { _ in }
    var onSeek: (Double) -> Void = { _ in }
    var onSelectTurn: (Int) -> Void = { _ in }

    func update(onSelect: @escaping (TranscriptQATrim.Word) -> Void,
                onSeek: @escaping (Double) -> Void,
                onSelectTurn: @escaping (Int) -> Void) -> TranscriptQALineActions {
        self.onSelectTurn = onSelectTurn
        self.onSelect = onSelect
        self.onSeek = onSeek
        return self
    }
}

/// Rendering inputs are local to one speaker line. No playback observation or
/// panel-wide frame/selection state is read while constructing its word tokens.
private struct TranscriptQALineView: View, Equatable {
    let line: TranscriptQATrim.Line
    /// This line's words in a search match, and those in the match being stepped to.
    var matchedWordIDs: Set<Int> = []
    var currentMatchWordIDs: Set<Int> = []
    let columnWidth: CGFloat
    let selection: ClosedRange<Double>?
    let startEdgeWordIDs: Set<Int>
    let otherRanges: [RangeReviewMarkedRange]
    var underlines: [TranscriptUnderline] = []
    let spokenWordID: Int?
    let showsTranslation: Bool
    let translation: String?
    let canTrim: Bool
    let spanSelection: Bool
    let addsSpans: Bool
    /// The turn this line opens, in seconds, shown beside the speaker.
    var turnSeconds: Double? = nil
    var layout = TranscriptWordLayout.standard
    /// The speaker as the margin writes it.
    var shortName: String? = nil
    /// The transcript names someone, so a line nobody is known to speak says so.
    var marksUnknown = false
    var timeWidth: CGFloat = 0
    /// A click in the margin takes the turn.
    var selectsTurns = false
    /// The speaker says this line and no other before someone else talks.
    var isWholeTurn = false
    /// False: no name and time over the words (a card's header says them).
    var showsLineHeader = true
    /// In a card where several people speak, a turn opens with its name.
    var namesTurn = false
    /// Where the words' frames go; a reference, so not part of `==`.
    let store: TranscriptQAWordFrames
    var onSelectTurn: () -> Void = {}
    let onSelect: (TranscriptQATrim.Word) -> Void
    let onSeek: (Double) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.columnWidth == rhs.columnWidth
            && lhs.matchedWordIDs == rhs.matchedWordIDs && lhs.currentMatchWordIDs == rhs.currentMatchWordIDs
            && lhs.selection == rhs.selection && lhs.startEdgeWordIDs == rhs.startEdgeWordIDs
            && lhs.otherRanges == rhs.otherRanges && lhs.underlines == rhs.underlines && lhs.spokenWordID == rhs.spokenWordID
            && lhs.showsTranslation == rhs.showsTranslation && lhs.translation == rhs.translation
            && lhs.canTrim == rhs.canTrim && lhs.spanSelection == rhs.spanSelection && lhs.addsSpans == rhs.addsSpans
            && lhs.turnSeconds == rhs.turnSeconds && lhs.layout == rhs.layout && lhs.shortName == rhs.shortName
            && lhs.marksUnknown == rhs.marksUnknown && lhs.timeWidth == rhs.timeWidth && lhs.selectsTurns == rhs.selectsTurns
            && lhs.isWholeTurn == rhs.isWholeTurn
            && lhs.showsLineHeader == rhs.showsLineHeader && lhs.namesTurn == rhs.namesTurn
    }

    private func isSelected(_ word: TranscriptQATrim.Word) -> Bool {
        selection.map { TranscriptQATrim.contains(word, in: $0) } ?? false
    }

    private func reportPlacement(_ frames: [Int: CGRect]) {
        // Layout runs during a view update; the store publishes on the next turn.
        store.place(line: line.id, frames: frames)
    }

    @State private var hoversMargin = false
    /// Its place on screen is kept by this, not by the line's number, which
    /// changes when a passage before it goes.
    @State private var viewID = UUID()

    var body: some View {
        if layout.isDense { denseLine } else { standardLine }
    }

    private var isTurnStart: Bool { !line.continuesSpeaker }
    private var speakerColor: Color { line.speaker.map { SpeakerColors.pastel(for: $0) } ?? .secondary }

    /// The words with a margin at their left. A line continuing the turn
    /// joins the one above with no gap, so a long answer reads as one block.
    private var denseLine: some View {
        VStack(alignment: .leading, spacing: 2) {
            words(line)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pointerStyle(.horizontalText)
            if showsTranslation, let translation {
                Text(translation).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 4)
            }
        }
            .padding(.leading, layout == .names ? 9 + TranscriptWordLayout.nameWidth + timeWidth + 8
                     : TranscriptWordLayout.circleSize + 6)
            .padding(.top, isTurnStart ? 0 : TranscriptQAWordCursor.rowSpacing)
            // A turn of a single row leaves air under its label, or short
            // answers stack their labels edge to edge. Two rows are taller.
            .frame(minHeight: isWholeTurn ? TranscriptWordLayout.shortTurnHeight : nil, alignment: .topLeading)
            .overlay(alignment: .topLeading) { margin }
            .padding(.top, isTurnStart ? Theme.spaceXS : 0)
    }

    /// Who speaks. Clicks are the panel's: it resolves them by position, as
    /// it does for the words.
    private var margin: some View {
        Group {
            if layout == .names { nameMargin } else { circleMargin }
        }
        .contentShape(Rectangle())
        .onHover { hoversMargin = selectsTurns && $0 }
        .help(turnHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([line.speaker, line.start.timecode, turnSeconds.map(TranscriptQATrim.turnLabel)]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Selects the whole turn")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSelectTurn() }
        .accessibilityHidden(!isTurnStart)
    }

    private var turnHelp: String {
        let who = [line.speaker ?? (marksUnknown ? TranscriptLineFilter.unknown : nil), line.start.timecode,
                   turnSeconds.map(TranscriptQATrim.turnLabel)].compactMap { $0 }.joined(separator: " · ")
        return selectsTurns ? who + "\nClick to select the whole turn, or drag down over several" : who
    }

    private var nameMargin: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(line.speaker == nil ? AnyShapeStyle(.quaternary) : AnyShapeStyle(speakerColor.opacity(0.75)))
                .frame(width: 3).frame(maxHeight: .infinity)
                .padding(.trailing, 6)
            // The length goes under the name where the turn has a second row.
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 3) {
                    name
                    if let turnSeconds {
                        Text(TranscriptQATrim.turnLabel(turnSeconds))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                name
            }
            .frame(width: TranscriptWordLayout.nameWidth, alignment: .topLeading)
            Text(line.start.timecode)
                .font(.caption.monospacedDigit())
                .foregroundStyle(isTurnStart ? .secondary : .tertiary)
                .frame(width: timeWidth, alignment: .trailing)
                .padding(.top, 1)
        }
        .lineLimit(1)
        .padding(.trailing, 4)
        .background(hoversMargin ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 3))
    }

    @ViewBuilder
    private var name: some View {
        Group {
            if isTurnStart, let text = shortName ?? (marksUnknown ? TranscriptLineFilter.unknown : nil) {
                Text(text).fontWeight(.semibold).foregroundStyle(speakerColor)
            } else {
                Text(" ").accessibilityHidden(true)
            }
        }
        .font(.caption).truncationMode(.tail)
        .padding(.top, 1)
    }

    private var circleMargin: some View {
        Group {
            if isTurnStart, line.speaker != nil || marksUnknown {
                Text(line.speaker.map(SpeakerShortNames.initials) ?? "?")
                    .font(.system(size: 8, weight: .bold)).lineLimit(1).fixedSize()
                    .foregroundStyle(Color(nsColor: .textBackgroundColor))
                    .frame(width: TranscriptWordLayout.circleSize, height: TranscriptWordLayout.circleSize)
                    .background(speakerColor, in: Circle())
                    .overlay { if hoversMargin { Circle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.5) } }
                    .offset(y: -1)
            } else {
                Color.clear
            }
        }
        .frame(width: TranscriptWordLayout.circleSize, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private var standardLine: some View {
        HStack(alignment: .top, spacing: Theme.spaceS) {
            originalLine(line)
                .frame(width: showsTranslation ? columnWidth : nil, alignment: .leading)
            if showsTranslation {
                translationText(line)
                    .frame(width: columnWidth, alignment: .topLeading)
            }
        }
        .padding(.horizontal, Theme.spaceXS)
        .padding(.vertical, 4)
        // The line being spoken is not tinted: a block behind the whole turn
        // read as part of the selection. The yellow spoken word and Follow
        // scrolling show where playback is.
    }

    @ViewBuilder
    private func translationText(_ line: TranscriptQATrim.Line) -> some View {
        if let text = translation {
            let inside = line.words.contains { isSelected($0) }
            Text(text)
                .font(.callout)
                .foregroundStyle(inside ? Color.primary : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } else {
            Text("—").font(.callout).foregroundStyle(.tertiary)
        }
    }

    private func originalLine(_ line: TranscriptQATrim.Line) -> some View {
        // Laid out like a row of the reel list: who is talking at the left,
        // the time at the far right, and the words under them from the
        // column's own left edge.
        VStack(alignment: .leading, spacing: 2) {
            if showsLineHeader {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                if let speaker = line.speaker, !line.continuesSpeaker {
                    SpeakerPill(speaker: speaker, font: .caption.weight(.semibold))
                        .help(speaker)
                    if let turnSeconds {
                        Text(TranscriptQATrim.turnLabel(turnSeconds))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                            .help("How long this turn runs")
                    }
                }
                Spacer(minLength: 0)
                Button(line.start.timecode) { onSeek(line.start) }
                    .buttonStyle(.plain)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
                    .help("Move the playhead to \(line.start.timecode)")
            }
            } else if namesTurn, let speaker = line.speaker, !line.continuesSpeaker {
                SpeakerPill(speaker: speaker, font: .caption.weight(.semibold)).help(speaker)
            }
            words(line)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The words, wrapped, reporting their frames to the panel.
    private func words(_ line: TranscriptQATrim.Line) -> some View {
        Group {
            FlowLayout(spacing: wordSpacing,
                       rowSpacing: TranscriptQAWordCursor.rowSpacing,
                       onPlace: FlowLayoutPlacementReporter(report: reportPlacement)) {
                let marks = line.words.map(mark)
                let lines = line.words.map(underline)
                ForEach(line.words.indices, id: \.self) { index in
                    wordToken(line.words[index], mark: marks[index],
                              joinsPrevious: joins(marks, index, index - 1), joinsNext: joins(marks, index, index + 1))
                        .overlay(alignment: .bottomLeading) {
                            if let under = lines[index] {
                                let reach = wordSpacing + 1
                                let joined = lines.indices.contains(index + 1) && lines[index + 1] == under
                                Rectangle().fill(under.color).frame(height: 3)
                                    .padding(.trailing, joined ? -reach : 0)
                                    .offset(y: 3)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            if let under = lines[index], let label = under.label,
                               index == 0 ? under.range.lowerBound >= line.words[index].start - 0.01
                                          : lines[index - 1] != under {
                                Text(label).font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
                                    .padding(.horizontal, 3)
                                    .background(under.color, in: RoundedRectangle(cornerRadius: 3))
                                    .fixedSize()
                                    .offset(x: -2, y: -10)
                                    .allowsHitTesting(false)
                            }
                        }
                        // Above the next row's blocks, which reach up into the gap.
                        .zIndex(lines[index] == nil ? 0 : 1)
                        .layoutValue(key: FlowLayoutItemID.self, value: line.words[index].id)
                }
            }
            // One accessibility element per line, not per word.
            .accessibilityElement(children: .combine)
            .help(layout.isDense ? "" : spanSelection ? "Click a word to start a selection there, or press and drag to select a passage."
                    + (!addsSpans ? "" : " Hold Shift to add another passage to the selection.")
                  : "Click to select just this word; drag an anchor or use the Start / End buttons to extend")
            .onGeometryChange(for: CGPoint.self, of: { $0.frame(in: .named("qaWordViewport")).origin }) {
                store.move(view: viewID, to: $0)
            }
            .onAppear { store.appear(line: line.id, view: viewID) }
            .onChange(of: line.id) { _, id in store.renumber(view: viewID, line: id) }
            .onDisappear { store.disappear(view: viewID) }
        }
    }

    /// Dense words sit a normal space apart.
    private var isTight: Bool { layout.isDense || !showsLineHeader }
    private var wordSpacing: CGFloat { isTight ? 2 : TranscriptQAWordCursor.wordSpacing }

    private func wordColor(painted: Bool) -> Color {
        if painted { return .primary }
        switch layout {
        case .standard: return showsLineHeader ? .secondary : .primary
        case .names: return .primary.opacity(0.8)
        case .colors: return line.speaker == nil ? .secondary : speakerColor
        }
    }

    /// What paints a word: the selection, or the tightest saved pick holding it.
    private enum Mark: Equatable {
        case selection
        case other(Int, dimmed: Bool)
    }

    private func mark(_ word: TranscriptQATrim.Word) -> Mark? {
        if isSelected(word) { return .selection }
        // Nested picks: the tightest range owns the word.
        return otherRanges.filter { TranscriptQATrim.contains(word, in: $0.range) }
            .min { ($0.range.upperBound - $0.range.lowerBound) < ($1.range.upperBound - $1.range.lowerBound) }
            .map { .other($0.paletteIndex, dimmed: $0.dimmed) }
    }

    /// The tightest underline holding a word.
    private func underline(_ word: TranscriptQATrim.Word) -> TranscriptUnderline? {
        underlines.filter { TranscriptQATrim.contains(word, in: $0.range) }
            .min { ($0.range.upperBound - $0.range.lowerBound) < ($1.range.upperBound - $1.range.lowerBound) }
    }

    private func joins(_ marks: [Mark?], _ index: Int, _ neighbour: Int) -> Bool {
        guard let mark = marks[index], marks.indices.contains(neighbour) else { return false }
        return marks[neighbour] == mark
    }

    /// A painted word's block reaches over the whole gap to a neighbour in the
    /// same mark (plus a point, so rounding on a 1x display leaves no seam)
    /// and only a little past a neighbour that is not.
    private func wordToken(_ word: TranscriptQATrim.Word, mark: Mark?, joinsPrevious: Bool, joinsNext: Bool) -> some View {
        let inside = mark == .selection
        let other: Int? = if case .other(let index, _) = mark { index } else { nil }
        let dimmed = if case .other(_, true) = mark { true } else { false }
        let reach = wordSpacing + 1
        let edge: CGFloat = 1
        // The spoken word is marked only while playing; a parked playhead would
        // otherwise sit yellow inside the selection being made. The weight never
        // changes: a bold word is wider and rewraps the line under Follow.
        let spoken = spokenWordID == word.id
        // Plain text, not a button: a button per word is a focus responder
        // per word, and with an accessibility client attached every focus
        // update walks them all (a 1-2 s stall per section switch). The
        // panel resolves clicks to words through their frames instead.
        return Text(word.text)
                .font(.callout)
                .foregroundStyle(spoken ? Color.black : wordColor(painted: inside || (other != nil && !dimmed)))
                .padding(.horizontal, isTight ? 1 : 2)
                .background {
                    if spoken {
                        RoundedRectangle(cornerRadius: 3).fill(Color.yellow)
                    } else if inside {
                        // Reach across the gaps to the neighbouring words and
                        // rows so the selection reads as one block, spaces
                        // included. The fill is opaque: translucent rectangles
                        // would show their overlaps as darker seams.
                        Rectangle().fill(TranscriptQAWordCursor.selectionColor)
                            .padding(.leading, joinsPrevious ? -reach : -edge)
                            .padding(.trailing, joinsNext ? -reach : -edge)
                            .padding(.vertical, -TranscriptQAWordCursor.rowSpacing - 1)
                    } else if let other {
                        // A saved pick's words sit on a block in the colour
                        // of its list row's bar.
                        Rectangle().fill(RangeReviewPalette.block(other, dimmed: dimmed))
                            .padding(.leading, joinsPrevious ? -reach : -edge)
                            .padding(.trailing, joinsNext ? -reach : -edge)
                            .padding(.vertical, -TranscriptQAWordCursor.rowSpacing - 1)
                    }
                }
                // A search match is outlined, so it shows on any block
                // (selection, saved pick) without changing the word's width.
                .overlay {
                    if matchedWordIDs.contains(word.id) {
                        let current = currentMatchWordIDs.contains(word.id)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.accentColor.opacity(current ? 0.30 : 0.12))
                            .strokeBorder(Color.accentColor.opacity(current ? 1 : 0.6), lineWidth: current ? 2 : 1)
                    }
                }
    }
}

/// Marks in the transcript's scroller track for every painted passage and
/// the selection, like an editor's overview ruler: each sits at the
/// passage's share of the words, so the eye finds the picks in a long
/// recording without scrolling. Not clickable; the scroller stays on top.
struct TranscriptOverviewMarks: View {
    let transcript: TranscriptQATrim.Transcript
    let range: ClosedRange<Double>
    let otherRanges: [RangeReviewMarkedRange]
    static let width: CGFloat = 6
    private static let minimumHeight: CGFloat = 3

    /// The share of the words (a proxy for the laid-out height) before the
    /// first word of the range and after its last; nil for a range without words.
    nonisolated static func span(of range: ClosedRange<Double>, words: [TranscriptQATrim.Word]) -> ClosedRange<CGFloat>? {
        guard range.upperBound > range.lowerBound, !words.isEmpty,
              let first = words.firstIndex(where: { TranscriptQATrim.contains($0, in: range) }),
              let last = words.lastIndex(where: { TranscriptQATrim.contains($0, in: range) }) else { return nil }
        let count = CGFloat(words.count)
        return (CGFloat(first) / count)...(CGFloat(last + 1) / count)
    }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            ZStack(alignment: .topLeading) {
                ForEach(otherRanges.indices, id: \.self) { index in
                    if let span = Self.span(of: otherRanges[index].range, words: transcript.words) {
                        mark(span, color: RangeReviewPalette.bar(otherRanges[index].paletteIndex), height: height)
                    }
                }
                if let span = Self.span(of: range, words: transcript.words) {
                    mark(span, color: Color.accentColor, height: height)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func mark(_ span: ClosedRange<CGFloat>, color: Color, height: CGFloat) -> some View {
        let top = span.lowerBound * height
        let size = max(Self.minimumHeight, (span.upperBound - span.lowerBound) * height)
        return RoundedRectangle(cornerRadius: 1.5).fill(color)
            .frame(width: Self.width, height: min(size, height - top))
            .offset(y: top)
    }
}

/// The word panel's lines grouped in cards, with what the host puts on them.
struct TranscriptCards {
    struct Section: Identifiable {
        var id: UUID
        /// Indexes into the transcript's lines.
        var lines: Range<Int>
        /// More than one person speaks in it.
        var namesTurns: Bool
    }
    var sections: [Section]
    /// Headers and notes only, no words.
    var folded = false
    /// Scrolled into view when it changes.
    var focus: UUID?
    var fill: (Int) -> Color
    var header: (Int) -> AnyView
    /// Under a card's words.
    var note: (Int) -> AnyView
    /// Told where each card is.
    var frames: TranscriptCardFrames?
    /// Under the last card, scrolling with them.
    var after: AnyView?

    struct Item {
        var id: TranscriptCardItemID
        /// The section's place.
        var index: Int
    }

    func items(lineCount: Int) -> [Item] {
        sections.enumerated().flatMap { index, section -> [Item] in
            let shown = folded || section.lines.upperBound > lineCount ? 0 : section.lines.count
            let parts = [.header] + (0..<shown).map(TranscriptCardItemID.Part.line) + [.foot]
            return parts.map { Item(id: TranscriptCardItemID(section: section.id, part: $0), index: index) }
        }
    }

    func itemID(ofLine line: Int) -> TranscriptCardItemID? {
        guard !folded, let section = sections.first(where: { $0.lines.contains(line) }) else { return nil }
        return TranscriptCardItemID(section: section.id, part: .line(line - section.lines.lowerBound))
    }
}

/// Where the cards are in the panel's viewport. Not observed: it changes
/// with every scrolled point, and is read only when a drag begins. A card
/// scrolled away keeps the place it left by, just outside.
final class TranscriptCardFrames {
    var tops: [UUID: CGFloat] = [:]
    var bottoms: [UUID: CGFloat] = [:]
}

/// A part of a card, as the list knows it and as a scroll target.
nonisolated struct TranscriptCardItemID: Hashable, Sendable {
    enum Part: Hashable, Sendable { case header, line(Int), foot }
    var section: UUID
    var part: Part
}

/// A transcript line as a scroll target. Its own type, because a line's ID
/// is a small integer and so are the IDs of the words and passage badges
/// around it: `scrollTo(3)` could land on any of them.
nonisolated struct TranscriptLineScrollID: Hashable, Sendable {
    var line: Int
}

extension PodcastHighlightTrim.Line {
    nonisolated var scrollID: TranscriptLineScrollID { .init(line: id) }
}

/// Something placed over a run of words, drawn as a coloured underline with
/// an optional badge (Nano's "B1", "B2"…) on its first word.
struct TranscriptUnderline: Hashable {
    var range: ClosedRange<Double>
    var color: Color
    var label: String?
}
