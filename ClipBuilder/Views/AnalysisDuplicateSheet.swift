import SwiftUI

struct AnalysisDuplicateSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let prompt: AnalysisDuplicatePrompt

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceL) {
            Text("This video already has an up-to-date analysis with the same settings")
                .font(.headline)
            Text(prompt.video.filename).foregroundStyle(.secondary)
            Text(prompt.missingPasses.isEmpty ? "All requested passes are complete."
                 : "Missing passes: " + prompt.missingPasses.map { $0 == "fightScore" ? "fight score" : $0 }.joined(separator: ", "))
            if prompt.noExchangesFound {
                Text("The exchanges pass ran but found no Q&A exchanges. Run anyway to group them again.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Button("Edit Plan…") {
                    // The plan sheet opens from the prompt's onDismiss, with
                    // any restored plan still in place for it. The request this
                    // prompt held is the plan restored: the run already used
                    // up the one-shot trim, required people and pasted notes.
                    // The sheet reads the trim and people back from it; the
                    // notes stay in it, and the capture keeps them unless
                    // new ones are pasted (`request.notes = plan.pastedNotes ?? request.notes`).
                    store.restoredAnalysisRequests[prompt.video.id] = prompt.request
                    store.analysisDuplicateOpensPlan = prompt.video
                    store.pendingAnalysisDuplicate = nil
                    dismiss()
                }
                .help("Change the instructions, steps or models before analyzing again")
                Spacer()
                Button("Run missing passes only") { run(.missingOnly) }
                    .disabled(prompt.missingPasses.isEmpty)
                Button("Run anyway") { run(.runAnyway) }.keyboardShortcut(.defaultAction)
            }
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
        .padding(Theme.spaceL)
        .frame(width: 620)
        .modalCloseButton { close() }
    }

    /// Closing without Edit Plan… is done with any plan restored from a batch.
    private func close() {
        store.restoredAnalysisRequests[prompt.video.id] = nil
        dismiss()
    }

    private func run(_ policy: AnalysisDuplicatePolicy) {
        store.restoredAnalysisRequests[prompt.video.id] = nil
        dismiss()
        store.pendingAnalysisDuplicate = nil
        store.analyze(videos: [prompt.video], capturedRequests: [prompt.video.id: prompt.request], duplicatePolicy: policy)
    }
}
