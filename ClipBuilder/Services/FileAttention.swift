import Foundation

/// The one message at the top of the Sources inspector: what the selected
/// file needs next, with a single action. Nil when nothing is owed.
/// See docs/Sources-Column-Simpler-Plan.md.
nonisolated struct FileAttention: Equatable, Sendable {
    enum Tone: Equatable, Sendable { case start, fix, working }

    enum Action: Equatable, Sendable {
        /// Runs these steps on their default models.
        case run([AnalysisSteps.Step])
        /// Asks for the model first, like the step's own redo.
        case redo(FileStepSummary.Kind)
        /// The full analysis: resuming a stopped run, or another type's passes.
        case analyze
        case stopTranscribing
    }

    var tone: Tone
    var title: String
    var detail: String
    var button: String?
    var action: Action?
    /// The one step the message is about, when it is about one.
    var kind: FileStepSummary.Kind?

    static func of(_ rows: [FileStepSummary.Row], input: FileStepSummary.Inputs, unfinished: Bool) -> FileAttention? {
        // Only steps the type expects: research and optional rows are extras.
        let owed = rows.filter { $0.kind.step != nil && $0.state != .optional }
        let running = owed.filter { $0.state == .running }
        if let first = running.first {
            let transcribing = running.contains { $0.kind == .transcript }
            return FileAttention(tone: .working, title: running.map(\.detail).joined(separator: " "), detail: "",
                                 button: transcribing ? "Stop" : nil, action: transcribing ? .stopTranscribing : nil,
                                 kind: running.count == 1 ? first.kind : nil)
        }
        let open = owed.filter { $0.state == .missing || $0.state == .outdated }
        if unfinished {
            return FileAttention(tone: .fix, title: "The analysis stopped before it finished", detail: "", button: "Resume…", action: .analyze)
        }
        guard let first = open.first else { return nil }
        if input.steps.report.state == .outdated(stage: AnalysisCoverage.typeChangedStage) {
            return FileAttention(tone: .fix, title: "The type changed",
                                 detail: "Analyzed as \(input.steps.report.ranAs?.label ?? "another type").",
                                 button: "Analyze…", action: .analyze)
        }
        let steps = open.compactMap(\.kind.step)
        let names = open.map(\.title).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        if open.count == owed.count, owed.count > 1, open.allSatisfy({ $0.state == .missing }) {
            return FileAttention(tone: .start, title: "Not analyzed yet", detail: names, button: "Analyze", action: .run(steps))
        }
        if open.count > 1 {
            let update = open.contains { $0.state == .outdated }
            return FileAttention(tone: .fix, title: update ? "\(open.count) steps need an update" : "\(open.count) steps are missing",
                                 detail: names, button: update ? "Update" : "Run", action: .run(steps))
        }
        let plural = first.kind.isPlural
        if first.state == .missing {
            return FileAttention(tone: .fix, title: "\(first.title) \(plural ? "are" : "is") missing", detail: first.detail,
                                 button: "Run", action: .run(FileStepSummary.stepsToRun(first, input: input)), kind: first.kind)
        }
        return FileAttention(tone: .fix, title: "\(first.title) \(plural ? "need" : "needs") an update", detail: first.detail,
                             button: first.redo == .plain ? "Update" : "Update…",
                             action: first.redo == .plain ? .run(steps) : .redo(first.kind), kind: first.kind)
    }
}

extension FileStepSummary.Kind {
    nonisolated var isPlural: Bool {
        switch self {
        case .people, .scenes, .speakerNames, .exchanges: true
        case .fightScore, .transcript, .fightResearch: false
        }
    }
}
