import SwiftUI

/// The Eye contact row under the analysis steps (gaze in code). Its receipt comes from the same
/// stored rows on every Mac, including a successful pass with no glances.
struct GazeAnalysisControl: View {
    let video: VideoRecord
    @Environment(AppStore.self) private var store
    @State private var awayShare: Double?
    @State private var loadError: String?
    @State private var explaining = false

    private var measuring: Bool {
        store.jobs.running.contains {
            $0.kind == .gaze && $0.subjectID == String(video.id) && $0.profileGeneration == store.profileGeneration
        }
    }

    private struct RefreshKey: Equatable {
        var videoID: Int64
        var generation: Int
        var completed: Int
        var syncing: Bool
        var attaching: Bool
    }

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if measuring { ProgressView().controlSize(.mini) }
                else if awayShare != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                else { Image(systemName: "circle").font(.system(size: 7)).foregroundStyle(.tertiary) }
            }
            .frame(width: 14)
            .accessibilityHidden(true)
            StepNameButton(title: "Eye contact", dimmed: awayShare == nil) { explaining = true }
                .frame(width: 98, alignment: .leading)
                .popover(isPresented: $explaining, arrowEdge: .leading) {
                    StepAboutPopover(title: "Eye contact", about: FileStepSummary.Kind.gazeAbout, status: status)
                }
            Text(status)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
                .help(status)
                .frame(maxWidth: .infinity, alignment: .leading)
            if awayShare == nil, !measuring {
                Button("Measure") { store.measureGaze(video: video) }
                    .controlSize(.small)
                    .lineLimit(1).fixedSize()
                    .disabled(!video.isLocal)
                    .help(!video.isLocal ? "This recording is not on this Mac, so its picture cannot be measured here"
                          : "Finds where the person looks away from their usual gaze, once for this recording. Progress and Stop appear in the status bar.")
            }
        }
        .frame(minHeight: 24)
        .task(id: RefreshKey(videoID: video.id, generation: store.profileGeneration,
                            completed: store.jobs.completionRevision(.gaze),
                            syncing: store.teamSync.syncing, attaching: store.teamSync.attaching)) {
            await refresh()
        }
    }

    private var status: String {
        if measuring { return "Measuring…" }
        if let awayShare { return "Looks away \(Int((awayShare * 100).rounded()))%" }
        return loadError ?? "Optional"
    }

    private func refresh() async {
        awayShare = nil
        loadError = nil
        guard let database = store.database else { return }
        do {
            let share = try await database.gazeAwayShare(videoID: video.id)
            guard !Task.isCancelled else { return }
            awayShare = share
        } catch {
            guard !Task.isCancelled else { return }
            loadError = "Status unavailable"
            ErrorLog.record("Eye contact status", error.localizedDescription)
        }
    }
}
