import SwiftUI

/// Under the fight action preview: who the tracker thinks each fighter is
/// at the selected action, and the fix when it is wrong. Fixes are saved
/// for the whole team (Team Sync) and hold for the rest of the track.
struct FighterTrackingRow: View {
    let video: VideoRecord
    let time: Double
    @Environment(AppStore.self) private var store
    @State private var status: AppStore.FighterTrackStatus?
    @State private var loading = false
    @State private var confirmingReset = false

    private var names: [String: String] {
        Dictionary((status?.roster ?? []).map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private var summary: String {
        if FighterPose.active != .fighterModel { return "Fighter tracking is off (Settings, AI, On-Device)." }
        if loading && (status == nil || status?.time != time) { return "Finding the fighters…" }
        guard let status else { return "The fighters could not be tracked here." }
        switch status.seen.count {
        case 0: return "No fighter is tracked at this moment."
        case 1: return "One fighter tracked: \(status.seen[0].key.flatMap { names[$0] } ?? "not identified")."
        default:
            let left = status.seen[0], right = status.seen[status.seen.count - 1]
            guard let leftKey = left.key, let rightKey = right.key, leftKey != rightKey else {
                return "Both fighters tracked, not identified. Use Who Is Who."
            }
            let fixed = left.fixed || right.fixed ? " (fixed)" : ""
            return "\(names[leftKey] ?? leftKey) on the left, \(names[rightKey] ?? rightKey) on the right\(fixed)."
        }
    }

    /// The two fighters at the moment, left and right, when both are seen
    /// and the roster has two.
    private var pair: (boxes: [CGRect], roster: [FighterTracks.Fighter])? {
        guard let status, status.seen.count >= 2, status.roster.count == 2 else { return nil }
        return ([status.seen[0].box, status.seen[status.seen.count - 1].box], status.roster)
    }

    var body: some View {
        // The status has its own line: beside three buttons in the
        // preview column it was cut down to a name.
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "figure.boxing").foregroundStyle(.secondary)
                Text(summary).font(.caption).lineLimit(1).truncationMode(.tail).help(summary)
            }
            // The buttons act on the boxes found at `time`: while another
            // moment is being read, the shown ones are the last moment's.
            HStack(spacing: 8) {
                buttons
            }
            .disabled(loading || status?.time != time)
        }
        .task(id: "\(video.id) \(time) \(store.fighterBindingRevision) \(store.settings.ai.bodyDetector ?? "")") {
            loading = true
            let found = await store.fighterTrackStatus(video: video, at: time)
            guard !Task.isCancelled else { return }
            status = found
            loading = false
        }
    }

    @ViewBuilder private var buttons: some View {
        if let pair {
            Menu("Who Is Who") {
                Button("\(pair.roster[0].name) Left, \(pair.roster[1].name) Right") {
                    assign(pair.boxes, [pair.roster[0].key, pair.roster[1].key])
                }
                Button("\(pair.roster[1].name) Left, \(pair.roster[0].name) Right") {
                    assign(pair.boxes, [pair.roster[1].key, pair.roster[0].key])
                }
            }
            .lineLimit(1).fixedSize()
            .help("Says who each fighter is at this moment. The fix is shared with your team.")
            if let left = status?.seen.first?.key, let right = status?.seen.last?.key, left != right {
                Button("Swap Fighters") { assign(pair.boxes, [right, left]) }
                    .lineLimit(1).fixedSize()
                    .help("The tracker has the fighters the wrong way round here.")
            }
        }
        if let fixes = status?.fixes, fixes > 0 {
            Button("Reset Fixes") { confirmingReset = true }
                .lineLimit(1).fixedSize()
                .confirmationDialog("Remove all \(fixes) fighter fix\(fixes == 1 ? "" : "es") for this video?",
                                    isPresented: $confirmingReset) {
                    Button("Remove Fixes", role: .destructive) {
                        Task { await store.resetFighterFixes(video: video) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("They are removed for everyone on your team.")
                }
        }
    }

    private func assign(_ boxes: [CGRect], _ keys: [String]) {
        guard let status, status.time == time, !loading else { return }
        Task { await store.setFighters(video: video, at: status.time, boxes: boxes, keys: keys) }
    }
}
