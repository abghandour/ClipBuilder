import SwiftUI

/// Express Fight metrics: the picks on the left, the player with its trimmer
/// in the middle, the scored actions on the right. Select actions in the grid;
/// Add turns each unbroken run of them into one pick.
struct MiniFightPickView: View {
    @Environment(AppStore.self) private var store
    let run: MiniWizardRun
    var strikeStatuses: [String: StrikeClipStatus] = [:]
    var strikeStatusFallback: String? = nil
    /// Scored event ids chosen in the grid; the draft previews them.
    @State private var chosen: Set<Int64> = []
    /// A hand trim of the draft; nil = the chosen actions' own span.
    @State private var draftRange: ClosedRange<Double>?
    @State private var selectedOwner: Int64?
    /// Bumped by a double-click on an action: the player plays its stretch.
    @State private var playRequest = 0
    /// The action the last double-click asked to play, while it alone is selected.
    @State private var playTarget: Int64?

    /// Crowd loudness for the moments strip, per second.
    @State private var loudness: [Double] = []
    /// The moment last selected from its band or star.
    @State private var selectedMoment: Int64?
    /// A moment's own range for the draft, applied once its actions are chosen.
    @State private var pendingMomentRange: ClosedRange<Double>?
    /// A grid row to bring into view (a moment header).
    @State private var scrollRequest: String?
    @AppStorage("mini.fightMomentsOnly") private var momentsOnly = false

    /// The draft's owner ID can never collide with a stored pick.
    private static let draftOwnerID: Int64 = -1

    private var fight: MiniWizardFight? {
        store.miniRuns[.fightMetrics]?.batchID == run.batchID ? store.miniRuns[.fightMetrics]?.fight : run.fight
    }
    private var actions: [MiniWizardFightRules.Action] { fight?.actions ?? [] }
    private var picks: [FightPick] { fight?.picks ?? [] }
    private var names: [String: String] { fight?.names ?? [:] }
    private var limits: ClosedRange<Double> { 0...max(run.video.duration, ProposedCutTrim.minimumSpan) }
    /// This fight's moments in time order.
    private var moments: [FightMoment] { (store.fightMoments[run.video.id] ?? []).sorted { $0.start < $1.start } }

    /// The chosen actions in time order.
    private var chosenActions: [MiniWizardFightRules.Action] {
        actions.filter { chosen.contains($0.id) }
    }

    /// What the draft previews and "as one" adds: the stretch from the
    /// earliest chosen action to the latest, or the hand trim of it.
    private var draft: ClosedRange<Double> {
        if let draftRange { return draftRange }
        if let span = MiniWizardFightRules.span(of: chosenActions) { return span }
        let at = min(limits.upperBound, max(0, picks.last?.end ?? 0))
        return at...at
    }

    private var items: [RangeReviewItem] {
        let empty = draft.upperBound <= draft.lowerBound
        let draftCaption = empty ? "Select actions in the grid"
            : chosen.count > 1 ? "\(chosen.count) actions · \(RangeReviewItem.rangeCaption(draft))"
            : RangeReviewItem.rangeCaption(draft)
        let draftItem = RangeReviewItem(id: .init(ownerID: Self.draftOwnerID), title: "New pick",
            titleHelp: "Select one or more actions in the grid, adjust the stretch, then press Add.",
            keepLabel: "New pick",
            captions: [.init(text: draftCaption, monospaced: !empty)],
            video: run.video, range: draft, originalRange: draft, limits: limits, trimPolicy: .pick,
            isAvailable: run.video.isPresent, isDraft: true)
        let pickItems = picks.enumerated().map { index, pick in
            RangeReviewItem(id: .init(ownerID: pick.id),
                title: "\(index + 1). " + MiniWizardFightRules.title(for: pick, actions: actions, names: names, number: index + 1),
                titleHelp: MiniWizardFightRules.title(for: pick, actions: actions, names: names, number: index + 1, limit: 200),
                keepLabel: "Pick \(index + 1)",
                captions: [.init(text: RangeReviewItem.rangeCaption(pick.range), monospaced: true)],
                video: run.video, range: pick.range, originalRange: pick.originalRange, limits: limits,
                trimPolicy: .wizard, isAvailable: run.video.isPresent, titleLines: 2)
        }
        return [draftItem] + pickItems
    }

    var body: some View {
        if actions.isEmpty {
            noActions
        } else {
            RangeReviewView(items: items, rows: [], labels: [:],
                            strikeStatuses: Dictionary(picks.compactMap { pick in
                                let id = MiniReelRules.clipID(kind: .fightMetrics, itemID: pick.id)
                                return strikeStatuses[id].map { (pick.id, $0) }
                            }, uniquingKeysWith: { first, _ in first }),
                            strikeStatusFallback: strikeStatusFallback,
                            selection: $selectedOwner,
                            emptyTitle: "Pick an action",
                            emptyMessage: "Select actions in the grid, adjust the stretch, then press Add.",
                            resetTitle: "Reset to Added", autoplay: false,
                            listTitle: picks.isEmpty ? "Picks" : (picks.count == 1 ? "1 pick" : "\(picks.count) picks"),
                            onMove: { store.reorderMiniFightPicks($0) },
                            onDelete: { item in store.deleteMiniFightPick(item.id.ownerID) },
                            onDeleteAll: { store.deleteAllMiniFightPicks() },
                            playAll: true,
                            leadingPanel: AnyView(grid),
                            playRequest: playRequest,
                            playWanted: playTarget != nil,
                            emptyDraftHint: "Select one or more actions in the grid to preview them here.",
                            trimHint: "Drag the handles to adjust · I / O set the start / end at the playhead",
                            onSave: save) { item in
                if item.isDraft {
                    draftFooter(item)
                } else if let pick = picks.first(where: { $0.id == item.id.ownerID }) {
                    pickFooter(pick)
                }
            }
            .onChange(of: run.batchID) { _, _ in chosen = []; draftRange = nil }
            .onMiniReelReveal(.fightMetrics, contains: { id in picks.contains { $0.id == id } }) { selectedOwner = $0 }
            .task(id: run.video.id) { store.loadFightMoments(videoID: run.video.id) }
            .task(id: "\(run.video.id)|\(moments.isEmpty)") {
                // The strip's wave only matters once there are moments; ffmpeg caches it per file.
                guard !moments.isEmpty, run.video.isLocal, loudness.isEmpty else { return }
                loudness = await Analyzer.cachedLoudnessCurve(url: run.video.url)
            }
            .onChange(of: chosen) { _, _ in
                // A selection made by hand is no longer the moment's.
                if pendingMomentRange == nil { selectedMoment = nil }
                draftRange = pendingMomentRange
                pendingMomentRange = nil
                if !chosen.isEmpty { selectedOwner = Self.draftOwnerID }
                // Something else is selected now: a double-click still waiting to play was not for it.
                if let target = playTarget, chosen != [target] { playTarget = nil }
            }
        }
    }

    private var noActions: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            FormCaption("No fight actions were scored for this video. Run the fight scoring pass on the Analyze page, then come back.")
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Button { store.requestedSection = .analyze } label: {
                Text("Open Analyze").lineLimit(1).fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The chronological action grid: time, fighter, action. Plain rows in a
    /// scroll view with click, ⇧ and ⌘ selection; a SwiftUI Table here
    /// crashed in AppKit's coordinator when the card collapsed under it.
    private var grid: some View {
        let pickedIDs = Set(picks.flatMap(\.eventIDs))
        return VStack(alignment: .leading, spacing: 0) {
            if !moments.isEmpty { momentsStrip }
            if !(momentsOnly && !moments.isEmpty) {
                gridRow(time: "Time", fighter: "Fighter", action: "Action", header: true)
                    .padding(.leading, 20 + Theme.spaceXS)
                    .padding(.horizontal, Theme.spaceS)
                    .padding(.vertical, Theme.spaceXS)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(gridEntries) { entry in
                            switch entry.kind {
                            case .moment(let moment):
                                momentHeader(moment, pickedIDs: pickedIDs)
                                    .id(entry.id)
                            case .action(let action, let moment):
                                actionRow(action, moment: moment, pickedIDs: pickedIDs)
                                    .id(entry.id)
                            }
                        }
                    }
                }
                .onChange(of: chosenScrollTarget) { _, target in
                    if let target { proxy.scrollTo(GridEntry.actionID(target)) }
                }
                .onChange(of: scrollRequest) { _, target in
                    if let target { withAnimation { proxy.scrollTo(target, anchor: .top) } }
                    scrollRequest = nil
                }
            }
            HStack(spacing: Theme.spaceS) {
                FormCaption(chosen.isEmpty
                    ? "\(actions.count) scored actions. Double-click plays one; tick the circles to select several."
                    : "\(chosen.count) selected")
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Button { chosen = Set(actions.map(\.id).filter { !pickedIDs.contains($0) }) } label: {
                    Text("Select All New").lineLimit(1).fixedSize()
                }
                .controlSize(.small)
                .disabled(actions.allSatisfy { pickedIDs.contains($0.id) })
                .help("Select every action that is not in a pick yet")
                if !chosen.isEmpty {
                    Button { chosen = []; selectedMoment = nil } label: { Text("Clear").lineLimit(1).fixedSize() }
                        .controlSize(.small)
                        .help("Deselect every action")
                }
            }
            .padding(Theme.spaceS)
        }
    }

    /// The whole fight at a glance, with the moments count and the
    /// Moments only switch.
    private var momentsStrip: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceS) {
                Image(systemName: "star.fill").foregroundStyle(.yellow)
                Text(moments.count == 1 ? "1 moment" : "\(moments.count) moments")
                    .font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
                if moments.allSatisfy({ !$0.judged }) {
                    Text("Ranked from crowd and commentary only").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                        .help("No model could look at the stills, so the moments come from the crowd, the commentary and the scored actions alone")
                }
                Spacer(minLength: Theme.spaceS)
                Toggle(isOn: $momentsOnly) { Text("Moments only").lineLimit(1).fixedSize() }
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help("Show only the moments in the grid, not every scored action")
            }
            FightMomentStrip(duration: run.video.duration, loudness: loudness, actionTimes: actions.map(\.time),
                             moments: moments, selected: selectedMoment) { selectMoment($0) }
        }
        .padding(.horizontal, Theme.spaceS)
        .padding(.top, Theme.spaceXS)
        .padding(.bottom, Theme.spaceS)
    }

    /// One grid line: a moment's header, or an action (inside a moment's band or not).
    private struct GridEntry: Identifiable {
        enum Kind {
            case moment(FightMoment)
            case action(MiniWizardFightRules.Action, FightMoment?)
        }
        var kind: Kind
        var id: String {
            switch kind {
            case .moment(let moment): Self.momentID(moment.id)
            case .action(let action, _): Self.actionID(action.id)
            }
        }
        static func momentID(_ id: Int64) -> String { "m\(id)" }
        static func actionID(_ id: Int64) -> String { "a\(id)" }
    }

    /// Actions in time order, each moment's header before its first action
    /// and its actions banded under it. Moments only keeps the headers.
    private var gridEntries: [GridEntry] {
        let moments = moments
        var entries: [GridEntry] = []
        var shown: Set<Int64> = []
        for action in actions {
            for moment in moments where !shown.contains(moment.id) && action.time >= moment.start {
                entries.append(GridEntry(kind: .moment(moment)))
                shown.insert(moment.id)
            }
            guard !(momentsOnly && !moments.isEmpty) else { continue }
            let band = moments.first { action.time >= $0.start && action.time <= $0.end }
            entries.append(GridEntry(kind: .action(action, band)))
        }
        for moment in moments where !shown.contains(moment.id) { entries.append(GridEntry(kind: .moment(moment))) }
        return entries
    }

    private func momentActions(_ moment: FightMoment) -> [MiniWizardFightRules.Action] {
        let fresh = moment.actionsKey == FightMoments.actionsKey(store.fightEvents[run.video.id] ?? [])
        let ids = Set(FightMoments.actionIDs(of: moment, in: actions, fresh: fresh))
        return actions.filter { ids.contains($0.id) }
    }

    private func momentHeader(_ moment: FightMoment, pickedIDs: Set<Int64>) -> some View {
        let ids = momentActions(moment).map(\.id)
        return FightMomentHeader(moment: moment, picked: !ids.isEmpty && ids.allSatisfy { pickedIDs.contains($0) },
                                 canAdd: !ids.isEmpty,
                                 select: { selectMoment(moment) },
                                 add: { add([(range: moment.range, eventIDs: ids)]) })
            .background(Color.yellow.opacity(selectedMoment == moment.id ? 0.2 : 0.1))
            .overlay(alignment: .leading) { Rectangle().fill(Color.yellow.opacity(0.8)).frame(width: 3) }
            .padding(.top, Theme.spaceXS)
            .disabled(store.isWizardRunning)
    }

    /// Select every action of a moment, preview its own range, and bring its band into view.
    private func selectMoment(_ moment: FightMoment) {
        let ids = Set(momentActions(moment).map(\.id))
        selectedMoment = moment.id
        if ids == chosen {
            draftRange = moment.range
        } else {
            pendingMomentRange = moment.range
            chosen = ids
        }
        anchor = momentActions(moment).first?.id
        selectedOwner = Self.draftOwnerID
        scrollRequest = GridEntry.momentID(moment.id)
    }

    private func actionRow(_ action: MiniWizardFightRules.Action, moment: FightMoment?, pickedIDs: Set<Int64>) -> some View {
        let selected = chosen.contains(action.id)
        let picked = pickedIDs.contains(action.id)
        // No gap and no outer padding: every point of the row
        // belongs to the tick or to the row's own click.
        return HStack(spacing: 0) {
            // Ticking adds the row to the selection; a click on the row selects it alone.
            Button { toggle(action.id) } label: {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.white : Color.secondary)
                    .frame(width: 20, height: 20)
                    .padding(.leading, Theme.spaceS)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(selected ? "Take this action out of the selection" : "Add this action to the selection")
            .accessibilityLabel(selected ? "Deselect" : "Select")
            // The row's click and double-click stop short of the tick,
            // so two quick ticks never play the action.
            HStack(spacing: Theme.spaceXS) {
                gridRow(time: action.time.timecode,
                        fighter: names[action.fighterKey] ?? (action.fighterKey.isEmpty ? "—" : action.fighterKey),
                        action: action.label, header: false)
                if picked {
                    Image(systemName: "film")
                        .foregroundStyle(selected ? .white : .secondary)
                        .help("Already in a pick")
                        .accessibilityLabel("Already in a pick")
                }
            }
            .padding(.vertical, 5)
            .padding(.leading, Theme.spaceXS)
            .padding(.trailing, Theme.spaceS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { click(action.id) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { play(action.id) })
        }
        .foregroundStyle(selected ? Color.white : picked ? Color.secondary : Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color.accentColor : moment != nil ? Color.yellow.opacity(0.06) : Color.clear)
        .overlay(alignment: .leading) {
            if moment != nil { Rectangle().fill(Color.yellow.opacity(0.8)).frame(width: 3) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(moment.map { "In moment \($0.rank)" } ?? "")
    }

    /// Three aligned columns: a fixed time, a fighter column, the action taking the rest.
    private func gridRow(time: String, fighter: String, action: String, header: Bool) -> some View {
        HStack(spacing: Theme.spaceS) {
            Text(time).monospacedDigit().frame(width: 44, alignment: .leading)
            Text(fighter).lineLimit(1).truncationMode(.tail).frame(width: 96, alignment: .leading)
            Text(action).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(header ? .caption.weight(.semibold) : .body)
        .foregroundStyle(header ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
    }

    /// The last clicked row, for ⇧ ranges and keeping the row in view.
    @State private var anchor: Int64?
    private var chosenScrollTarget: Int64? { anchor.flatMap { chosen.contains($0) ? $0 : nil } }

    private func click(_ id: Int64) {
        let modifiers = NSEvent.modifierFlags
        let result = MiniWizardFightRules.select(id, in: actions.map(\.id), current: chosen, anchor: anchor,
                                                 command: modifiers.contains(.command), shift: modifiers.contains(.shift))
        chosen = result.selected
        anchor = result.anchor
    }

    /// A double-click: that action alone, played from its start. With ⇧ or ⌘
    /// held the two clicks were selection changes and nothing plays.
    private func play(_ id: Int64) {
        let modifiers = NSEvent.modifierFlags
        guard !modifiers.contains(.command), !modifiers.contains(.shift) else { return }
        if chosen != [id] { chosen = [id]; anchor = id }
        selectedOwner = Self.draftOwnerID
        playTarget = id
        playRequest += 1
    }

    private func toggle(_ id: Int64) {
        let result = MiniWizardFightRules.select(id, in: actions.map(\.id), current: chosen, anchor: anchor,
                                                 command: true, shift: false)
        chosen = result.selected
        anchor = result.anchor
    }

    private func save(_ item: RangeReviewItem, start: Double, end: Double) {
        if item.isDraft {
            draftRange = end > start ? start...end : nil
        } else {
            store.setMiniFightPickRange(item.id.ownerID, start: start, end: end)
        }
    }

    /// One action: Add Pick. Several: each as its own pick, or all as one
    /// stretch from the earliest to the latest (the trimmed draft).
    private func draftFooter(_ item: RangeReviewItem) -> some View {
        let selected = chosenActions
        let count = selected.count
        let blocked = count == 0 || store.isWizardRunning || !item.isAvailable
        return VStack(alignment: .leading, spacing: Theme.spaceS) {
            HStack(spacing: Theme.spaceS) {
                Button {
                    if count == 1 {
                        add([(range: draftRange ?? selected[0].range, eventIDs: [selected[0].id])])
                    } else {
                        add(selected.map { (range: $0.range, eventIDs: [$0.id]) })
                    }
                } label: {
                    Text(count > 1 ? "Add \(count) Separate Picks" : "Add Pick").lineLimit(1).fixedSize()
                }
                .buttonStyle(.borderedProminent)
                .disabled(blocked)
                .help(count > 1 ? "One pick per selected action, each with its own half-second run-up and follow-through"
                      : "Add the previewed stretch as a pick")
                if count > 1 {
                    Button {
                        add([(range: draft, eventIDs: selected.map(\.id))])
                    } label: {
                        Text("Add as One Pick").lineLimit(1).fixedSize()
                    }
                    .disabled(blocked)
                    .help("One pick from the earliest selected action to the latest, as previewed and trimmed")
                }
            }
            FormCaption(count == 0 ? "Select actions first."
                        : count == 1 ? "Adds the previewed stretch and clears the selection."
                        : "Separate picks can take a transition between them; one pick plays the whole stretch uncut.")
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func add(_ picks: [(range: ClosedRange<Double>, eventIDs: [Int64])]) {
        store.addMiniFightPicks(picks)
        chosen = []
        draftRange = nil
    }

    private func pickFooter(_ pick: FightPick) -> some View {
        Button(role: .destructive) {
            store.deleteMiniFightPick(pick.id)
        } label: {
            Text("Delete").lineLimit(1).fixedSize()
        }
        .disabled(store.isWizardRunning)
        .help("Remove this pick")
    }
}
