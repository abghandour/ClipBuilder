import SwiftUI

/// Fight research for one video, opened from the Analyze page's column:
/// confirm the guessed fight identity, run the crawl + summarize, then read
/// and EDIT the distilled story that the wizards will inject.
struct FightResearchSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let video: VideoRecord
    var reviewJobID: UUID? = nil
    /// Inside File Details: no title row, no window chrome, and nothing
    /// closes the host. The host asks before unsaved edits are left.
    var embedded = false
    /// Embedded: tells the host the story has unsaved edits.
    var unsaved: Binding<Bool> = .constant(false)
    /// Embedded: the host bumps this to have the edits saved, then hears `onSaved`.
    var saveRequest = 0
    var onSaved: () -> Void = {}

    // Identity (user-confirmable before crawling).
    @State private var fighters = ""
    @State private var event = ""
    @State private var fightDate = ""
    // Editable story fields, flattened from the summary JSON.
    @State private var sentiment = ""
    @State private var angle = ""
    @State private var arc = ""
    @State private var hookLine = ""
    @State private var overlayLinesText = ""       // one per line
    @State private var controversy = ""
    @State private var talkingPointsText = ""      // "moment | why fans care" per line
    @State private var sources: [String] = []
    @State private var researchedAt: Date?
    @State private var provenance: AIProvenance?

    private var running: Bool {
        store.fightResearchInFlight.contains(video.id)
            || store.jobs.running.contains { $0.kind == .fightResearch && $0.subjectID == String(video.id) }
    }
    /// Why the last run stopped, when it failed.
    private var failure: String? {
        guard !running, let job = store.jobs.latest(.fightResearch, subjectID: String(video.id)),
              case .failed(let message) = job.status else { return nil }
        return message
    }
    /// Embedded: research landed while the story had unsaved edits.
    @State private var newerAvailable = false
    private var progress: [String] {
        guard let job = store.jobs.latest(.fightResearch, subjectID: String(video.id)), job.status == .running,
              !job.statusLine.isEmpty else { return [] }
        return [job.statusLine]
    }
    @State private var errorMessage: String?
    @State private var loadedRecord = false
    @State private var didLoadInitialValues = false
    @State private var savedFingerprint = ""
    /// A save is being written; a second one waits for it.
    @State private var saving = false
    @State private var confirmDiscard = false

    private var hasResearch: Bool { loadedRecord }

    private var draftFingerprint: String {
        [fighters, event, fightDate, sentiment, angle, arc, hookLine,
         overlayLinesText, controversy, talkingPointsText]
            .joined(separator: "\u{1F}")
    }

    private var hasUnsavedChanges: Bool {
        hasResearch && didLoadInitialValues && draftFingerprint != savedFingerprint
    }

    var body: some View {
        VStack(spacing: 0) {
            if !embedded {
                HStack {
                    Label("Fight Research", systemImage: "text.magnifyingglass")
                        .font(.headline)
                    Spacer()
                    Text(video.filename)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(16)
                Divider()
            }

            Form {
                Section("Fight") {
                    TextField("Fighters", text: $fighters,
                              prompt: Text("Jan Blachowicz vs Carlos Ulberg"))
                    TextField("Event", text: $event, prompt: Text("UFC 330 — optional"))
                    TextField("Date", text: $fightDate, prompt: Text("March 2026 — optional"))
                    if !hasResearch {
                        Text("Guessed from the video's named people, extracted outcome, and filename — correct it before running. Fighters must be named in the People section for good guesses.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button {
                        run()
                    } label: {
                        if running {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Researching…")
                            }
                        } else {
                            Label(hasResearch ? "Refresh Research" : "Run Research",
                                  systemImage: "globe")
                        }
                    }
                    .disabled(running || fighters.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help("Crawl the sources configured in Settings → Profile → Fight Research Sources (plain web requests — Reddit's public API, site-scoped search), then summarize fan reactions with the Fight research model from Settings → AI")
                    if !progress.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(progress.suffix(6).enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let message = errorMessage ?? failure {
                        Label(message, systemImage: "xmark.octagon")
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    if newerAvailable {
                        HStack {
                            Label("New research has landed. Your edits are still here, unsaved.", systemImage: "arrow.down.circle")
                                .font(.caption)
                            Spacer(minLength: 0)
                            Button("Load New Research") {
                                if let record = store.fightResearch[video.id] { apply(record) }
                            }
                            .lineLimit(1).fixedSize()
                            .help("Replaces your unsaved edits with the new research")
                        }
                    }
                }

                if hasResearch {
                    Section("Story — editable, the wizards use exactly this") {
                        LabeledContent("Researched") {
                            HStack(spacing: 6) {
                                Text(researchedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—")
                                    .foregroundStyle(.secondary)
                                if let provenance {
                                    AIInfoButton(provenance: provenance, style: .full,
                                                    role: "Summarized by", size: 12)
                                }
                            }
                        }
                        if !sources.isEmpty {
                            LabeledContent("Sources fetched") {
                                Text(Set(sources).sorted().joined(separator: ", "))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                        editor("Fan sentiment", text: $sentiment, height: 44)
                        editor("Story angle", text: $angle, height: 44)
                        editor("Arc (setup → escalation → payoff)", text: $arc, height: 60)
                        TextField("Hook line (ALL CAPS)", text: $hookLine)
                        editor("Overlay lines — one per line", text: $overlayLinesText, height: 70)
                        editor("Talking points — one per line: moment | why fans care",
                               text: $talkingPointsText, height: 80)
                        editor("Controversy (empty = none)", text: $controversy, height: 44)
                    }
                }
            }
            .formStyle(.grouped)

            if embedded {
                if hasResearch {
                    HStack(spacing: Theme.spaceS) {
                        Text(hasUnsavedChanges ? "Edited, not saved yet." : "The wizards use this story as written.")
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Button("Revert") {
                            if let record = store.fightResearch[video.id] { apply(record) }
                        }
                        .lineLimit(1).fixedSize()
                        .disabled(!hasUnsavedChanges)
                        .help("Put back the saved story")
                        Button("Save Changes") { saveEdits() }
                            .lineLimit(1).fixedSize()
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut("s", modifiers: .command)
                            .disabled(running || !hasUnsavedChanges)
                            .help(running ? "Research is running; save when it finishes" : "Save the edited story (Command-S)")
                    }
                    .padding(.top, Theme.spaceS)
                }
            } else {
                Divider()
                HStack {
                    Spacer()
                    Button("Cancel") { requestDismissal() }
                    if hasResearch {
                        Button("Save Changes") { saveEdits() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(running)
                    }
                }
                .padding(16)
            }
        }
        .frame(width: embedded ? nil : 640, height: embedded ? nil : 640)
        .frame(maxWidth: embedded ? 760 : nil, maxHeight: embedded ? .infinity : nil)
        .modifier(WindowChrome(active: !embedded, close: requestDismissal))
        // Embedded, the view outlives a run: load again when new research lands.
        .task(id: embedded ? store.fightResearch[video.id]?.researchedAt : nil) {
            if embedded, didLoadInitialValues {
                if hasUnsavedChanges {
                    newerAvailable = true
                    return
                }
            }
            await load()
        }
        .onChange(of: hasUnsavedChanges, initial: true) { _, changed in unsaved.wrappedValue = changed }
        // Embedded, the result is on screen here: no second review sheet for it.
        .onChange(of: store.jobs.latest(.fightResearch, subjectID: String(video.id))?.status, initial: true) { _, status in
            if embedded, status == .done, let job = store.jobs.latest(.fightResearch, subjectID: String(video.id)) {
                store.jobs.markReviewed(job.id)
            }
        }
        .onChange(of: saveRequest) { saveEdits(then: onSaved) }
        .onDisappear { unsaved.wrappedValue = false }
        .appJobSetupPresentation()
        .confirmationDialog("Discard unsaved fight research edits?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Save and Close") { saveEdits() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your edits affect future generated videos, but have not been saved yet.")
        }
    }

    private func editor(_ title: String, text: Binding<String>, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            // Grows with its text: a fixed-height editor cut lines in half
            // and scrolled inside the scrolling form.
            TextField(title, text: text, axis: .vertical)
                .labelsHidden()
                .lineLimit(max(2, Int(height / 20))...12)
        }
    }

    private func load() async {
        if let record = store.fightResearch[video.id] {
            apply(record)
        } else {
            let identity = await store.guessFightIdentity(video: video)
            fighters = identity.fighters
            event = identity.event
            fightDate = identity.date
        }
        savedFingerprint = draftFingerprint
        didLoadInitialValues = true
    }

    private func apply(_ record: FightResearchRecord) {
        loadedRecord = true
        newerAvailable = false
        fighters = record.fightLabel
        event = record.event
        fightDate = record.fightDate
        sources = record.sources
        researchedAt = record.researchedAt
        provenance = record.provenance
        let summary = record.summary
        sentiment = summary["sentiment"] as? String ?? ""
        controversy = summary["controversy"] as? String ?? ""
        let story = summary["story"] as? [String: Any] ?? [:]
        angle = story["angle"] as? String ?? ""
        arc = story["arc"] as? String ?? ""
        hookLine = story["hook_line"] as? String ?? ""
        overlayLinesText = (story["overlay_lines"] as? [String] ?? []).joined(separator: "\n")
        talkingPointsText = (summary["talking_points"] as? [[String: Any]] ?? [])
            .compactMap { point in
                guard let moment = point["moment"] as? String else { return nil }
                let why = point["why_fans_care"] as? String ?? ""
                return why.isEmpty ? moment : "\(moment) | \(why)"
            }
            .joined(separator: "\n")
        savedFingerprint = draftFingerprint
        didLoadInitialValues = true
    }

    private func requestDismissal() {
        if hasUnsavedChanges {
            confirmDiscard = true
        } else {
            dismiss()
        }
    }

    /// Saves, and only once the write has landed counts the draft as saved,
    /// tells the host and closes: a failed write leaves the edits on screen.
    private func saveEdits(then done: @escaping () -> Void = {}) {
        guard !saving else { return }
        saving = true
        let fingerprint = draftFingerprint
        let (label, event, date, summary) = (fighters, event, fightDate, rebuiltSummaryJSON())
        Task {
            let saved = await store.saveFightResearchEdits(videoID: video.id, fightLabel: label, event: event,
                                                           fightDate: date, summaryJSON: summary)
            saving = false
            guard saved else { return }
            savedFingerprint = fingerprint
            // Saved over newer research on purpose: the notice has been answered.
            newerAvailable = false
            if let reviewJobID { store.jobs.markReviewed(reviewJobID) }
            done()
            if !embedded { dismiss() }
        }
    }

    /// The edited fields back into the summary JSON shape the wizards read.
    private func rebuiltSummaryJSON() -> String {
        let overlayLines = overlayLinesText.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let talkingPoints: [[String: Any]] = talkingPointsText.split(separator: "\n")
            .compactMap { line in
                let parts = line.split(separator: "|", maxSplits: 1)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard let moment = parts.first, !moment.isEmpty else { return nil }
                var point: [String: Any] = ["moment": moment]
                if parts.count > 1 { point["why_fans_care"] = parts[1] }
                return point
            }
        var summary: [String: Any] = [
            "fight": fighters + (event.isEmpty ? "" : " (\(event))"),
            "sentiment": sentiment,
            "talking_points": talkingPoints,
            "story": [
                "angle": angle,
                "arc": arc,
                "hook_line": hookLine,
                "overlay_lines": overlayLines,
            ],
        ]
        summary["controversy"] = controversy.isEmpty ? NSNull() : controversy
        let data = (try? JSONSerialization.data(withJSONObject: summary,
                                                options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private func run() {
        let store = store
        let video = video
        let identity = FightResearchService.Identity(fighters: fighters, event: event, date: fightDate)
        store.jobs.start(.fightResearch, title: "Fight Research — \(video.filename)",
                         project: store.activeProject, profileGeneration: store.profileGeneration,
                         subjectID: String(video.id)) { log in
            _ = try await store.runFightResearch(video: video, identity: identity, log: log)
            return .fightResearch(video: video)
        }
        if !embedded { dismiss() }
    }
}

/// The sheet's close button, absent when the view sits inside another window.
private struct WindowChrome: ViewModifier {
    let active: Bool
    let close: () -> Void

    func body(content: Content) -> some View {
        if active {
            content.modalCloseButton(action: close)
        } else {
            content
        }
    }
}
