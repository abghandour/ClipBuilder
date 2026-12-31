import SwiftUI

/// Inline review of a Mini batch; long work uses the shared Wizard status and Stop.
struct MiniFootageCard: View {
    @Environment(AppStore.self) private var store
    let run: MiniWizardRun
    let pageHeight: CGFloat
    var strikeStatuses: [String: StrikeClipStatus] = [:]
    var strikeStatusFallback: String? = nil
    @State private var showFightStory = false
    /// The review area's height once the user has dragged its bottom edge;
    /// 0 means fit the page. Shared by Q&A, Transcript, Fight and Highlights.
    @AppStorage("mini.footageHeight") private var storedHeight = 0.0
    @State private var resizeStart: CGFloat?
    /// The Q&A exchange selected in the review (the reel's Select sets it).
    @State private var qaSelection: Int64?

    static let minimumHeight: CGFloat = 320

    private var automaticHeight: CGFloat { max(560, pageHeight - 220) }
    private var reviewHeight: CGFloat {
        storedHeight > 0 ? max(Self.minimumHeight, CGFloat(storedHeight)) : automaticHeight
    }

    var body: some View {
        // Every review lists its own count in the list header; the summary
        // stays on the collapsed card.
        if run.footageKind == .qa {
            qaReview
        } else if run.footageKind == .transcript {
            resizable(MiniTranscriptPickView(run: run))
        } else if run.footageKind == .fightMetrics {
            fightStoryRow
            resizable(MiniFightPickView(run: run, strikeStatuses: strikeStatuses, strikeStatusFallback: strikeStatusFallback))
        } else {
            resizable(MiniHighlightReviewView(run: run))
        }
    }

    /// Fight story: this fight's picks between an interview claim and a
    /// result card, built into one Builder timeline.
    private var fightStoryRow: some View {
        HStack(spacing: Theme.spaceS) {
            momentsControls
            Spacer()
            Button {
                showFightStory = true
            } label: {
                Label("Fight Story…", systemImage: "text.book.closed").lineLimit(1).fixedSize()
            }
            .disabled(store.isWizardRunning || store.isBuildingFightStory(fightVideoID: run.video.id))
            .help("Build one timeline from an interview claim, these fight picks and a result card")
        }
        .sheet(isPresented: $showFightStory) { FightStorySheet(fightVideo: run.video) }
    }

    /// Fight Moments: find the highlight moments (a background job), and
    /// add every moment as a pick in rank order.
    @ViewBuilder
    private var momentsControls: some View {
        let videoID = run.video.id
        let moments = store.fightMoments[videoID] ?? []
        let finding = store.isFindingFightMoments(videoID: videoID)
        let stale = store.fightMomentsAreStale(videoID: videoID)
        Button {
            store.startFightMoments(video: run.video)
        } label: {
            Label(finding ? "Finding Moments…" : moments.isEmpty ? "Find Moments" : "Find Again", systemImage: "star.circle")
                .lineLimit(1).fixedSize()
        }
        .disabled(finding || store.isWizardRunning || (store.fightEvents[videoID] ?? []).isEmpty)
        .help(moments.isEmpty
              ? "Find the moments worth a highlight from the strikes in the frames, the crowd's roar and the commentators' reactions. Runs in the background."
              : "Look for the moments again, replacing these")
        if !moments.isEmpty {
            Button {
                addAllMoments(moments)
            } label: {
                Label("Add All Moments", systemImage: "star.square.on.square").lineLimit(1).fixedSize()
            }
            .disabled(store.isWizardRunning || allMomentsPicked(moments))
            .help("Add one pick per moment, best first")
        }
        if stale {
            Text("Found before the fight was scored again").font(.caption).foregroundStyle(.orange)
                .lineLimit(1).truncationMode(.tail)
                .help("The scored actions changed since these moments were found. Find Again to match them.")
        }
    }

    private func momentEventIDs(_ moment: FightMoment) -> [Int64] {
        let actions = run.fight?.actions ?? store.miniRuns[.fightMetrics]?.fight?.actions ?? []
        let fresh = moment.actionsKey == FightMoments.actionsKey(store.fightEvents[run.video.id] ?? [])
        return FightMoments.actionIDs(of: moment, in: actions, fresh: fresh)
    }

    private func pickedEventIDs() -> Set<Int64> {
        Set((store.miniRuns[.fightMetrics]?.fight?.picks ?? run.fight?.picks ?? []).flatMap(\.eventIDs))
    }

    private func allMomentsPicked(_ moments: [FightMoment]) -> Bool {
        let picked = pickedEventIDs()
        // A moment with no scored action left in its range cannot be added.
        return moments.allSatisfy { moment in momentEventIDs(moment).allSatisfy { picked.contains($0) } }
    }

    /// One pick per moment not already fully picked, in rank order.
    private func addAllMoments(_ moments: [FightMoment]) {
        let picked = pickedEventIDs()
        let fresh = moments.sorted { $0.rank < $1.rank }.compactMap { moment -> (range: ClosedRange<Double>, eventIDs: [Int64])? in
            let ids = momentEventIDs(moment)
            guard !ids.isEmpty, !ids.allSatisfy({ picked.contains($0) }) else { return nil }
            return (range: moment.range, eventIDs: ids)
        }
        if !fresh.isEmpty { store.addMiniFightPicks(fresh) }
    }

    /// The review at the remembered height with a grab bar under it; dragging
    /// the bar shows more or less of the transcript and the list.
    private func resizable<Content: View>(_ content: Content) -> some View {
        VStack(spacing: 0) {
            content
                .id(run.batchID)
                .frame(maxWidth: .infinity)
                .frame(height: reviewHeight)
                .disabled(store.isWizardRunning || store.isMiniUndoing)
            resizeHandle
        }
        // Keep 644 pt for the columns even in a 700 pt detail pane:
        // 700 - 2 * spaceXL - 2 * spaceL + 2 * spaceS.
        .padding(.horizontal, -Theme.spaceS)
    }

    private var resizeHandle: some View {
        Capsule().fill(.quaternary)
            .frame(width: 48, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 14)
            .contentShape(Rectangle())
            .pointerStyle(.rowResize)
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { value in
                    if resizeStart == nil { resizeStart = reviewHeight }
                    storedHeight = Double(max(Self.minimumHeight, (resizeStart ?? reviewHeight) + value.translation.height))
                }
                .onEnded { _ in resizeStart = nil })
            .onTapGesture(count: 2) { storedHeight = 0 }
            .help("Drag to show more or less footage. Double-click to fit the page.")
            .accessibilityElement()
            .accessibilityLabel("Footage area height")
            .accessibilityValue("\(Int(reviewHeight)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: storedHeight = Double(reviewHeight + 40)
                case .decrement: storedHeight = Double(max(Self.minimumHeight, reviewHeight - 40))
                @unknown default: break
                }
            }
    }

    @ViewBuilder
    private var qaReview: some View {
        if run.qa?.fromOlderTranscript == true {
            HStack(spacing: Theme.spaceS) {
                FormCaption("These exchanges were grouped from an earlier transcript, so they no longer match the lines shown. Group them again to refresh them.", tone: .warning)
                Button {
                    store.runMissingAnalysisSteps([.exchanges], video: run.video)
                } label: {
                    Text("Run exchanges").lineLimit(1).fixedSize()
                }
                .disabled(store.isWizardRunning || store.isAnalyzing)
                .help("Group the question-and-answer exchanges again from the current transcript")
            }
        }
        if let qa = run.qa, !qa.sections.isEmpty {
            // The view sizes its own columns to the card; no sideways scrolling.
            let review = TranscriptQAView(video: run.video, sections: qa.sections, rows: qa.rows, labels: qa.labels,
                speakerSpans: qa.speakerSpans,
                kept: Binding(
                    get: { store.miniRuns[.qa]?.batchID == run.batchID ? store.miniRuns[.qa]?.qa?.kept ?? [] : [] },
                    set: { kept in store.setMiniQAKept(kept, batchID: run.batchID) }),
                selection: $qaSelection,
                preferredTranslationLanguage: store.activeProfile.captionLanguages.first, playAll: true) { scene, start, end in
                        store.setMiniQASceneRange(scene, start: start, end: end)
                    }
            resizable(review)
                .onMiniReelReveal(.qa, contains: { id in qa.sections.contains { $0.id == id } }) { qaSelection = $0 }
        } else {
            let video = store.videos.first { $0.id == run.video.id } ?? run.video
            let conversation = video.type?.usesPodcastPass == true
            FormCaption(conversation ? "No Q&A found in this video"
                        : "No Q&A found in this video. Questions and answers are grouped for the types Podcast and Interview.")
            HStack(spacing: Theme.spaceS) {
                if !conversation { VideoTypePicker(video: video) }
                Button { store.runMissingAnalysisSteps([.exchanges], video: video) } label: {
                    Text("Run exchanges").lineLimit(1).fixedSize()
                }
                .disabled(!conversation || !video.isPresent)
                .help(!video.isPresent ? VideoRecord.notPresentReason
                      : conversation ? "Group the transcript into questions and answers" : "Choose Podcast or Interview first")
            }
            .disabled(store.isWizardRunning || store.isAnalyzing)
        }
    }
}

/// Undo and Redo for a Footage section's manual changes (picks, check
/// marks, order, trims); the history lasts while the app is open. Shown at
/// the right end of the Footage row.
struct MiniUndoButtons: View {
    @Environment(AppStore.self) private var store
    let kind: MiniWizardFlow.FootageKind

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            Button("Undo", systemImage: "arrow.uturn.backward") { store.undoMini(kind) }
                .disabled(!store.canUndoMini(kind))
                .help("Undo the last manual change in this section")
            Button("Redo", systemImage: "arrow.uturn.forward") { store.redoMini(kind) }
                .disabled(!store.canRedoMini(kind))
                .help("Redo the change that was undone")
        }
        .labelStyle(.iconOnly).controlSize(.small).fixedSize()
        .disabled(store.isWizardRunning || store.isMiniUndoing)
    }
}
