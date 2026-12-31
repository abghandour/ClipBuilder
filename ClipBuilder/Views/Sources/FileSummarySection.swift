import SwiftUI

/// What the Sources inspector says about one file under Type and Language:
/// what it needs next, its people and transcript, then the analysis steps
/// behind one folded line. See docs/Sources-Column-Simpler-Plan.md.
struct FileSummarySection<People: View, Extra: View, Batches: View>: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let input: FileStepSummary.Inputs
    var onRunSteps: ([AnalysisSteps.Step]) -> Void
    var onAnalyze: () -> Void
    var onEditTranscript: () -> Void
    var onResearch: () -> Void
    var transcriptEditorOpen = false
    let hasPeople: Bool
    /// The people found, in the People row.
    @ViewBuilder var people: () -> People
    /// What a type adds between the transcript and the analysis (Fight Action).
    @ViewBuilder var extra: () -> Extra
    /// Opens the saved analyses.
    @ViewBuilder var batches: () -> Batches

    @AppStorage("sources.inspector.analysisOpen") private var analysisOpen = false
    @State private var redoing = false
    @State private var review: String?
    /// A teammate chose a transcript version this Mac does not have.
    @State private var transcriptPinMissing = false
    @State private var reviewVideoID: Int64?

    private var rows: [FileStepSummary.Row] { FileStepSummary.rows(input) }

    var body: some View {
        let rows = rows
        let transcript = rows.first { $0.kind == .transcript }
        let attention = FileAttention.of(rows, input: input, unfinished: unfinished)
        VStack(alignment: .leading, spacing: 0) {
            if let attention {
                message(attention, rows: rows)
                    .padding(.bottom, Theme.spaceXS)
            }
            if hasPeople {
                line("People") { people() }
                Divider()
            }
            let pinMissing = transcriptPinMissing && reviewVideoID == video.id
            if pinMissing || transcript?.state == .done || transcript?.state == .outdated {
                line("Transcript") {
                    HStack(spacing: Theme.spaceS) {
                        Text(pinMissing ? "The chosen version is not on this Mac yet"
                             : reviewVideoID == video.id ? review ?? "Ready" : "Ready")
                            .font(.caption)
                            .foregroundStyle(pinMissing ? Color.orange : .primary)
                            .lineLimit(2)
                            .help("Mark a language reviewed in the transcript editor. An AI rewrite clears it.")
                        Spacer(minLength: 0)
                        Button("Edit…", action: onEditTranscript)
                            .controlSize(.small)
                            .lineLimit(1).fixedSize()
                            .help("Read and correct the transcript, or switch to another version of it")
                    }
                }
                Divider()
            }
            extra()
            analysis(rows)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: video.id) { redoing = false }
        // A question about work that is no longer owed is not asked later.
        .onChange(of: attention?.action) { redoing = false }
        .onChange(of: store.profileGeneration) { reviewVideoID = nil }
        .task(id: reviewTaskID) { await loadReview() }
    }

    private func line<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Theme.spaceS) {
            Text(title)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).fixedSize()
                .frame(width: 64, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 36)
    }

    // MARK: What the file needs

    /// A stopped run waits to be resumed; a transcript-only file never does.
    private var unfinished: Bool {
        store.analysisCheckpoints[video.id] != nil && video.type?.transcriptOnly != true && !store.analyzingVideoIDs.contains(video.id)
    }

    private func detail(_ attention: FileAttention) -> String {
        // The row's reason covers every case; here there is room for this file's.
        attention.kind == .transcript && attention.action == .redo(.transcript)
            ? TranscriptionLanguageRules.unusableReason(transcriptLanguage: store.transcriptFacts[video.id]?.language, video: video)
            : attention.detail
    }

    private func message(_ attention: FileAttention, rows: [FileStepSummary.Row]) -> some View {
        let detail = detail(attention)
        let tint: Color = switch attention.tone {
        case .fix: .orange
        case .start: .accentColor
        case .working: .secondary
        }
        return HStack(spacing: Theme.spaceS) {
            Group {
                switch attention.tone {
                case .fix: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .start: Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
                case .working: ProgressView().controlSize(.small)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(attention.title)
                    .font(.caption.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let button = attention.button, let action = attention.action {
                actionButton(button, action: action, rows: rows)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, Theme.spaceS)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func actionButton(_ title: String, action: FileAttention.Action, rows: [FileStepSummary.Row]) -> some View {
        if action == .stopTranscribing {
            Button(title) { store.cancelTranscription(videoID: video.id) }
                .controlSize(.small)
                .lineLimit(1).fixedSize()
                .help("Stop transcribing this video")
        } else {
            let blocked: String? = !video.isPresent ? VideoRecord.notPresentReason
                : isBusy(action) ? "Another analysis is running. Stop it from the status bar, or wait for it to finish." : nil
            Button(title) {
                switch action {
                case .run(let steps): onRunSteps(steps)
                case .redo: redoing = true
                case .analyze: onAnalyze()
                case .stopTranscribing: break
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .lineLimit(1).fixedSize()
            .disabled(blocked != nil)
            .help(blocked ?? help(action))
            .popover(isPresented: Binding(get: { if case .redo = action { redoing } else { false } }, set: { redoing = $0 }),
                     arrowEdge: .leading) {
                if case .redo(let kind) = action, let row = rows.first(where: { $0.kind == kind }) {
                    StepRedoPopover(video: video, row: row) { redoing = false }
                }
            }
        }
    }

    /// Work this action would collide with is running, for this file or another.
    private func isBusy(_ action: FileAttention.Action) -> Bool {
        if store.isAnalyzing || store.analysisStepBatch != nil { return true }
        return switch action {
        case .run(let steps):
            // Names with scenes or exchanges run as a queued batch, behind any other file's work.
            steps.contains(.speakerNames) && steps.contains(where: \.needsBatch) && store.isMissingStepsBatchBusy || steps.contains { store.isStepBusy(FileStepSummary.Kind($0), video: video) }
        case .redo(let kind): store.isStepBusy(kind, video: video)
        case .analyze, .stopTranscribing: false
        }
    }

    private func help(_ action: FileAttention.Action) -> String {
        switch action {
        case .run(let steps): "Runs now, on the default models: " + steps.map(\.title).joined(separator: ", ")
        case .redo(let kind): "Runs \(kind.title) again. Choose what does it first."
        case .analyze: "Opens the analysis of this file"
        case .stopTranscribing: ""
        }
    }

    // MARK: Analysis

    private var runCount: Int { store.analysisRuns.count { $0.videoID == video.id } }

    private func analysis(_ rows: [FileStepSummary.Row]) -> some View {
        let headline = FileStepSummary.headline(rows)
        let owed = rows.count { $0.state != .optional }
        let active = store.activeLayer(videoID: video.id)
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { analysisOpen.toggle() }
            } label: {
                HStack(spacing: Theme.spaceXS) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(analysisOpen ? 90 : 0))
                        .frame(width: 14)
                    Text("Analysis").font(.caption).lineLimit(1).fixedSize()
                    Spacer(minLength: Theme.spaceS)
                    if headline.complete {
                        Image(systemName: "checkmark").font(.caption2.weight(.semibold)).foregroundStyle(.green)
                    }
                    Text(headline.complete ? (owed > 0 ? "All \(owed) done" : headline.short) : headline.short)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(analysisOpen ? "Hide the steps" : "\(headline.text). Show each step, to redo one or change what it uses")
            .accessibilityLabel("Analysis, \(headline.text)")
            .accessibilityValue(analysisOpen ? "Open" : "Closed")
            if analysisOpen {
                FileAnalysisSection(video: video, input: input, onRunSteps: onRunSteps, onAnalyze: onAnalyze,
                                    onEditTranscript: onEditTranscript, onResearch: onResearch,
                                    stepsOnly: true, transcriptEditorOpen: transcriptEditorOpen) { EmptyView() }
                if GazeAnalysis.supports(video) { GazeAnalysisControl(video: video) }
            }
            // An older analysis chosen by hand is said without opening anything.
            if active.missingPin || active.isPinned || analysisOpen, runCount > 0 || active.missingPin {
                HStack(spacing: Theme.spaceS) {
                    Text(active.missingPin ? "The chosen analysis is not on this Mac yet"
                         : active.isPinned ? "Using an analysis you chose, 1 of \(runCount)"
                         : runCount == 1 ? "1 saved analysis" : "Using the newest of \(runCount) saved analyses")
                        .font(.caption)
                        .foregroundStyle(active.missingPin ? Color.orange : .secondary)
                        .lineLimit(1).truncationMode(.tail)
                        .help(active.run?.name ?? "")
                    Spacer(minLength: 0)
                    batches()
                }
                .padding(.leading, 20)
                .padding(.bottom, Theme.spaceS)
            }
        }
    }

    // MARK: Review

    private var reviewTaskID: String {
        "\(store.profileGeneration)|\(video.id)|\(store.transcriptReviewsVersion)|\(store.transcriptCountsVersion)|\(video.activeTranscriptionKey ?? "")|\(transcriptEditorOpen)|\(store.projectLanguages.dub.joined(separator: ","))"
    }

    private func loadReview() async {
        if reviewVideoID != video.id {
            reviewVideoID = video.id
            review = nil
            transcriptPinMissing = false
        }
        let id = video.id
        let resolution = try? await store.database?.activeTranscription(videoID: id)
        let states = await store.transcriptReviewState(videos: [id], languages: store.projectLanguages.dub)[id] ?? [:]
        guard !Task.isCancelled, id == video.id else { return }
        transcriptPinMissing = resolution?.missingPin ?? false
        review = states.values.contains { $0 != .missing } ? TranscriptReview.shortSummary(states) : nil
    }
}
