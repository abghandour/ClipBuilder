import SwiftUI

/// The Analysis checklist of one file: a row per step with its state, its
/// result and its own action. Used by the Sources inspector and by File
/// Details. See docs/Sources-Inspector-Plan.md.
struct FileAnalysisSection<People: View>: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let input: FileStepSummary.Inputs
    /// Runs steps of this file, the type question included.
    var onRunSteps: ([AnalysisSteps.Step]) -> Void
    /// Opens the full analysis plan for this file.
    var onAnalyze: () -> Void
    var onEditTranscript: () -> Void
    var onResearch: () -> Void
    /// The headline beside the title; File Details shows it in its own header.
    var showsHeadline = true
    /// The transcript editor is open over this view: sets may be deleted in
    /// it, so the "Set n of m" label is read again when it closes.
    var transcriptEditorOpen = false
    /// The people found, drawn in the People row in place of the count.
    @ViewBuilder var people: () -> People

    @State private var redoing: FileStepSummary.Kind?
    /// The step whose explanation is open.
    @State private var explaining: FileStepSummary.Kind?
    @State private var transcriptLabel: String?
    @State private var transcriptBrand: AIProviderBrand?
    @State private var transcriptPinMissing = false
    /// The file the transcript label above belongs to.
    @State private var labelVideoID: Int64?
    /// "EN reviewed · ES not reviewed" for the active transcript set, and
    /// the file it was read for.
    @State private var reviewLine: String?
    @State private var reviewVideoID: Int64?

    private var rows: [FileStepSummary.Row] {
        var input = input
        // Only this file's label: on the first frame after a switch the state is still the last file's.
        input.transcriptLabel = labelVideoID == video.id ? transcriptLabel : nil
        return FileStepSummary.rows(input)
    }

    var body: some View {
        let rows = rows
        let headline = FileStepSummary.headline(rows)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Theme.spaceS) {
                Text("Analysis")
                    .font(.caption.weight(.medium))
                    .lineLimit(1).fixedSize()
                if showsHeadline {
                    Image(systemName: headline.complete ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(headline.complete ? Color.green : Color.orange)
                        .accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        Text(headline.text).lineLimit(1).fixedSize()
                        Text(headline.short).lineLimit(1).fixedSize()
                        // The narrowest pane: this one may truncate so the button stays in view.
                        Text(headline.short).lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(headline.text)
                }
                Spacer(minLength: 0)
                let started = rows.contains { $0.state == .done || $0.state == .outdated }
                Button(started ? "Redo All…" : "Analyze…", action: onAnalyze)
                    .controlSize(.small)
                    .lineLimit(1).fixedSize()
                    .disabled(store.isAnalyzing || !video.isPresent)
                    .help(!video.isPresent ? VideoRecord.notPresentReason
                          : store.isAnalyzing ? Self.busyReason
                          : "Open the analysis plan for this file: choose the steps and their models, then run them")
            }
            ForEach(rows) { row in
                rowView(row)
            }
            if transcriptPinMissing {
                Label("Pinned transcript set not on this Mac yet", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // A popover whose row left the redoable states has lost its anchor.
        // (The button under it is rebuilt whenever the row's state changes.)
        .onChange(of: rows.map { "\($0.kind.title)|\($0.state.label)" }) { old, new in
            if let redoing {
                let mine: (String) -> Bool = { $0.hasPrefix(redoing.title + "|") }
                if old.first(where: mine) != new.first(where: mine) { self.redoing = nil }
            }
            // An explanation whose row is gone would reopen when the row comes back.
            if let explaining, !new.contains(where: { $0.hasPrefix(explaining.title + "|") }) { self.explaining = nil }
        }
        // A popover opened for one file never carries over to the next.
        .onChange(of: video.id) {
            redoing = nil
            explaining = nil
        }
        // File ids repeat across profiles: the label read for one is not the other's.
        .onChange(of: store.profileGeneration) { labelVideoID = nil; reviewVideoID = nil }
        .task(id: reviewTaskID) { await loadReviewLine() }
        // Re-check when a transcription for this video finishes or the set changes.
        .task(id: "\(store.profileGeneration)|\(video.id)|\(store.transcribingVideoIDs.contains(video.id))|\(store.transcriptCountsVersion)|\(video.activeTranscriptionKey ?? "")|\(transcriptEditorOpen)") {
            // Another file's set must not show while this one's is read. In
            // this one task, so the reset can never land after the answer.
            if labelVideoID != video.id {
                labelVideoID = video.id
                transcriptLabel = nil
                transcriptBrand = nil
                transcriptPinMissing = false
            }
            guard let database = store.database else { return }
            let sets = (try? await database.transcriptionSets(videoID: video.id)) ?? []
            let resolution = try? await database.activeTranscription(videoID: video.id)
            guard !Task.isCancelled else { return }
            transcriptPinMissing = resolution?.missingPin ?? false
            if let index = Array(sets.reversed()).firstIndex(where: { $0.isActive }) {
                transcriptLabel = "Set \(index + 1) of \(sets.count) (\(resolution?.reason ?? "newest"))"
                transcriptBrand = sets.first(where: \.isActive).map(TranscriptSetSwitch.brand)
            } else {
                transcriptLabel = sets.isEmpty ? nil : "No local set"
                transcriptBrand = nil
            }
        }
    }

    /// The review sub-line of the transcript row, read off the main actor.
    private var reviewTaskID: String {
        "\(store.profileGeneration)|\(video.id)|\(store.transcriptReviewsVersion)|\(store.transcriptCountsVersion)|\(video.activeTranscriptionKey ?? "")|\(transcriptEditorOpen)|\(store.projectLanguages.dub.joined(separator: ","))"
    }

    private func loadReviewLine() async {
        if reviewVideoID != video.id {
            reviewVideoID = video.id
            reviewLine = nil
        }
        let id = video.id
        let states = await store.transcriptReviewState(videos: [id], languages: store.projectLanguages.dub)[id] ?? [:]
        guard !Task.isCancelled, id == video.id else { return }
        // No transcript yet: nothing to review.
        reviewLine = states.values.contains { $0 != .missing } ? TranscriptReview.summary(states) : nil
    }

    static var busyReason: String { "Another analysis is running. Stop it from the status bar, or wait for it to finish." }

    /// An outdated step's reason is a sentence: it gets its own wrapping
    /// line under the row instead of the few points left beside the buttons.
    private func rowView(_ row: FileStepSummary.Row) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                stateMark(row.state)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                // The name is the way in to what the step does: no extra
                // icon in a row that has no width to spare.
                Button {
                    explaining = row.kind
                } label: {
                    Text(row.title)
                        .font(.caption)
                        .foregroundStyle(row.state == .optional ? .secondary : .primary)
                        .lineLimit(1)
                        .underline(pattern: .dot, color: .secondary.opacity(0.6))
                }
                .buttonStyle(.borderlessHover)
                .frame(width: 80, alignment: .leading)
                .help("What \(row.title) does")
                .accessibilityLabel("About \(row.title)")
                .popover(isPresented: Binding(get: { explaining == row.kind },
                                              set: { if !$0, explaining == row.kind { explaining = nil } }),
                         arrowEdge: .leading) {
                    StepAboutPopover(row: row)
                }
                Group {
                    if row.state == .outdated {
                        Color.clear.frame(height: 1)
                    } else {
                        detail(row)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                accessory(row)
                action(row)
            }
            .frame(minHeight: 24)
            if row.state == .outdated {
                Text(row.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
                    .padding(.bottom, 3)
            }
            // Review state per language, in the outdated reason's style:
            // beside Edit… the inspector has no width for it.
            if row.kind == .transcript, row.state == .done || row.state == .outdated,
               reviewVideoID == video.id, let reviewLine {
                Text(reviewLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
                    .padding(.bottom, 3)
                    .help("Transcript review per language. Mark a language reviewed in the transcript editor (Edit…); an AI rewrite clears it.")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.title): \(row.state.label). \(row.detail)")
    }

    @ViewBuilder
    private func stateMark(_ state: FileStepSummary.State) -> some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .missing:
            Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        case .outdated:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .running:
            ProgressView().controlSize(.mini)
        case .optional:
            Image(systemName: "circle").font(.system(size: 7)).foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func detail(_ row: FileStepSummary.Row) -> some View {
        if row.kind == .people, row.state == .done, input.steps.peopleCount > 0 {
            people()
        } else {
            HStack(spacing: 4) {
                if row.kind == .transcript, row.state == .done, labelVideoID == video.id, let transcriptBrand {
                    ProviderLogo(brand: transcriptBrand, size: 10)
                        .help("Transcribed by \(transcriptBrand.label)")
                }
                Text(row.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(row.detail)
            }
        }
    }

    /// The step's own control, beside the redo.
    @ViewBuilder
    private func accessory(_ row: FileStepSummary.Row) -> some View {
        if row.state == .done || row.state == .outdated {
            switch row.kind {
            case .transcript:
                Button("Edit…", action: onEditTranscript)
                    .controlSize(.small)
                    .lineLimit(1).fixedSize()
                    .help("Choose the active transcript set or edit its text")
            case .fightResearch:
                Button("View", action: onResearch)
                    .controlSize(.small)
                    .lineLimit(1).fixedSize()
                    .help("Fan-reaction research is saved for this fight. Click to read and edit it")
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func action(_ row: FileStepSummary.Row) -> some View {
        let busy = store.isStepBusy(row.kind, video: video)
        // Research reads the web, not the video file.
        let present = video.isPresent || row.kind == .fightResearch
        let blocked = !present || busy
        let blockedReason: String? = !present ? VideoRecord.notPresentReason : busy ? Self.busyReason : nil
        switch row.state {
        case .done:
            Button("Redo \(row.title)…", systemImage: "arrow.clockwise") { redoing = row.kind }
                .labelStyle(.iconOnly)
                .controlSize(.small)
                .disabled(blocked)
                .help(blockedReason ?? "Redo \(row.title) for this file and choose what does it")
                .popover(isPresented: redoBinding(row.kind), arrowEdge: .trailing) { redoPopover(row) }
        case .outdated:
            // The same icon as a finished row: beside Edit… a worded button
            // does not fit the narrowest pane, and the reason is under the row.
            Button("Redo \(row.title)…", systemImage: "arrow.clockwise") { redoing = row.kind }
                .labelStyle(.iconOnly)
                .controlSize(.small)
                .disabled(blocked)
                .help(blockedReason ?? "Redo \(row.title) for this file and choose what does it")
                .popover(isPresented: redoBinding(row.kind), arrowEdge: .trailing) { redoPopover(row) }
        case .missing:
            Button("Run") { onRunSteps(FileStepSummary.stepsToRun(row, input: input)) }
                .controlSize(.small)
                .lineLimit(1).fixedSize()
                .disabled(blocked || store.isAnalyzing)
                .help(blockedReason ?? (store.isAnalyzing ? Self.busyReason : "Runs this step now, and the missing steps it needs first"))
        case .optional:
            switch row.kind {
            case .fightResearch:
                Button("Research…", action: onResearch)
                    .controlSize(.small)
                    .lineLimit(1).fixedSize()
                    .help("Identify this video's fight and crawl the web for fan reactions")
            default:
                Button("Transcribe") { onRunSteps([.transcript]) }
                    .controlSize(.small)
                    .lineLimit(1).fixedSize()
                    .disabled(blocked)
                    .help(blockedReason ?? "Transcribes this file now")
            }
        case .running:
            if row.kind == .transcript {
                Button("Stop", systemImage: "stop.circle") { store.cancelTranscription(videoID: video.id) }
                    .controlSize(.small)
                    .lineLimit(1).fixedSize()
                    .help("Stop transcribing this video")
            }
        }
    }

    private func redoBinding(_ kind: FileStepSummary.Kind) -> Binding<Bool> {
        Binding(get: { redoing == kind }, set: { if !$0, redoing == kind { redoing = nil } })
    }

    private func redoPopover(_ row: FileStepSummary.Row) -> some View {
        StepRedoPopover(video: video, row: row) { redoing = nil }
    }
}
