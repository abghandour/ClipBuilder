import AVFoundation
import SwiftUI

/// Review of a technique analysis: every moment the model found, with its
/// drawing, overlay text and spoken script, all editable. The analysis is
/// a saved row shared with the team, and edits here are kept in it; "Add to
/// Video" turns the checked moments into ordinary drawings, shared too.
struct TechniqueReviewSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The job this review came from; nil when a saved analysis was opened.
    var jobID: UUID? = nil
    let generation: Int
    let review: TechniqueReview

    private struct Entry: Identifiable {
        var item: TechniqueReview.Item
        var keep: Bool
        /// A drawing already saved at this moment, which adding would replace.
        var replaces: TelestrationRecord?
        var id: Int { item.id }
    }

    private struct EditRequest: Identifiable {
        let id: Int
    }

    @State private var entries: [Entry] = []
    @State private var selection: Int?
    @State private var frame: CGImage?
    @State private var editing: EditRequest?
    /// Set by Play; the clip's clock (`playStart`) starts once the player is in place.
    @State private var playToken: UUID?
    @State private var playStart: Date?
    @State private var player: AVPlayer?
    @AppStorage("techniqueAddClips") private var addClips = true
    @State private var saving = false
    @State private var failure: String?
    /// The items as last written to the saved analysis.
    @State private var stored: [TechniqueReview.Item] = []
    @State private var edits = 0
    @State private var confirmingDelete = false

    private var selectedIndex: Int? { entries.firstIndex { $0.id == selection } }
    private var kept: [Entry] { entries.filter { $0.keep && !$0.item.isTextOnly } }
    private var stale: Bool { generation != store.profileGeneration }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                list.frame(width: 360)
                Divider()
                if let index = selectedIndex {
                    detail(index)
                } else {
                    Text("Select a moment").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(width: 1100, height: 740)
        .modalCloseButton { close() }
        .interactiveDismissDisabled(saving)
        .task { await load() }
        .onDisappear { player?.pause() }
        .onChange(of: entries.map(\.item)) { _, items in
            if review.recordID != nil, items != stored { edits += 1 }
        }
        // Typing settles before the row is written and queued for the team.
        .task(id: edits) {
            guard edits > 0 else { return }
            try? await Task.sleep(for: .seconds(0.8))
            if !Task.isCancelled { await persist() }
        }
        .confirmationDialog("Delete this analysis?", isPresented: $confirmingDelete) {
            Button("Delete Analysis", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It is removed for everyone on the team. Drawings already added to the video stay.")
        }
        .sheet(item: $editing) { request in editor(request) }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            HStack(spacing: Theme.spaceM) {
                Text("Technique Analysis").font(.headline)
                Text(review.video.filename).foregroundStyle(.secondary).truncationMode(.middle)
                if let provenance = review.provenance {
                    AIInfoButton(provenance: provenance, style: .model, role: "Commentary by")
                }
                Spacer(minLength: Theme.spaceM)
                if review.recordID != nil {
                    Button("Delete Analysis", role: .destructive) { confirmingDelete = true }
                        .fixedSize()
                        .disabled(saving)
                        .help("Remove this saved analysis, for the team as well. Closing keeps it.")
                } else {
                    Button("Discard All", role: .destructive) {
                        if let jobID { store.jobs.markReviewed(jobID) }
                        dismiss()
                    }
                    .fixedSize()
                    .help("Close this analysis without adding anything")
                }
                Toggle("Add clips to Express", isOn: $addClips)
                    .toggleStyle(.checkbox).fixedSize()
                    .help("Also add each checked moment to this video's Express fight footage as a clip: the setup, the pause with the commentary, then what happened")
                Button("Add \(kept.count) to Video") { add() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .fixedSize()
                    .disabled(kept.isEmpty || saving || stale)
                    .help("Save the checked moments as drawings on this video, for the team as well. They pause any reel clip that covers them.")
            }
            .lineLimit(1)
            Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if review.smallModel {
                Text("A small model answered, so the commentary may be general and the drawings off the mark. Choose a stronger model in the Analyze Technique popover or in Settings, AI, and run it again.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Theme.spaceL)
        .padding(.top, Theme.spaceL)
        .padding(.bottom, Theme.spaceM)
        // Clear of the close button in the corner.
        .padding(.trailing, 28)
    }

    private var summary: String {
        var parts = ["\(entries.count) moment(s)", "\(review.depth.label.lowercased()) commentary"]
        if let range = review.range { parts.insert("\(range.lowerBound.timecode) to \(range.upperBound.timecode)", at: 0) }
        if review.recordID != nil { parts.append("saved and shared with the team") }
        if review.failedWindows > 0 { parts.append("\(review.failedWindows) of \(review.windows) part(s) could not be read") }
        return parts.joined(separator: " · ")
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach($entries) { $entry in
                    HStack(alignment: .top, spacing: Theme.spaceS) {
                        Toggle("Keep", isOn: $entry.keep)
                            .toggleStyle(.checkbox).labelsHidden()
                            .disabled(entry.item.isTextOnly)
                            .help(entry.item.isTextOnly ? "Draw at least one figure first" : "Add this moment to the video")
                        Button { select(entry.id) } label: { row(entry) }
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, Theme.spaceM)
                    .padding(.vertical, Theme.spaceS)
                    .background(entry.id == selection ? Color.accentColor.opacity(0.18) : .clear)
                    Divider()
                }
            }
        }
    }

    private func row(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: Theme.spaceS) {
                Text(entry.item.drawing.time.timecode).font(.caption.monospacedDigit().weight(.semibold))
                Text(entry.item.moment.fighterName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if entry.item.isTextOnly {
                    Text("No drawing").font(.caption).foregroundStyle(.orange)
                } else if entry.replaces != nil {
                    Text("Replaces yours").font(.caption).foregroundStyle(.orange)
                }
            }
            .lineLimit(1)
            Text(entry.item.moment.title).font(.callout.weight(.semibold)).lineLimit(1)
            let clip = clip(entry)
            Text("Clip \(clip.lowerBound.timecode) to \(clip.upperBound.timecode)")
                .font(.caption.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
            if let line = entry.item.drawing.caption?.line {
                Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .opacity(entry.keep ? 1 : 0.6)
    }

    // MARK: Detail

    private func detail(_ index: Int) -> some View {
        let entry = entries[index]
        let drawing = entry.item.drawing
        return ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                picture(drawing, plan: plan(entry))
                HStack(spacing: Theme.spaceS) {
                    Button(playToken == nil ? "Play Clip" : "Stop", systemImage: playToken == nil ? "play.fill" : "stop.fill") {
                        if playToken == nil { playToken = UUID() } else { stopPlayback() }
                    }
                    .disabled(drawing.figures.isEmpty)
                    .help("Play the clip as a viewer sees it: the setup, the pause with the drawing at the pace of its script, then what happened")
                    Button("Edit Drawing", systemImage: "pencil.tip") {
                        stopPlayback()
                        editing = EditRequest(id: entry.id)
                    }
                    .help("Move, redraw, reorder or delete the figures, or move the moment")
                    Button("Copy Script", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(TelestrationScript.transcript(of: drawing), forType: .string)
                    }
                    .disabled(!TelestrationScript.hasScript(drawing))
                    .help("Copy the spoken script of this moment")
                    Spacer(minLength: 0)
                    Text("Pause \(drawing.duration, format: .number.precision(.fractionLength(1))) s")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .help("How long the picture pauses: the figures, the time to say the script, and the fade")
                }
                .lineLimit(1).fixedSize(horizontal: false, vertical: true)
                clipControls(index)
                if entry.item.isTextOnly {
                    Text("No figure could be placed here. Use Edit Drawing to draw one, or leave this moment out.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if drawing.figures.count < entry.item.described {
                    Text("\(drawing.figures.count) of \(entry.item.described) described figure(s) placed; the model could not see the rest.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if entry.replaces != nil {
                    Text("You already have a drawing at this moment. Checking this one replaces it.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }

                section("Overlay text") {
                    TextField("Kicker", text: text(index, get: { $0.caption?.kicker }, set: { drawing, value in
                        drawing.caption = Self.caption(kicker: value, line: drawing.caption?.line)
                    }))
                    TextField("Line", text: text(index, get: { $0.caption?.line }, set: { drawing, value in
                        drawing.caption = Self.caption(kicker: drawing.caption?.kicker, line: value)
                    }))
                }
                section("Spoken script, in the order the figures are drawn") {
                    ForEach(Array(drawing.figures.enumerated()), id: \.offset) { position, figure in
                        HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                            let rgb = figure.color.components
                            Circle().fill(Color(red: Double(rgb.red), green: Double(rgb.green), blue: Double(rgb.blue)))
                                .frame(width: 9, height: 9)
                            Text("\(position + 1). \(figure.label)").font(.caption).lineLimit(1)
                                .frame(width: 96, alignment: .leading)
                            TextField("Said as this figure is drawn", text: text(index, get: { drawing in
                                drawing.figures.indices.contains(position) ? drawing.figures[position].say : nil
                            }, set: { drawing, value in
                                if drawing.figures.indices.contains(position) { drawing.figures[position].say = value }
                            }), axis: .vertical)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                        Text("Closing").font(.caption).lineLimit(1)
                            .frame(width: 113, alignment: .leading)
                        TextField("Said after the last figure (optional)",
                                  text: text(index, get: { $0.summary }, set: { $0.summary = $1 }), axis: .vertical)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(Theme.spaceL)
        }
        .frame(maxWidth: .infinity)
        .task(id: "\(entry.id)|\(drawing.time)") { await loadFrame(time: drawing.time) }
        .task(id: playToken) {
            guard playToken != nil else { return }
            await play(plan(entry))
        }
    }

    // MARK: Clip

    /// The clip around a moment, following the drawing if the user moved it.
    private func clip(_ entry: Entry) -> ClosedRange<Double> {
        let moment = entry.item.moment, duration = review.video.duration
        let original = moment.clip(duration: duration)
        let time = entry.item.drawing.time
        let start = max(0, time - (moment.time - original.lowerBound))
        let end = time + (original.upperBound - moment.time)
        return start...max(start, duration > 0 ? min(duration, end) : end)
    }

    private func plan(_ entry: Entry) -> TelestrationPlayback.Plan {
        TelestrationPlayback.clip(entry.item.drawing, range: clip(entry))
    }

    /// Runs the clip on the player: the setup, the pause (or slow motion)
    /// under the drawing, then the result. The picture on screen follows
    /// `playStart`, set once the player has reached the clip's start.
    private func play(_ plan: TelestrationPlayback.Plan) async {
        let player = self.player ?? AVPlayer(url: review.video.url)
        self.player = player
        func at(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
        func wait(_ seconds: Double) async -> Bool {
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            return !Task.isCancelled
        }
        await player.seek(to: at(plan.start), toleranceBefore: .zero, toleranceAfter: .zero)
        guard !Task.isCancelled else { return }
        playStart = Date()
        if plan.lead > 0 { player.rate = 1 }
        guard await wait(plan.lead) else { return }
        player.pause()
        await player.seek(to: at(plan.time), toleranceBefore: .zero, toleranceAfter: .zero)
        guard !Task.isCancelled else { return }
        if plan.rate > 0 { player.rate = Float(plan.rate) }
        guard await wait(plan.drawn) else { return }
        if plan.tail > 0 { player.rate = 1 }
        guard await wait(plan.tail + 0.2) else { return }
        stopPlayback()
    }

    private func stopPlayback() {
        playToken = nil
        playStart = nil
        player?.pause()
    }

    /// How much footage plays before the pause and after it.
    private func clipControls(_ index: Int) -> some View {
        let entry = entries[index]
        let range = clip(entry), time = entry.item.drawing.time
        let lead = Binding(get: { time - range.lowerBound }, set: { value in
            let moment = entries[index].item.moment
            entries[index].item.moment.clipStart = TechniqueAnalysis.setup(moment.time - value, before: moment.time)
        })
        let tail = Binding(get: { range.upperBound - time }, set: { value in
            let moment = entries[index].item.moment
            entries[index].item.moment.clipEnd = TechniqueAnalysis.result(moment.time + value, after: moment.time)
        })
        return HStack(spacing: Theme.spaceM) {
            Text("Clip").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Stepper(value: lead, in: TechniqueAnalysis.minimumLead...TechniqueAnalysis.maximumLead, step: 0.5) {
                Text("Setup \(lead.wrappedValue, format: .number.precision(.fractionLength(1))) s").monospacedDigit()
            }
            .help("Seconds of footage before the pause: the lead-up to the mistake")
            Stepper(value: tail, in: TechniqueAnalysis.minimumTail...TechniqueAnalysis.maximumTail, step: 0.5) {
                Text("After \(tail.wrappedValue, format: .number.precision(.fractionLength(1))) s").monospacedDigit()
            }
            .help("Seconds of footage after the pause: what the opponent did with it")
            Spacer(minLength: 0)
            Text("\(range.lowerBound.timecode) to \(range.upperBound.timecode), pause at \(time.timecode)")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .font(.callout)
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .disabled(playToken != nil)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    /// The frozen frame with the drawing: complete at rest, animated at the
    /// script's pace while playing, with the sentence being said under it.
    private func picture(_ drawing: Telestration, plan: TelestrationPlayback.Plan) -> some View {
        SwiftUI.TimelineView(.animation(paused: playStart == nil)) { timeline in
            let moment = playStart.map { plan.moment(at: timeline.date.timeIntervalSince($0)) }
            // Seconds into the pause; nil at rest and while the footage runs.
            let elapsed = moment?.drawing
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                ZStack(alignment: .bottom) {
                    if let frame {
                        Image(decorative: frame, scale: 1).resizable()
                    } else {
                        Rectangle().fill(.black)
                        ProgressView().controlSize(.small).frame(maxHeight: .infinity)
                    }
                    if playToken != nil, let player {
                        InlinePlayerLayerView(player: player, gravity: .resizeAspect).background(.black)
                    }
                    Canvas { context, size in
                        context.withCGContext { cg in
                            let rect = CGRect(origin: .zero, size: size)
                            if let moment {
                                TelestrationPainter.draw(TelestrationPlayback.state(of: drawing, at: moment),
                                                         in: cg, rect: rect, topLeftOrigin: true)
                            } else if playToken == nil {
                                TelestrationPainter.draw(drawing, in: cg, rect: rect, topLeftOrigin: true)
                            }
                        }
                    }
                    .allowsHitTesting(false)
                    if let caption = drawing.caption, playToken == nil || elapsed != nil {
                        VStack(spacing: 2) {
                            if let kicker = caption.kicker {
                                Text(kicker.uppercased()).font(.caption.weight(.heavy)).foregroundStyle(.yellow)
                            }
                            if let line = caption.line {
                                Text(line).font(.caption.weight(.semibold)).foregroundStyle(.white)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4))
                        .padding(.bottom, 10)
                    }
                }
                .aspectRatio(review.aspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 330)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("The paused frame with its drawing")
                Text(spoken(drawing, at: elapsed))
                    .font(.callout.italic()).foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
            }
        }
    }

    /// The sentence being said `elapsed` seconds into the pause.
    private func spoken(_ drawing: Telestration, at elapsed: Double?) -> String {
        guard let elapsed else { return "" }
        let cue = TelestrationScript.cues(of: drawing).last { $0.start <= elapsed }
        return cue.map { "“\($0.text)”" } ?? ""
    }

    // MARK: Editing

    private static func caption(kicker: String?, line: String?) -> Telestration.Caption? {
        let caption = Telestration.Caption(kicker: Telestration.spoken(kicker), line: Telestration.spoken(line))
        return caption.isEmpty ? nil : caption
    }

    /// A text field on the selected drawing. Every edit paces the drawing
    /// again, so the pause follows the script as it is typed.
    private func text(_ index: Int, get: @escaping (Telestration) -> String?,
                      set: @escaping (inout Telestration, String?) -> Void) -> Binding<String> {
        Binding(get: {
            entries.indices.contains(index) ? get(entries[index].item.drawing) ?? "" : ""
        }, set: { value in
            guard entries.indices.contains(index) else { return }
            var drawing = entries[index].item.drawing
            // Typing keeps its spaces; the stored text is trimmed on save.
            set(&drawing, value.isEmpty ? nil : value)
            entries[index].item.drawing = TelestrationScript.paced(drawing)
        })
    }

    private func editor(_ request: EditRequest) -> some View {
        let drawing = entries.first { $0.id == request.id }?.item.drawing ?? Telestration()
        let whole = 0...max(0, review.video.duration)
        return TelestratorSheet(videoURL: review.video.url, initialTime: drawing.time, duration: review.video.duration,
                                aspect: review.aspect, range: review.range ?? whole, clipRange: review.range,
                                existing: drawing) { edited in
            guard let index = entries.firstIndex(where: { $0.id == request.id }) else { return nil }
            var next = edited ?? drawing
            if edited == nil { next.figures = [] }
            entries[index].item.drawing = TelestrationScript.paced(next)
            if next.figures.isEmpty { entries[index].keep = false }
            return nil
        }
    }

    private func select(_ id: Int) {
        guard selection != id else { return }
        stopPlayback()
        frame = nil
        selection = id
    }

    private func load() async {
        var saved: [TelestrationRecord] = []
        if let database = store.database {
            saved = (try? await database.fetchTelestrations(videoID: review.video.id)) ?? []
        }
        entries = review.items.map { item in
            let existing = saved.first { abs($0.drawing.time - item.drawing.time) <= TechniqueReview.sameMoment }
            return Entry(item: item, keep: !item.isTextOnly && existing == nil, replaces: existing)
        }
        stored = review.items
        selection = entries.first?.id
    }

    /// Writes the edits to the saved analysis.
    private func persist() async {
        guard let id = review.recordID, !stale else { return }
        let items = entries.map(\.item)
        guard items != stored else { return }
        if let result = await store.updateTechniqueAnalysis(id: id, items: items) {
            failure = "Could not save your edits: \(result)"
        } else {
            stored = items
        }
    }

    /// A saved analysis needs no decision, so closing it clears the job.
    /// The last edits are written by the store, which outlives this sheet.
    private func close() {
        if let id = review.recordID {
            let items = entries.map(\.item)
            if !stale, !entries.isEmpty, items != stored {
                let store = store
                Task { _ = await store.updateTechniqueAnalysis(id: id, items: items) }
            }
            if let jobID { store.jobs.markReviewed(jobID) }
        }
        dismiss()
    }

    private func delete() {
        guard let id = review.recordID, !saving else { return }
        saving = true
        Task {
            let result = await store.deleteTechniqueAnalysis(id: id)
            saving = false
            if let result {
                failure = "Could not delete the analysis: \(result)"
            } else {
                if let jobID { store.jobs.markReviewed(jobID) }
                dismiss()
            }
        }
    }

    private func loadFrame(time: Double) async {
        let loaded = try? await TelestratorFrameLoader.load(url: review.video.url, time: time,
                                                            duration: review.video.duration, lockTime: true)
        guard !Task.isCancelled else { return }
        frame = loaded?.image
    }

    private func add() {
        guard !saving, !stale else { return }
        saving = true
        failure = nil
        let drawings = kept.map { entry -> (replacing: Int64?, drawing: Telestration) in
            var drawing = entry.item.drawing
            drawing.summary = Telestration.spoken(drawing.summary)
            for index in drawing.figures.indices { drawing.figures[index].say = Telestration.spoken(drawing.figures[index].say) }
            return (entry.replaces?.id, TelestrationScript.paced(drawing))
        }
        let clips = addClips ? kept.map { (range: clip($0), time: $0.item.drawing.time) } : []
        stopPlayback()
        Task {
            let result = await store.addTechniqueDrawings(drawings, videoID: review.video.id)
            if let result {
                saving = false
                failure = "Could not add the drawings: \(result)"
                return
            }
            let clipped = await store.addTechniqueClips(clips, videoID: review.video.id)
            saving = false
            if let clipped {
                failure = "The drawings were added, but not the clips: \(clipped)"
            } else {
                close()
            }
        }
    }
}
