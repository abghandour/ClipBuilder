import AVKit
import SwiftUI

/// Nano's B-roll window (docs/Nano-BRoll-Redesign-Plan.md, mockup R4): the
/// project's footage on the left; on the right, what is picked plays at
/// once, with a filmstrip whose yellow ends trim where the footage starts
/// and stops. The words follow the footage: the B-roll lasts as long as
/// the trimmed part. Nothing long runs here.
struct NanoBRollSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let request: NanoBRollSheetRequest

    @State private var tab: NanoBRollLibrary.Tab = .marked
    @State private var query = ""
    @State private var shown: [NanoBRollLibrary.Item] = []
    @State private var picked: NanoBRollLibrary.Item?
    /// The B-roll being shaped; saved only by Add B-roll / Save.
    @State private var broll: NanoReelBRoll?
    @State private var footage = PodcastHighlightTrimPlayback()
    @State private var started = false

    private var nano: NanoModel { store.nano }
    private var library: NanoBRollLibrary { nano.brollLibrary }
    private var clips: [NanoClip] { nano.draft.clips }
    private var reelWords: [TranscriptQATrim.Word] { NanoReelTranscript.make(clips, source: nano.content.transcript).words }
    private var reelLength: Double { NanoReelClock.length(clips) }

    /// The B-roll this window opened on, if it edits one.
    private var existing: NanoReelBRoll? {
        switch request.kind {
        case .add: nil
        case .edit(let id), .changeScene(let id): NanoBRollRules.reel(clips).first { $0.id == id }
        }
    }

    /// The reel words it was opened over.
    private var range: ClosedRange<Double>? {
        switch request.kind {
        case .add(let range): range
        case .edit, .changeScene: existing?.range
        }
    }

    private var isNew: Bool { if case .add = request.kind { true } else { false } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if range == nil || clips.isEmpty {
                ContentUnavailableView("This B-roll is no longer in the reel", systemImage: "film",
                                       description: Text("Close this and select words of the reel."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    libraryPane.frame(width: 360)
                    Divider()
                    detailPane.frame(maxWidth: .infinity)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 900, idealWidth: 980, minHeight: 620, idealHeight: 680)
        .modalCloseButton { dismiss() }
        .task {
            guard !started else { return }
            started = true
            if nano.brollLibraryProjectID != store.activeProjectID || library.scenes.isEmpty && library.videos.isEmpty {
                await store.nanoLoadBRollLibrary()
            }
            open()
        }
        .task(id: SearchKey(tab: tab, query: query, count: library.scenes.count + library.videos.count)) {
            let result = await NanoBRollLibrary.search(library.items(tab), query: query)
            guard !Task.isCancelled else { return }
            shown = result
        }
        .onDisappear {
            footage.tearDown()
            store.nanoStopReelPlay()
        }
    }

    private struct SearchKey: Equatable { var tab: NanoBRollLibrary.Tab; var query: String; var count: Int }

    // MARK: Header and footer

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            Text(isNew ? "Add B-roll" : "Edit B-roll").font(.headline)
            if let range {
                Text("“\(MiniWizardTranscriptRules.text(for: range, words: reelWords))” · \(where_(range))")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.spaceL).padding(.vertical, Theme.spaceM)
    }

    /// "passages 2–3" or "passage 1".
    private func where_(_ range: ClosedRange<Double>) -> String {
        let pieces = NanoReelClock.pieces(range, in: clips)
        guard let first = pieces.first?.index, let last = pieces.last?.index else { return "" }
        return first == last ? "passage \(first + 1)" : "passages \(first + 1)–\(last + 1)"
    }

    private var footer: some View {
        HStack(spacing: Theme.spaceS) {
            Text(picked == nil ? "Pick footage on the left; it plays on the right as soon as you pick."
                 : "B-roll covers the whole picture. The speech, captions, title and logo stay.")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: Theme.spaceS)
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).lineLimit(1).fixedSize()
            Button(isNew ? "Add B-roll" : "Save") { save() }
                .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                .disabled(broll == nil).lineLimit(1).fixedSize()
                .help(isNew ? "Add this B-roll to the reel (⌘↩)" : "Save the changes (⌘↩)")
        }
        .padding(.horizontal, Theme.spaceL).padding(.vertical, Theme.spaceM)
    }

    // MARK: Library

    private var libraryPane: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Picker("Footage", selection: $tab) {
                ForEach(NanoBRollLibrary.Tab.allCases) { tab in
                    Text("\(tab.rawValue) \(library.items(tab).count)").lineLimit(1).tag(tab)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            TextField("Search names, tags, people, file names", text: $query)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Search footage")
            ScrollView {
                if shown.isEmpty {
                    emptyState.frame(maxWidth: .infinity).padding(.top, 40)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: Theme.spaceS)],
                              spacing: Theme.spaceS) {
                        ForEach(shown) { item in card(item) }
                    }
                    .padding(2)
                }
            }
        }
        .padding(Theme.spaceM)
    }

    @ViewBuilder
    private var emptyState: some View {
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if tab == .marked {
            ContentUnavailableView {
                Label("No B-roll marked in this project yet", systemImage: "film")
            } description: {
                Text("Mark scenes as B-roll in Scenes, or pick from all scenes here.")
            } actions: {
                Button("Show All Scenes") { tab = .scenes }.buttonStyle(.borderedProminent)
                Button("Open Scenes") { dismiss(); store.requestedSection = .scenes }
            }
        } else {
            ContentUnavailableView(tab == .scenes ? "No analyzed scenes in this project" : "No videos in this project",
                                   systemImage: "film")
        }
    }

    private func card(_ item: NanoBRollLibrary.Item) -> some View {
        let on = picked?.id == item.id
        let used = NanoBRollRules.numbered(clips).filter {
            $0.broll.id != existing?.id && library.item(for: $0.broll)?.id == item.id
        }
        return Button {
            pick(item)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                ZStack(alignment: .bottomTrailing) {
                    if let url = item.url {
                        VideoThumbnail(url: url, time: item.origin + min(1, item.length / 2), cornerRadius: Theme.mediaRadius)
                            .aspectRatio(16 / 9, contentMode: .fit)
                    }
                    Text(item.length.timecode).font(.caption2.monospacedDigit().weight(.bold))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(.white).padding(4)
                }
                .overlay(alignment: .topLeading) {
                    if let first = used.first { NanoBRollBadge(number: first.number).padding(4) }
                }
                Text(item.name).font(.caption.weight(.semibold)).lineLimit(1)
                Text(item.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(Theme.spaceXS)
            .background(on ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.name)" + (used.isEmpty ? "" : ", used as B-roll \(used[0].number)"))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Detail

    @ViewBuilder
    private var detailPane: some View {
        if let broll, let picked {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceM) {
                    HStack(alignment: .top, spacing: Theme.spaceM) {
                        VStack(alignment: .leading, spacing: Theme.spaceS) {
                            PlayerView(player: footage.player, controlsStyle: .none)
                                .aspectRatio(16 / 9, contentMode: .fit)
                                .background(.black, in: RoundedRectangle(cornerRadius: Theme.mediaRadius))
                                .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
                            HStack(spacing: Theme.spaceS) {
                                let playing = footage.isPlaying
                                Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") {
                                    togglePlay(broll, item: picked)
                                }
                                .lineLimit(1).fixedSize().disabled(footage.player == nil)
                                Text("With the speaker’s voice, as in the reel.")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(width: 300)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(picked.name).fontWeight(.semibold).lineLimit(2)
                            Text(picked.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Text("\(picked.length.timecode) of footage").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    trimSection(broll, item: picked)
                    coverage(broll)
                }
                .padding(Theme.spaceL)
            }
        } else {
            ContentUnavailableView("Pick footage", systemImage: "film",
                                   description: Text("It plays here, and you trim where it starts and stops."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func trimSection(_ broll: NanoReelBRoll, item: NanoBRollLibrary.Item) -> some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            SectionLabel("Footage")
            NanoFootageTrim(item: item, footageIn: broll.footageIn, footageOut: broll.footageOut,
                            onChange: { lower, upper in trim(lower, upper, item: item) },
                            onEnd: { reload(item: item) })
                .frame(height: 54)
            HStack(spacing: Theme.spaceS) {
                // Start slides the footage (the length stays); End and On the
                // reel change how long the B-roll covers the reel.
                readout("Start", broll.footageIn, help: "Where in the footage the B-roll starts. Its length stays.") {
                    retrim(item: item, lower: $0, upper: $0 + broll.length)
                }
                readout("End", broll.footageOut, help: "Where in the footage the B-roll stops") {
                    retrim(item: item, lower: broll.footageIn, upper: $0)
                }
                readout("On the reel", broll.length, help: "How long the B-roll covers the reel", stepper: true) {
                    retrim(item: item, lower: broll.footageIn, upper: broll.footageIn + $0)
                }
            }
            Text("Type a start, end or length, or drag the yellow ends on the filmstrip. Drag the middle to slide it. The words it covers follow the length.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A trim value you can type; On the reel also steps by half a second.
    private func readout(_ name: String, _ seconds: Double, help: String, stepper: Bool = false,
                         set: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption2.weight(.bold)).foregroundStyle(.secondary).textCase(.uppercase)
            HStack(spacing: Theme.spaceXS) {
                TextField(name, value: Binding(get: { (seconds * 10).rounded() / 10 }, set: set),
                          format: .number.precision(.fractionLength(1)))
                    .textFieldStyle(.plain)
                    .font(.body.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 44)
                    .accessibilityLabel("\(name), seconds")
                Text("s").font(.body.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if stepper {
                    Stepper(name, value: Binding(get: { seconds }, set: set), step: 0.5)
                        .labelsHidden().fixedSize()
                }
            }
        }
        .padding(.horizontal, Theme.spaceS).padding(.vertical, Theme.spaceXS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .help(help)
    }

    /// A typed trim: applied, then the footage player follows.
    private func retrim(item: NanoBRollLibrary.Item, lower: Double, upper: Double) {
        trim(lower, upper, item: item)
        reload(item: item)
    }

    /// The reel's words around the B-roll, the covered ones underlined in its
    /// colour, with a ✂ where one passage ends and the next begins.
    private func coverage(_ broll: NanoReelBRoll) -> some View {
        let words = reelWords
        let covered = NanoBRollRules.coveredRange(broll.range, words: words)
        let number = NanoBRollRules.numbered(clips).first { $0.broll.id == broll.id }?.number
            ?? NanoBRollRules.numbered(clips).filter { $0.broll.start < broll.start }.count + 1
        let color = NanoBRollPalette.color(number)
        let starts = NanoReelClock.starts(clips).dropFirst()
        let shown = words.filter { $0.end > broll.start - 4 && $0.start < broll.end + 4 }
        var text = AttributedString()
        for word in shown {
            if starts.contains(where: { abs($0 - word.start) < 0.001 }), word.id != shown.first?.id {
                var cut = AttributedString("✂ ")
                cut.foregroundColor = .secondary
                text += cut
            }
            var piece = AttributedString(word.text + " ")
            if TranscriptQATrim.contains(word, in: covered) {
                piece.swiftUI.underlineStyle = Text.LineStyle(pattern: .solid, color: color)
                piece.foregroundColor = .primary
            } else {
                piece.foregroundColor = .secondary
            }
            text += piece
        }
        let first = words.first { TranscriptQATrim.contains($0, in: covered) }?.text ?? ""
        let crosses = NanoReelClock.pieces(broll.range, in: clips).count > 1
        let stop = broll.end >= reelLength - 0.01 ? " It stops at the end of the reel." : ""
        return VStack(alignment: .leading, spacing: Theme.spaceXS) {
            SectionLabel("Covers on the reel")
            Text(text).font(.callout).lineSpacing(4)
                .padding(Theme.spaceS)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            Label("Starts on “\(first)”\(crosses ? " and runs across the cut" : "").\(stop) Trim the footage and the words it covers follow.",
                  systemImage: "clock")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Actions

    private func open() {
        if let existing {
            picked = library.item(for: existing)
            tab = picked.map { $0.videoID != nil ? .sources : ($0.isMarked ? .marked : .scenes) } ?? .marked
            if case .edit = request.kind, let picked {
                broll = existing
                load(existing, item: picked)
            } else {
                picked = nil
            }
        } else if library.items(.marked).isEmpty {
            tab = .scenes
        }
    }

    /// A card picked: the B-roll takes this footage (from its start) and
    /// plays it.
    private func pick(_ item: NanoBRollLibrary.Item) {
        guard let range else { return }
        // Other footage: the voice stops with the picture it went with.
        store.nanoStopReelPlay()
        picked = item
        let made: NanoReelBRoll?
        if let current = broll ?? existing {
            made = NanoBRollRules.replacing(current, sceneID: item.sceneID, videoID: item.videoID, footageLength: item.length)
        } else {
            made = NanoBRollRules.made(over: range, reelLength: reelLength, footageLength: item.length,
                                       sceneID: item.sceneID, videoID: item.videoID,
                                       reason: MiniWizardTranscriptRules.text(for: range, words: reelWords))
        }
        broll = made
        if let made { load(made, item: item) }
    }

    private func save() {
        guard let broll else { return }
        footage.pause()
        store.nanoStopReelPlay()
        store.nanoSetBRoll(broll)
        dismiss()
    }

    private func trim(_ lower: Double, _ upper: Double, item: NanoBRollLibrary.Item) {
        guard let current = broll else { return }
        footage.pause()
        store.nanoStopReelPlay()
        let next = NanoBRollRules.trimmed(current, footageIn: lower, footageOut: upper,
                                          footageLength: item.length, reelLength: reelLength)
        broll = next
        footage.seek(to: item.origin + next.footageIn)
    }

    private func footageRange(_ broll: NanoReelBRoll, item: NanoBRollLibrary.Item) -> ClosedRange<Double> {
        let start = item.origin + broll.footageIn
        return start...max(start, start + broll.length)
    }

    private func load(_ broll: NanoReelBRoll, item: NanoBRollLibrary.Item) {
        guard let url = item.url else { return }
        footage.load(url: url, range: footageRange(broll, item: item), autoplay: false, muted: true)
    }

    private func reload(item: NanoBRollLibrary.Item) {
        guard let broll else { return }
        let range = footageRange(broll, item: item)
        footage.setRange(range)
        footage.seek(to: range.lowerBound)
    }

    /// Footage and voice start and stop together.
    private func togglePlay(_ broll: NanoReelBRoll, item: NanoBRollLibrary.Item) {
        if footage.isPlaying {
            footage.pause()
            store.nanoStopReelPlay()
            return
        }
        // Only the selection: the range follows the latest trim, and the
        // player stops at its end even if the item's end time is ignored.
        let range = footageRange(broll, item: item)
        footage.setRange(range)
        footage.play(from: range.lowerBound, until: range.upperBound, alwaysStop: true)
        store.nanoPlayReel(broll.range)
    }
}

/// The footage as a filmstrip, the part that plays boxed in yellow: drag an
/// end to trim it, the middle to slide it.
private struct NanoFootageTrim: View {
    let item: NanoBRollLibrary.Item
    let footageIn: Double
    let footageOut: Double
    let onChange: (Double, Double) -> Void
    let onEnd: () -> Void

    private enum Grab { case start, end, middle }
    @State private var grab: (part: Grab, lower: Double, upper: Double, window: ClosedRange<Double>)?

    /// The stretch of footage the strip shows: a window around the part that
    /// plays (all of it when that is most of the footage), so a short B-roll
    /// in a long video can still be trimmed by hand. Held still while dragging.
    static func window(footageIn: Double, footageOut: Double, length: Double) -> ClosedRange<Double> {
        let length = max(0.1, length)
        // The part that plays fills about a quarter of the strip, never
        // less than 8 s shown: a 0.5 s B-roll is still wide enough to grab.
        let span = min(length, max(8, (footageOut - footageIn) * 4))
        guard span < length else { return 0...length }
        let middle = (footageIn + footageOut) / 2
        let start = min(max(0, middle - span / 2), length - span)
        return start...(start + span)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let length = max(0.1, item.length)
            let shown = grab?.window ?? Self.window(footageIn: footageIn, footageOut: footageOut, length: length)
            let span = max(0.1, shown.upperBound - shown.lowerBound)
            let x = { (seconds: Double) in CGFloat((seconds - shown.lowerBound) / span) * width }
            let lower = x(footageIn), upper = x(footageOut)
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { index in
                        if let url = item.url {
                            VideoThumbnail(url: url, time: item.origin + shown.lowerBound + span * (Double(index) + 0.5) / 8, cornerRadius: 0)
                                .frame(width: width / 8, height: geometry.size.height).clipped()
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                Rectangle().fill(.black.opacity(0.55)).frame(width: min(width, max(0, lower)))
                Rectangle().fill(.black.opacity(0.55)).frame(width: min(width, max(0, width - upper))).offset(x: max(0, upper))
                RoundedRectangle(cornerRadius: 4).strokeBorder(.yellow, lineWidth: 3)
                    .frame(width: max(6, upper - lower)).offset(x: lower)
                handle.offset(x: lower - 5)
                handle.offset(x: upper - 5)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let seconds = { (point: CGFloat) in Double(point / width) * span }
                    let state = grab ?? {
                        let at = value.startLocation.x
                        // Ends drawn on top of each other: the side the drag starts on picks.
                        let part: Grab = abs(at - lower) < 12 && (at <= upper || abs(at - upper) >= 12) ? .start
                            : abs(at - upper) < 12 ? .end : .middle
                        return (part, footageIn, footageOut, shown)
                    }()
                    grab = state
                    let delta = seconds(value.translation.width)
                    switch state.part {
                    case .start: onChange(state.lower + delta, state.upper)
                    case .end: onChange(state.lower, state.upper + delta)
                    case .middle:
                        let shift = min(max(delta, -state.lower), length - state.upper)
                        onChange(state.lower + shift, state.upper + shift)
                    }
                }
                .onEnded { _ in
                    grab = nil
                    onEnd()
                })
            .overlay(alignment: .bottom) {
                HStack {
                    Text(shown.lowerBound.timecode)
                    Spacer()
                    if span < length - 0.05 {
                        Text("Zoomed in: \(Int(span.rounded())) s of \(length.timecode)")
                    }
                    Spacer()
                    Text(shown.upperBound.timecode)
                }
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                .offset(y: 16)
            }
        }
        .padding(.bottom, 14)
        .accessibilityElement()
        .accessibilityLabel("Footage trim")
        .accessibilityValue(String(format: "%.1f to %.1f seconds", footageIn, footageOut))
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.1 : -0.1
            onChange(footageIn, footageOut + step)
            onEnd()
        }
    }

    private var handle: some View {
        RoundedRectangle(cornerRadius: 2).fill(.yellow).frame(width: 10)
            .overlay(Capsule().fill(.black.opacity(0.6)).frame(width: 2, height: 16))
    }
}
