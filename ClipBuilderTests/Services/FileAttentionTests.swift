import Foundation
import Testing
@testable import Clip_Builder

@Suite("What a file needs next")
struct FileAttentionTests {
    private func input(_ type: VideoType? = .interview, transcript: Bool = true, usable: Bool = true, run: Bool = true,
                       state: AnalysisCoverage.State = .upToDate, pipeline: Int? = nil,
                       naming: SpeakerClusterNaming.Verdict? = .init(reasons: []),
                       missing: [AnalysisSteps.Step] = [], running: Set<AnalysisSteps.Step> = []) -> FileStepSummary.Inputs {
        .init(steps: .init(type: type,
                           report: .init(qaCount: 3, hasTranscript: transcript, transcriptUsable: usable, hasRun: run,
                                         latestPipeline: pipeline, state: state),
                           peopleCount: run ? 2 : 0, peopleDetectedAt: run ? "t" : nil, sceneCount: 9, qaCount: run ? 3 : 0,
                           speakerNaming: naming, missing: missing, running: running))
    }

    private func attention(_ input: FileStepSummary.Inputs, unfinished: Bool = false) -> FileAttention? {
        FileAttention.of(FileStepSummary.rows(input), input: input, unfinished: unfinished)
    }

    @Test func nothingIsSaidWhenEverythingIsDone() {
        #expect(attention(input()) == nil)
    }

    @Test func oneOutdatedStepAsksForTheModel() {
        let message = attention(input(state: .outdated(stage: "Podcast exchanges"), missing: [.exchanges]))
        #expect(message?.title == "Exchanges need an update" && message?.button == "Update…")
        #expect(message?.detail == "Made with an older version of the app.")
        #expect(message?.action == .redo(.exchanges))
        // On the current version, the lines underneath are what changed.
        let moved = attention(input(state: .outdated(stage: "Podcast exchanges"), pipeline: 999, missing: [.exchanges]))
        #expect(moved?.detail == "Made from another version of the transcript.")
    }

    @Test func aStepWithoutAModelRunsAtOnce() {
        let message = attention(input(naming: .init(reasons: ["Shared name."]), missing: [.speakerNames]))
        #expect(message?.title == "Speaker names need an update" && message?.action == .run([.speakerNames]))
    }

    @Test func severalStepsRunTogether() {
        let message = attention(input(usable: false, state: .outdated(stage: "Podcast exchanges"), missing: [.transcript, .exchanges]))
        #expect(message?.title == "2 steps need an update" && message?.detail == "Transcript and Exchanges")
        #expect(message?.action == .run([.transcript, .exchanges]))
    }

    @Test func aNewFileIsAnalyzed() {
        let all: [AnalysisSteps.Step] = [.people, .transcript, .speakerNames, .exchanges]
        let message = attention(input(transcript: false, run: false, state: .needsAnalysis, naming: nil, missing: all))
        #expect(message?.tone == .start && message?.title == "Not analyzed yet" && message?.action == .run(all))
    }

    @Test func runningTypeChangeAndStoppedRunsComeFirst() {
        let running = attention(input(missing: [.exchanges], running: [.transcript]))
        #expect(running?.tone == .working && running?.action == .stopTranscribing)
        #expect(attention(input(running: [.exchanges]))?.button == nil)
        #expect(attention(input(state: .outdated(stage: AnalysisCoverage.typeChangedStage), missing: [.exchanges]))?.action == .analyze)
        #expect(attention(input(), unfinished: true)?.button == "Resume…")
    }

    @Test func wrongTranscriptAndNamesAreToldForEveryType() {
        let wrong = attention(input(.training, usable: false))
        #expect(wrong?.action == .redo(.transcript) && wrong?.kind == .transcript)
        // A fight does not expect a transcript, but a wrong one is still told.
        let fight = FileStepSummary.rows(input(.fight, usable: false)).first { $0.kind == .transcript }
        #expect(fight?.state == .outdated)
        let training = attention(input(.training, naming: .init(reasons: ["Shared name."])))
        #expect(training?.action == .run([.speakerNames]) && training?.detail == "Shared name.")
        #expect(attention(input(.training)) == nil)
    }

    @Test func reviewStateIsSaidOnceWhenShared() {
        let pt = TranscriptReview.Language(code: "pt", isTranslation: false), en = TranscriptReview.Language(code: "en", isTranslation: true)
        #expect(TranscriptReview.shortSummary([pt: .reviewed, en: .reviewed]) == "PT and EN reviewed")
        #expect(TranscriptReview.shortSummary([pt: .reviewed, en: .notReviewed]) == "PT reviewed · EN not reviewed")
        #expect(TranscriptReview.shortSummary([pt: .reviewed]) == "PT reviewed")
    }
}
