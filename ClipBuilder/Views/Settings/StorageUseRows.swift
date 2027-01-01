import SwiftUI

/// Settings › General › Storage: what the working files take, with Clear
/// for the ones the app makes again by itself.
struct StorageUseRows: View {
    @Environment(AppStore.self) private var store
    @State private var use: StorageUse.Use?
    @State private var clearing = false
    @State private var asking: Set<StorageUse.Item> = []

    var body: some View {
        Group {
            ForEach(StorageUse.Item.allCases) { item in
                if let bytes = use?.bytes[item], bytes > 0 {
                    LabeledContent {
                        HStack(spacing: Theme.spaceS) {
                            amount(bytes)
                            Button("Clear…") { asking = [item] }
                        }
                    } label: {
                        Text(item.title)
                        Text(item.note)
                    }
                }
            }
            LabeledContent {
                HStack(spacing: Theme.spaceS) {
                    if let use { amount(use.paid) } else { ProgressView().controlSize(.small) }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(StorageUse.paidFolders.map {
                            SettingsStore.cacheDirectory.appendingPathComponent($0, isDirectory: true)
                        }.filter { FileManager.default.fileExists(atPath: $0.path) })
                    }
                    .disabled((use?.paid ?? 0) == 0)
                }
            } label: {
                Text("Voices and lip sync")
                Text("Paid for, so never cleared here.")
            }
            if let use, use.clearable > 0 {
                HStack {
                    Spacer()
                    if clearing { ProgressView().controlSize(.small) }
                    Button("Clear All (\(use.clearable.formatted(.byteCount(style: .file))))…") { asking = Set(StorageUse.Item.allCases) }
                }
            }
            if !store.runningWork.isEmpty { FormCaption("You can clear files when nothing is running.") }
        }
        .disabled(clearing || !store.runningWork.isEmpty)
        .task { use = await StorageUse.measured(in: SettingsStore.cacheDirectory) }
        .confirmationDialog(asking.count == 1 ? "Clear “\(asking.first?.title ?? "")”?" : "Clear everything the app can make again?",
                            isPresented: Binding(get: { !asking.isEmpty }, set: { if !$0 { asking = [] } }), titleVisibility: .visible) {
            Button("Clear", role: .destructive) { clear(asking) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your videos, reels, transcripts, paid voices and lip sync stay. \(asking.count == 1 ? asking.first?.note ?? "" : "Some pages and the next exports are slower once.")")
        }
    }

    private func amount(_ bytes: Int64) -> some View {
        Text(bytes.formatted(.byteCount(style: .file))).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
    }

    private func clear(_ items: Set<StorageUse.Item>) {
        // Work may have started while the question was open.
        guard store.runningWork.isEmpty else { return }
        clearing = true
        Task {
            await StorageUse.clear(items, in: SettingsStore.cacheDirectory)
            use = await StorageUse.measured(in: SettingsStore.cacheDirectory)
            clearing = false
        }
    }
}
