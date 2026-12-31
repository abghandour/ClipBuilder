import Foundation

/// The Sources inspector's Analysis checklist: one row per step a recording
/// can have, what the step produced, what is missing or stale, and how the
/// step is run again. See docs/Sources-Inspector-Plan.md.
nonisolated enum FileStepSummary {
    enum Kind: String, CaseIterable, Sendable {
        case people, scenes, fightScore, transcript, speakerNames, exchanges, fightResearch

        /// What a step is for, shown when its name is clicked.
        struct About: Equatable, Sendable {
            /// What the step does to the file.
            let does: String
            /// What must exist first; nil when it works from the video alone.
            let needs: String?
            /// What the rest of the app does with the result.
            let usedFor: String
            /// Where the work happens.
            let runsOn: String
        }

        /// Gaze is measured from the inspector, outside the checklist, and
        /// explained the same way.
        static let gazeAbout = About(
            does: "Watches each person's face through the recording and marks the stretches where they leave their usual pose: looking down, looking aside, or turning away. It compares each person with their own habit, not with the lens.",
            needs: "An interview or podcast that is on this Mac. A recording with separate camera feeds needs its feed layout analyzed first.",
            usedFor: "Reels from this recording: the planner is told which moments have the person looking away and steers clear of them, and a plan that still uses one is sent back once to be fixed. A clip that gets through is named in the generation log.",
            runsOn: "This Mac, once per recording. Progress and Stop are in the status bar.")

        var about: About {
            switch self {
            case .people:
                About(does: "Watches the video and finds each person in it, with where and when they are on screen.",
                      needs: nil,
                      usedFor: "Naming people and marking VIPs, working out who is speaking, and keeping the right person in frame when a clip is cropped.",
                      runsOn: "An AI model you can choose when you redo it.")
            case .scenes:
                About(does: "Cuts the recording into scenes and writes a short description of each one.",
                      needs: nil,
                      usedFor: "Searching the footage, and letting the wizards pick the moments a reel is built from. Fight action is scored scene by scene.",
                      runsOn: "An AI model you can choose when you redo it.")
            case .fightScore:
                About(does: "Goes through each scene of a fight and logs the strikes, takedowns and other scoring actions, per fighter.",
                      needs: "Scenes and People.",
                      usedFor: "The fight graph and per-fighter counts, strike highlights, and picking the action for fight reels.",
                      runsOn: "An AI model you can choose when you redo it.")
            case .transcript:
                About(does: "Turns the speech into text, with the time of every word.",
                      needs: "The video's language. A wrong language gives a wrong transcript.",
                      usedFor: "Captions, searching what was said, speaker names and exchanges.",
                      runsOn: "Apple's speech recognition on this Mac, or ElevenLabs Scribe in the cloud when a key is saved.")
            case .speakerNames:
                About(does: "Works out which person is talking in each transcript line.",
                      needs: "Transcript and People.",
                      usedFor: "Showing who said what, and framing the speaker in clips cut from a conversation.",
                      runsOn: "This Mac. There is no model to choose.")
            case .exchanges:
                About(does: "Groups the transcript into exchanges: a question and its answer, or one complete thought, with a start and an end. An exchange is the unit a clip is cut from.",
                      needs: "Transcript. Speaker names make the grouping better.",
                      usedFor: "Finding highlight candidates in podcasts and interviews, and building reels from them. With no exchanges, there is nothing for those reels to pick from.",
                      runsOn: "An AI model you can choose when you redo it.")
            case .fightResearch:
                About(does: "Identifies the fight, reads what fans and the press wrote about it on the web, and writes a story: angle, arc, hook line and talking points.",
                      needs: "The fighters' names. Naming them under People gives a better guess.",
                      usedFor: "The story and on-screen lines the wizards use for this fight. You can edit all of it.",
                      runsOn: "Web requests from this Mac, then an AI model you can choose when you redo it.")
            }
        }

        var title: String {
            switch self {
            case .people: "People"
            case .scenes: "Scenes"
            case .fightScore: "Fight action"
            case .transcript: "Transcript"
            case .speakerNames: "Speaker names"
            case .exchanges: "Exchanges"
            case .fightResearch: "Fight research"
            }
        }

        /// The pipeline step behind the row; fight research is not one.
        var step: AnalysisSteps.Step? {
            switch self {
            case .people: .people
            case .scenes: .scenes
            case .fightScore: .fightScore
            case .transcript: .transcript
            case .speakerNames: .speakerNames
            case .exchanges: .exchanges
            case .fightResearch: nil
            }
        }

        init(_ step: AnalysisSteps.Step) {
            switch step {
            case .people: self = .people
            case .scenes: self = .scenes
            case .fightScore: self = .fightScore
            case .transcript: self = .transcript
            case .speakerNames: self = .speakerNames
            case .exchanges: self = .exchanges
            }
        }
    }

    enum State: Sendable, Equatable {
        case done, missing, outdated, running
        /// Never run, and the recording's type does not expect it.
        case optional

        var label: String {
            switch self {
            case .done: "Done"
            case .missing: "Missing"
            case .outdated: "Outdated"
            case .running: "Running"
            case .optional: "Not run"
            }
        }
    }

    /// What the user chooses when a step runs again.
    enum Redo: Sendable, Equatable {
        /// A provider and model of this routing task.
        case model(task: String)
        /// A transcription engine; the result is a new transcript set.
        case engine
        /// Runs on this Mac with nothing to choose.
        case plain
    }

    struct Row: Sendable, Equatable, Identifiable {
        var kind: Kind
        var state: State
        /// One line: the result, or why the step is not done.
        var detail: String
        var redo: Redo
        var id: String { kind.rawValue }
        var title: String { kind.title }
    }

    struct Inputs: Sendable, Equatable {
        var steps: AnalysisStepPresentation.Inputs
        /// Scored fight actions saved for the file.
        var fightEvents = 0
        /// A fight scoring pass finished, whatever it found.
        var fightScored = false
        /// "Set 1 of 2 (newest)"; nil without a local set.
        var transcriptLabel: String?
        /// The researched fight's label; nil when there is no research.
        var researchLabel: String?
        var researching = false
        var supportsFight: Bool { steps.type?.supportsFightFeatures == true }
    }

    static func rows(_ input: Inputs) -> [Row] {
        let expected = AnalysisSteps.expected(for: input.steps.type)
        let chips = Dictionary(uniqueKeysWithValues: AnalysisStepPresentation.chips(input.steps).map { ($0.step, $0) })
        var rows = expected.map { step in
            step == .fightScore ? fightScore(input) : row(Kind(step), chip: chips[step], input)
        }
        if !expected.contains(.transcript) {
            rows.append(input.steps.running.contains(.transcript)
                ? Row(kind: .transcript, state: .running, detail: "Transcribing…", redo: .engine)
                : input.steps.report.hasTranscript && !input.steps.report.transcriptUsable
                ? Row(kind: .transcript, state: .outdated, detail: "In another language than the video, or too thin.", redo: .engine)
                : input.steps.report.hasTranscript
                ? Row(kind: .transcript, state: .done, detail: input.transcriptLabel ?? "Transcript ready", redo: .engine)
                : Row(kind: .transcript, state: .optional, detail: "Not transcribed · optional", redo: .engine))
        }
        // Speakers are named for conversations; for another type the row is
        // there only when its names look wrong.
        if !expected.contains(.speakerNames), input.steps.running.contains(.speakerNames) || input.steps.speakerNaming?.isSuspicious == true {
            rows.append(input.steps.running.contains(.speakerNames)
                ? Row(kind: .speakerNames, state: .running, detail: "Naming speakers…", redo: .plain)
                : Row(kind: .speakerNames, state: .outdated, detail: input.steps.speakerNaming?.reason ?? "", redo: .plain))
        }
        if input.supportsFight {
            let redo = Redo.model(task: AITask.fightResearch.rawValue)
            rows.append(input.researching
                ? Row(kind: .fightResearch, state: .running, detail: "Researching…", redo: redo)
                : input.researchLabel.map { Row(kind: .fightResearch, state: .done, detail: $0, redo: redo) }
                ?? Row(kind: .fightResearch, state: .optional, detail: "Not researched · optional", redo: redo))
        }
        return rows
    }

    /// "5 of 5 steps done", or "2 of 4 done · 1 outdated · 1 missing".
    /// Optional rows are not steps the file owes.
    /// `short` is the same count for a narrow pane: "2 of 4 done".
    static func headline(_ rows: [Row]) -> (text: String, short: String, complete: Bool) {
        let owed = rows.filter { $0.state != .optional }
        guard !owed.isEmpty else { return ("No steps for this type", "No steps", true) }
        let done = owed.count { $0.state == .done }
        let short = "\(done) of \(owed.count) done"
        guard done < owed.count else { return ("\(done) of \(owed.count) steps done", short, true) }
        var parts = ["\(done) of \(owed.count) done"]
        for (state, word) in [(State.running, "running"), (.outdated, "outdated"), (.missing, "missing")] {
            let count = owed.count { $0.state == state }
            if count > 0 { parts.append("\(count) \(word)") }
        }
        return (parts.joined(separator: " · "), short, false)
    }

    /// The row's step and every missing step before it, as a chip click runs them.
    static func stepsToRun(_ row: Row, input: Inputs) -> [AnalysisSteps.Step] {
        guard let step = row.kind.step else { return [] }
        let steps = AnalysisStepPresentation.stepsToRun(for: step, type: input.steps.type, missing: input.steps.missing)
        return steps.isEmpty ? [step] : steps
    }

    private static func row(_ kind: Kind, chip: AnalysisStepPresentation.Chip?, _ input: Inputs) -> Row {
        let redo: Redo = switch kind {
        case .people: .model(task: AITask.people.rawValue)
        case .scenes: .model(task: AITask.analysis.rawValue)
        case .exchanges: .model(task: AITask.exchanges.rawValue)
        case .transcript: .engine
        default: .plain
        }
        guard let chip else { return Row(kind: kind, state: .missing, detail: "Not run yet", redo: redo) }
        switch chip.state {
        case .running:
            return Row(kind: kind, state: .running, detail: chip.title, redo: redo)
        case .done:
            let detail = kind == .transcript ? (input.transcriptLabel ?? chip.help)
                : kind == .speakerNames ? chip.help : chip.title
            return Row(kind: kind, state: .done, detail: detail, redo: redo)
        case .missing:
            return Row(kind: kind, state: .missing, detail: reason(chip.help), redo: redo)
        case .outdated:
            return Row(kind: kind, state: .outdated, detail: reason(chip.help), redo: redo)
        }
    }

    private static func fightScore(_ input: Inputs) -> Row {
        let redo = Redo.model(task: AITask.analysis.rawValue)
        if input.steps.running.contains(.fightScore) {
            return Row(kind: .fightScore, state: .running, detail: "Scoring…", redo: redo)
        }
        let stale = input.steps.missing.contains(.fightScore)
        if input.fightEvents > 0 {
            let count = "\(input.fightEvents) action\(input.fightEvents == 1 ? "" : "s") scored"
            return stale ? Row(kind: .fightScore, state: .outdated, detail: count + ", before the scenes or scoring changed", redo: redo)
                : Row(kind: .fightScore, state: .done, detail: count, redo: redo)
        }
        if input.fightScored, !stale {
            return Row(kind: .fightScore, state: .done, detail: "No scoring actions found", redo: redo)
        }
        return Row(kind: .fightScore, state: .missing, detail: "Not scored yet", redo: redo)
    }

    /// A chip's tooltip without its "Click to …" sentence: the row has a button for that.
    static func reason(_ help: String) -> String {
        guard let click = help.range(of: "Click to ") else { return help }
        return help[..<click.lowerBound].trimmingCharacters(in: .whitespaces)
    }
}
