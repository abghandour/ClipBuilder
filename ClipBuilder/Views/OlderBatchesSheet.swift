import SwiftUI

/// Scenes' "Older Batches…" picker: any batches on this Mac, superseded ones
/// included, grouped by video, so their scenes can be browsed in the grid.
/// Managing batches (pin, rename, compare, delete) stays in Sources.
struct OlderBatchesSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The batches already picked by hand.
    let initial: Set<Int64>
    let onShow: (Set<Int64>) -> Void
    @State private var picked: Set<Int64> = []
    @State private var query = ""

    private var groups: [(id: Int64, video: String, runs: [AnalysisRun])] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let runs = store.localAnalysisRuns.filter { run in
            needle.isEmpty || run.name.localizedStandardContains(needle)
                || run.videoFilename.localizedStandardContains(needle)
        }
        let byVideo = Dictionary(grouping: runs, by: \.videoID)
        return store.videos.compactMap { video in
            byVideo[video.id].map { (video.id, video.filename, $0) }
        }
    }

    var body: some View {
        let active = store.activeRunIDs
        VStack(alignment: .leading, spacing: 0) {
            Text("Older Batches")
                .font(.headline)
                .padding([.horizontal, .top])
            Text("Pick the batches whose scenes the grid shows. Pin, rename, compare or delete batches in Sources.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal)
                .padding(.top, 4)
            TextField("Filter by batch or video name", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding()
            List(selection: $picked) {
                let groups = groups
                if groups.isEmpty {
                    Text(query.isEmpty ? "No batches on this Mac." : "No batches match \u{201C}\(query)\u{201D}")
                        .foregroundStyle(.secondary)
                        .selectionDisabled()
                }
                ForEach(groups, id: \.id) { group in
                    Section(group.video) {
                        ForEach(group.runs) { run in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(run.name).lineLimit(1).truncationMode(.middle).help(run.name)
                                    Text(run.createdAt ?? "Unknown date")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if active.contains(run.id) {
                                    Text("Active")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(run.sceneCount) scenes")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1).fixedSize()
                            }
                            .tag(run.id)
                        }
                    }
                }
            }
            .frame(minHeight: 260)
            HStack {
                Text(picked.isEmpty ? "Select one or more batches (⌘-click for several)" : "\(picked.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Show Scenes") {
                    onShow(picked)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty)
            }
            .lineLimit(1)
            .padding()
        }
        .frame(width: 480, height: 520)
        .modalCloseButton { dismiss() }
        .onAppear { picked = initial }
    }
}
