import SwiftUI

/// Asked before a step of a file runs again: what the redo replaces and
/// which model (or transcription engine) does it. The choice sticks for the
/// file. See docs/Sources-Inspector-Plan.md.
struct StepRedoPopover: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let row: FileStepSummary.Row
    let close: () -> Void

    @State private var tag = ""
    @State private var availableProviders = Set(AICatalog.providers.map(\.key))
    @State private var engines: [TranscriptionEngine] = []
    @State private var engineID = ""
    @State private var editedLines = 0
    @State private var ready = false
    /// Read once in the task: the check reads the keychain.
    @State private var hasScribeKey = true

    private var explanation: String {
        switch row.kind {
        case .people: "Watches the video again and rebuilds who appears where. Scenes and the transcript stay."
        case .scenes: "Tags the footage again, in a new analyze batch. Earlier batches stay until you delete them."
        case .exchanges: "Groups the transcript into exchanges again, in a new analyze batch, and works out again who is talking. The people already found are kept; redo People to change them. Earlier batches stay until you delete them."
        case .fightScore: "Scores the fight action in each scene again and replaces the current score."
        case .transcript: "Makes a new transcript set. The current set stays in the sets list and you can switch back to it."
        case .speakerNames: "Works out again who is talking in each line. This runs on this Mac; there is no model to choose."
        case .fightResearch: "Crawls the web again with the saved fight identity and rewrites the story."
        }
    }

    /// The model the last run of this step used, when the file records it.
    private var lastRun: String? {
        let current = store.videos.first { $0.id == video.id } ?? video
        let provenance: AIProvenance? = switch row.kind {
        case .people: current.peopleProvenance
        case .scenes: current.visualAnalysisProvenance
        case .transcript: current.transcriptionProvenance
        default: nil
        }
        return provenance?.shortLabel
    }

    private var engine: TranscriptionEngine? { engines.first { $0.id == engineID } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text("Redo \(row.title)")
                .font(.headline)
            Text(explanation)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch row.redo {
            case .model(let task):
                // People, scenes and fight action send frames; a text-only provider would be skipped without a word.
                ModelPicker(title: "Model", task: task, selection: $tag,
                            imageCapableOnly: row.kind != .fightResearch && row.kind != .exchanges,
                            availableProviders: availableProviders)
            case .engine:
                Picker("Engine", selection: $engineID) {
                    ForEach(engines) { Text($0.label).tag($0.id) }
                }
                .pickerStyle(.radioGroup)
                if let engine {
                    Text(engine.detail)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !hasScribeKey {
                    Text("ElevenLabs Scribe is listed here once a key is saved in Settings › AI.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if editedLines > 0 {
                    Label(ConfirmTranscriptLoss.message(count: editedLines), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .plain:
                EmptyView()
            }
            if row.redo != .plain {
                Text((lastRun.map { "Last run used \($0). " } ?? "")
                     + "This file keeps what you pick; other files stay on the default.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Redo") {
                    switch row.redo {
                    case .model: store.redoStep(row.kind, video: video, tag: tag)
                    case .engine: store.redoStep(row.kind, video: video, engine: engine)
                    case .plain: store.redoStep(row.kind, video: video)
                    }
                    close()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!ready || store.isStepBusy(row.kind, video: video) || !(video.isPresent || row.kind == .fightResearch)
                          || (row.redo == .engine && engine == nil))
            }
        }
        .padding()
        .frame(width: 380)
        // Keyed by file: the choice shown must be the one for the file it will run on.
        .task(id: video.id) {
            ready = false
            switch row.redo {
            case .model(let task):
                tag = await store.redoModelTag(row.kind, task: task, video: video)
                ready = true
                availableProviders = await ModelPicker.probeAvailability(ai: store.ai)
            case .engine:
                hasScribeKey = store.hasElevenLabsKey
                engines = store.transcriptionOptions(for: [video], force: true)
                engineID = store.redoEngine(video: video, options: engines)?.id ?? ""
                editedLines = await store.transcriptEditCount(videoID: video.id)
                ready = true
            case .plain:
                ready = true
            }
        }
    }
}
