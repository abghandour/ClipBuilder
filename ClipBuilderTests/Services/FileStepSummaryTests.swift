import Foundation
import Testing
@testable import Clip_Builder

@Suite("Sources inspector checklist")
struct FileStepSummaryTests {
    private func report(hasRun: Bool, hasTranscript: Bool, usable: Bool = true,
                        state: AnalysisCoverage.State = .upToDate) -> AnalysisCoverage.Report {
        AnalysisCoverage.Report(qaCount: 0, hasTranscript: hasTranscript, transcriptUsable: usable, hasRun: hasRun,
                                latestPipeline: nil, state: state)
    }

    private func steps(_ type: VideoType?, hasRun: Bool = true, hasTranscript: Bool = false, usable: Bool = true,
                       people: Int = 2, scenes: Int = 9, qa: Int = 0, naming: SpeakerClusterNaming.Verdict? = nil,
                       missing: [AnalysisSteps.Step] = [], running: Set<AnalysisSteps.Step> = []) -> AnalysisStepPresentation.Inputs {
        .init(type: type, report: report(hasRun: hasRun, hasTranscript: hasTranscript, usable: usable),
              peopleCount: people, peopleDetectedAt: people > 0 ? "t" : nil, sceneCount: scenes, qaCount: qa,
              speakerNaming: naming, missing: missing, running: running)
    }

    @Test("a scored fight with a transcript and research lists five done rows and says so")
    func processedFight() {
        let rows = FileStepSummary.rows(.init(steps: steps(.fight, hasTranscript: true), fightEvents: 55, fightScored: true,
                                              transcriptLabel: "Set 1 of 1 (newest)", researchLabel: "Blachowicz vs Ulberg"))
        #expect(rows.map(\.kind) == [.people, .scenes, .fightScore, .transcript, .fightResearch])
        #expect(rows.allSatisfy { $0.state == .done })
        #expect(rows.map(\.detail) == ["2 people", "9 scenes", "55 actions scored", "Set 1 of 1 (newest)", "Blachowicz vs Ulberg"])
        #expect(FileStepSummary.headline(rows).text == "5 of 5 steps done")
        #expect(FileStepSummary.headline(rows).complete)
    }

    @Test("a fight without transcript or research shows them as optional and does not count them")
    func optionalRows() {
        let rows = FileStepSummary.rows(.init(steps: steps(.fight), fightEvents: 3, fightScored: true))
        #expect(rows.suffix(2).map(\.state) == [.optional, .optional])
        #expect(rows.suffix(2).map(\.kind) == [.transcript, .fightResearch])
        #expect(FileStepSummary.headline(rows).text == "3 of 3 steps done")
    }

    @Test("fight scoring is missing, outdated, running or done with nothing found")
    func fightScoreStates() {
        func score(events: Int, scored: Bool, missing: [AnalysisSteps.Step] = [], running: Set<AnalysisSteps.Step> = []) -> FileStepSummary.Row {
            FileStepSummary.rows(.init(steps: steps(.fight, missing: missing, running: running),
                                       fightEvents: events, fightScored: scored))[2]
        }
        #expect(score(events: 0, scored: false, missing: [.fightScore]).state == .missing)
        #expect(score(events: 12, scored: true, missing: [.fightScore]).state == .outdated)
        #expect(score(events: 12, scored: true, missing: [.fightScore]).detail.hasPrefix("12 actions scored"))
        #expect(score(events: 0, scored: true).detail == "No scoring actions found")
        #expect(score(events: 1, scored: true).detail == "1 action scored")
        #expect(score(events: 5, scored: true, running: [.fightScore]).state == .running)
    }

    @Test("an interview with a stale speaker map and no exchanges counts what is outdated and missing")
    func interviewWithGaps() {
        let rows = FileStepSummary.rows(.init(
            steps: steps(.interview, hasTranscript: true, scenes: 0, naming: .init(reasons: ["Shared name."]),
                         missing: [.speakerNames, .exchanges]),
            transcriptLabel: "Set 2 of 2 (newest)"))
        #expect(rows.map(\.kind) == [.people, .transcript, .speakerNames, .exchanges])
        #expect(rows.map(\.state) == [.done, .done, .outdated, .outdated])
        #expect(rows[2].detail == "Shared name.", "the click hint is dropped: the row has a button")
        #expect(FileStepSummary.headline(rows).text == "2 of 4 done · 2 outdated")
        #expect(!FileStepSummary.headline(rows).complete)
    }

    @Test("a fresh interview is all missing; running work is named first in the headline")
    func missingAndRunning() {
        let fresh = FileStepSummary.rows(.init(steps: steps(.interview, hasRun: false, people: 0, scenes: 0,
                                                             missing: [.people, .transcript, .speakerNames, .exchanges],
                                                             running: [.transcript])))
        #expect(fresh.map(\.state) == [.missing, .running, .missing, .missing])
        #expect(fresh[0].detail == "People not detected yet.")
        #expect(FileStepSummary.headline(fresh).text == "0 of 4 done · 1 running · 3 missing")
    }

    @Test("each row knows what a redo chooses: a task's model, an engine, or nothing")
    func redoChoices() {
        let fight = FileStepSummary.rows(.init(steps: steps(.fight, hasTranscript: true), fightEvents: 1, fightScored: true,
                                               researchLabel: "A vs B"))
        #expect(fight.map(\.redo) == [.model(task: "people"), .model(task: "analysis"), .model(task: "analysis"),
                                      .engine, .model(task: "fight_research")])
        let interview = FileStepSummary.rows(.init(steps: steps(.interview, hasTranscript: true, qa: 3, naming: .init(reasons: []))))
        #expect(interview.map(\.redo) == [.model(task: "people"), .engine, .plain, .model(task: "exchanges")])
    }

    @Test("running a row brings the missing steps before it")
    func stepsToRun() {
        let input = FileStepSummary.Inputs(steps: steps(.interview, hasRun: false, people: 0, scenes: 0,
                                                        missing: [.people, .transcript, .speakerNames, .exchanges]))
        let rows = FileStepSummary.rows(input)
        #expect(FileStepSummary.stepsToRun(rows[2], input: input) == [.people, .transcript, .speakerNames])
        #expect(FileStepSummary.stepsToRun(rows[0], input: input) == [.people])
    }
}

@Suite("Per-file step models")
struct FileStepModelsTests {
    @Test("a choice is kept per file hash and step, and an empty choice forgets it")
    func choices() {
        var choices = FileStepModels.setting("claude|claude-sonnet-5-5", kind: .people, hash: "abc", in: [:])
        choices = FileStepModels.setting("elevenlabs.scribe_v3", kind: .transcript, hash: "abc", in: choices)
        #expect(FileStepModels.choice(.people, hash: "abc", in: choices) == "claude|claude-sonnet-5-5")
        #expect(FileStepModels.choice(.transcript, hash: "abc", in: choices) == "elevenlabs.scribe_v3")
        #expect(FileStepModels.choice(.people, hash: "other", in: choices) == nil)
        #expect(FileStepModels.choice(.scenes, hash: "abc", in: choices) == nil)
        choices = FileStepModels.setting("", kind: .people, hash: "abc", in: choices)
        choices = FileStepModels.setting("", kind: .transcript, hash: "abc", in: choices)
        #expect(choices.isEmpty)
        #expect(FileStepModels.setting("x|y", kind: .people, hash: "", in: [:]).isEmpty, "a file without a hash keeps nothing")
    }

    @Test("choices round-trip through user defaults, one dictionary per profile")
    func persistence() throws {
        let suite = "FileStepModelsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        FileStepModels.remember("claude|m", kind: .scenes, hash: "h1", profile: "A", defaults: defaults)
        #expect(FileStepModels.choice(.scenes, hash: "h1", in: FileStepModels.load(profile: "A", defaults: defaults)) == "claude|m")
        #expect(FileStepModels.load(profile: "B", defaults: defaults).isEmpty)
    }
}

@Suite("Step explanations")
struct FileStepAboutTests {
    @Test("every step says what it does, what it is used for and where it runs")
    func complete() {
        let kinds: [FileStepSummary.Kind] = [.people, .scenes, .fightScore, .transcript, .speakerNames, .exchanges, .fightResearch]
        for kind in kinds {
            #expect(!kind.about.does.isEmpty && !kind.about.usedFor.isEmpty && !kind.about.runsOn.isEmpty, "\(kind)")
        }
        #expect(FileStepSummary.Kind.exchanges.about.needs?.contains("Transcript") == true)
        #expect(FileStepSummary.Kind.people.about.needs == nil, "people works from the video alone")
    }
}
