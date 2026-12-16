import Foundation
import Testing
@testable import Clip_Builder

@Suite("Analysis coverage")
struct AnalysisCoverageTests {
    private func video(_ type: VideoType?, duration: Double = 120) -> VideoRecord {
        var video = Fixtures.video()
        video.videoType = type?.rawValue
        video.duration = duration
        return video
    }

    private func run(id: Int64 = 1, videoID: Int64 = 1, pipeline: Int? = nil,
                     createdAt: String = "2026-10-09 12:00:00") -> AnalysisRun {
        AnalysisRun(runKey: String(id), id: id, videoID: videoID, name: "Coverage", instructions: "",
                    provider: nil, model: nil, hasTranscript: true, sampleInterval: 0,
                    notesJSON: nil, createdAt: createdAt, videoFilename: "fixture.mp4",
                    videoPath: "/tmp/fixture.mp4", sceneCount: 0,
                    settingsJSON: AISettingsJSON.encode(AnalysisRunSettings(pipeline: pipeline)))
    }

    @Test("Exchanges grouped from a replaced transcript are outdated")
    func replacedTranscript() {
        var run = run(pipeline: AnalysisPipeline.current(for: .interview))
        var request = AnalysisRequest(sourceIdentity: "x", videoType: "interview", pipeline: 1, passVersions: [:],
                                      plan: AnalysisRequest.capturePlan(defaults: .standard, singleVideo: true,
                                                                        provider: nil, model: nil, includeFightScoring: false))
        request.transcriptKey = "old-set"
        run.requestJSON = AISettingsJSON.encode(request)
        let same = AnalysisCoverage.report(video: video(.interview), activeRun: run, scenes: [qa()],
                                           transcriptCount: 2, transcriptKey: "old-set")
        #expect(same.state == .upToDate)
        let replaced = AnalysisCoverage.report(video: video(.interview), activeRun: run, scenes: [qa()],
                                               transcriptCount: 2, transcriptKey: "new-set")
        #expect(replaced.state == .outdated(stage: "Podcast exchanges"))
        #expect(AnalysisSteps.missing(video: video(.interview), report: replaced, peopleCount: 1, passes: [],
                                      speakerNaming: .init(reasons: [])) == [.exchanges])
    }

    private func qa(id: Int64 = 1, ignored: Bool = false, excluded: Bool = false) -> SceneRecord {
        var scene = Fixtures.scene(id: id)
        scene.tags = ["q&a"]
        scene.ignored = ignored
        scene.excluded = excluded
        return scene
    }

    @Test("No run takes priority over type and exchange coverage")
    func noRun() {
        for type in [nil, VideoType.interview, .podcast, .fight] {
            let empty = AnalysisCoverage.report(video: video(type), runs: [], scenes: [], transcriptCount: 0)
            #expect(empty.state == .needsAnalysis)
            #expect(!empty.hasRun && !empty.hasTranscript && empty.latestPipeline == nil)
            let transcript = AnalysisCoverage.report(video: video(type), runs: [], scenes: [qa()], transcriptCount: 2)
            #expect(transcript.state == .transcriptOnly)
            #expect(transcript.hasTranscript && !transcript.hasRun && transcript.qaCount == 1)
        }
    }

    @Test("Talking Head with a usable transcript is up to date, with or without a run")
    func talkingHeadTranscriptOnly() {
        let noRun = AnalysisCoverage.report(video: video(.talkingHead), runs: [], scenes: [], transcriptCount: 3)
        #expect(noRun.state == .upToDate)
        #expect(AnalysisCoverage.action(for: noRun.state, type: .talkingHead) == nil)
        let none = AnalysisCoverage.report(video: video(.talkingHead), runs: [], scenes: [], transcriptCount: 0)
        #expect(none.state == .needsAnalysis)
        #expect(AnalysisCoverage.action(for: none.state, type: .talkingHead) == .transcribe)
        #expect(AnalysisCoverage.Action.transcribe.title == "Transcribe")
        #expect(AnalysisCoverage.message(for: none, type: .talkingHead).contains("Choose Transcribe"))
        #expect(AnalysisSteps.missing(video: video(.talkingHead), report: none, peopleCount: 0, passes: []) == [.transcript])
    }

    @Test("Talking Head re-typed after a full run is up to date, not outdated")
    func talkingHeadRetypedAfterRun() {
        var interviewRun = run(pipeline: AnalysisPipeline.visualPass)
        interviewRun.requestJSON = AISettingsJSON.encode(AnalysisRequest(
            sourceIdentity: "x", videoType: "interview", pipeline: AnalysisPipeline.podcastPass, passVersions: [:],
            plan: AnalysisRequest.capturePlan(defaults: .standard, singleVideo: true, provider: nil, model: nil, includeFightScoring: false)))
        let report = AnalysisCoverage.report(video: video(.talkingHead), activeRun: interviewRun, scenes: [], transcriptCount: 2)
        #expect(report.state == .upToDate)
        #expect(AnalysisCoverage.message(for: report, type: .talkingHead) == "Analysis is up to date.")
        #expect(AnalysisSteps.missing(video: video(.talkingHead), report: report, peopleCount: 0, passes: []).isEmpty)
    }

    @Test("Talking Head with an unusable transcript needs analysis, run or not")
    func talkingHeadUnusableTranscript() {
        for active in [nil, run(pipeline: AnalysisPipeline.visualPass)] {
            let report = AnalysisCoverage.report(video: video(.talkingHead), activeRun: active, scenes: [],
                                                 transcriptCount: 2, transcriptUsable: false)
            #expect(report.state == .needsAnalysis)
            #expect(AnalysisCoverage.action(for: report.state, type: .talkingHead) == .transcribe)
            #expect(AnalysisSteps.missing(video: video(.talkingHead), report: report, peopleCount: 0, passes: []) == [.transcript])
        }
    }

    @Test("Untyped requires a run and no exchanges, at any duration")
    func untyped() {
        for duration in [120.0, 299.9, 300, 600] {
            #expect(AnalysisCoverage.report(video: video(nil, duration: duration), runs: [run()],
                                            scenes: [], transcriptCount: 1).state == .untyped)
        }
        #expect(AnalysisCoverage.report(video: video(nil), runs: [run(pipeline: AnalysisPipeline.visualPass)],
                                        scenes: [qa()], transcriptCount: 1).state == .upToDate)
    }

    @Test("A run captured as another type is outdated: scenes or exchanges need a new analysis, not exchanges on old scenes")
    func typeChanged() {
        var fightRun = run(pipeline: AnalysisPipeline.visualPass)
        fightRun.requestJSON = AISettingsJSON.encode(AnalysisRequest(
            sourceIdentity: "x", videoType: "fight", pipeline: AnalysisPipeline.visualPass, passVersions: [:],
            plan: AnalysisRequest.capturePlan(defaults: .standard, singleVideo: true, provider: nil, model: nil, includeFightScoring: true)))
        let same = AnalysisCoverage.report(video: video(.fight), activeRun: fightRun, scenes: [], transcriptCount: 0)
        #expect(same.state == .upToDate && same.ranAs == .fight)
        let nowInterview = AnalysisCoverage.report(video: video(.interview), activeRun: fightRun, scenes: [], transcriptCount: 2)
        #expect(nowInterview.state == .outdated(stage: AnalysisCoverage.typeChangedStage))
        #expect(AnalysisCoverage.action(for: nowInterview.state) == .analyze)
        #expect(AnalysisCoverage.message(for: nowInterview, type: .interview).contains("Analyzed as Fight; it is now Interview"))
        #expect(AnalysisSteps.missing(video: video(.interview), report: nowInterview, peopleCount: 1, passes: [],
                                      speakerNaming: .init(reasons: [])) == [.exchanges])
        let nowFight = AnalysisCoverage.report(video: video(.fight), activeRun: {
            var r = run(pipeline: AnalysisPipeline.podcastPass)
            var request = AnalysisRequest(sourceIdentity: "x", videoType: "interview", pipeline: AnalysisPipeline.podcastPass, passVersions: [:],
                                          plan: AnalysisRequest.capturePlan(defaults: .standard, singleVideo: true, provider: nil, model: nil, includeFightScoring: false))
            request.transcriptKey = "set"
            r.requestJSON = AISettingsJSON.encode(request)
            return r
        }(), scenes: [qa()], transcriptCount: 2, transcriptKey: "set")
        #expect(nowFight.state == .outdated(stage: AnalysisCoverage.typeChangedStage))
        #expect(AnalysisSteps.missing(video: video(.fight), report: nowFight, peopleCount: 1, passes: []).contains(.scenes))
        // A run that never recorded its type, or an untyped video, is not a change.
        #expect(AnalysisCoverage.report(video: video(.interview), activeRun: run(pipeline: AnalysisPipeline.podcastPass),
                                        scenes: [qa()], transcriptCount: 2).state == .upToDate)
        #expect(!AnalysisCoverage.typeChanged(run: fightRun, type: nil))
    }

    @Test("Podcast and Interview share exchange coverage and current zero-result messaging",
          arguments: [VideoType.podcast, .interview])
    func talkingFootage(type: VideoType) {
        let old = AnalysisCoverage.report(video: video(type), runs: [run()], scenes: [], transcriptCount: 1)
        #expect(old.state == .missingExchanges)
        #expect(old.latestPipeline == nil)
        #expect(AnalysisCoverage.message(for: old, type: type).contains("Exchanges were never grouped"))
        let empty = AnalysisCoverage.report(video: video(type), runs: [run(pipeline: AnalysisPipeline.podcastPass)],
                                            scenes: [qa(ignored: true)], transcriptCount: 1)
        #expect(empty.state == .missingExchanges && empty.qaCount == 0)
        #expect(AnalysisCoverage.message(for: empty, type: type).contains("No exchanges were found"))
        let current = AnalysisCoverage.report(video: video(type), runs: [run(pipeline: AnalysisPipeline.podcastPass)],
                                              scenes: [qa(), qa(id: 2, ignored: true), qa(id: 3, excluded: true)],
                                              transcriptCount: 1)
        #expect(current.state == .upToDate && current.qaCount == 2)
        #expect(SceneIndex([qa(), qa(id: 2, ignored: true), qa(id: 3, excluded: true)]).qaCountsByVideo[1] == 2)
    }

    @Test("Legacy nil pipelines count as zero after the missing-exchanges rule")
    func legacyAndCurrent() {
        for pipeline in [nil, 0] as [Int?] {
            #expect(AnalysisCoverage.report(video: video(.interview), runs: [run(pipeline: pipeline)],
                                            scenes: [qa()], transcriptCount: 1).state == .outdated(stage: "Podcast exchanges"))
            #expect(AnalysisCoverage.report(video: video(.fight), runs: [run(pipeline: pipeline)],
                                            scenes: [], transcriptCount: 0).state == .outdated(stage: "Visual analysis"))
        }
        for pipeline in [AnalysisPipeline.visualPass, AnalysisPipeline.visualPass + 1] {
            let report = AnalysisCoverage.report(video: video(.fight), runs: [run(pipeline: pipeline)],
                                                 scenes: [], transcriptCount: 0)
            #expect(report.state == .upToDate && !report.hasTranscript && report.hasRun)
        }
        var legacy = run()
        legacy.settingsJSON = nil
        #expect(AnalysisCoverage.report(video: video(.fight), runs: [legacy], scenes: [],
                                        transcriptCount: 0).state == .outdated(stage: "Visual analysis"))
    }

    @Test("Automatic run wins by date then portable key, and other videos cannot contribute coverage")
    func latestAndScope() {
        let older = run(id: 10, pipeline: AnalysisPipeline.podcastPass, createdAt: "2026-10-08 12:00:00")
        let latest = run(id: 2)
        let foreign = run(id: 99, videoID: 2, pipeline: AnalysisPipeline.podcastPass)
        var foreignQA = qa()
        foreignQA.videoID = 2
        let report = AnalysisCoverage.report(video: video(.interview), runs: [latest, foreign, older],
                                             scenes: [foreignQA], transcriptCount: 0)
        #expect(report.state == .missingExchanges && report.latestPipeline == nil && report.qaCount == 0)
        let tied = AnalysisCoverage.report(video: video(.fight), runs: [run(id: 2), run(id: 1, pipeline: 1)],
                                           scenes: [], transcriptCount: 0)
        #expect(tied.latestPipeline == nil)
        let unrelated = AnalysisCoverage.report(video: video(.interview), runs: [foreign], scenes: [], transcriptCount: 1)
        #expect(unrelated.state == .transcriptOnly)
    }

    @Test("Library snapshots count transcripts even when no analysis run exists")
    func transcriptOnlySnapshot() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.database.registerVideo(
            hash: "transcript-only", filename: "transcript.mp4",
            path: temp.directory.url.appendingPathComponent("transcript.mp4").path,
            duration: 10, width: 1920, height: 1080, wide: true)
        try await temp.database.replaceTranscripts(
            videoID: videoID, transcriptionKey: "test-transcription", language: "en", isTranslation: false,
            segments: [.init(start: 0, end: 2, text: "Question?", words: nil),
                       .init(start: 2, end: 5, text: "Answer.", words: nil)],
            provider: "fixture", model: nil)
        let snapshot = try await temp.database.fetchLibrarySnapshot()
        let video = try #require(snapshot.videos.first { $0.id == videoID })
        #expect(snapshot.transcriptCounts[videoID] == 2)
        #expect(AnalysisCoverage.report(video: video, runs: snapshot.analysisRuns, scenes: snapshot.scenes,
                                        transcriptCount: snapshot.transcriptCounts[videoID] ?? 0).state == .transcriptOnly)
    }

    @Test("Every state supplies the intended visible action and a message")
    func actions() {
        let cases: [(AnalysisCoverage.State, AnalysisCoverage.Action?)] = [
            (.upToDate, nil), (.needsAnalysis, .analyze), (.transcriptOnly, .analyze),
            (.missingExchanges, .runExchanges), (.untyped, .setType),
            (.outdated(stage: "Podcast exchanges"), .runExchanges),
            (.outdated(stage: "Visual analysis"), .analyze),
        ]
        for (state, action) in cases {
            #expect(AnalysisCoverage.action(for: state) == action)
            #expect(!AnalysisCoverage.message(for: state, type: .interview).isEmpty)
        }
        #expect(AnalysisCoverage.message(for: .untyped, type: nil).contains("Set the type"))
    }

    private func pass(_ kind: AnalysisPassRecord.Pass, _ status: AnalysisPassRecord.Status,
                      at startedAt: String, note: String? = nil) -> AnalysisPassRecord {
        AnalysisPassRecord(videoID: 1, pass: kind, version: 1, status: status, startedAt: startedAt, note: note)
    }

    @Test("A completed Q&A pass that found no exchanges is done, as the duplicate check counts it",
          arguments: [VideoType.podcast, .interview])
    func emptyCompletedExchanges(type: VideoType) {
        let active = run(pipeline: AnalysisPipeline.podcastPass)
        var completed = pass(.exchanges, .completed, at: "1")
        completed.runKey = active.runKey
        var otherRun = completed
        otherRun.runKey = "other"
        var failedAgain = pass(.exchanges, .failed, at: "2")
        failedAgain.runKey = active.runKey
        let done = AnalysisCoverage.report(video: video(type), activeRun: active, scenes: [], transcriptCount: 1, passes: [completed])
        #expect(done.state == .upToDate && done.qaCount == 0)
        #expect(AnalysisCoverage.message(for: done, type: type).contains("found no exchanges"))
        #expect(AnalysisSteps.missing(video: video(type), report: done, peopleCount: 1, passes: [completed]).allSatisfy { $0 != .exchanges })
        // Another batch's receipt, or a later failed attempt, leaves it missing.
        #expect(AnalysisCoverage.report(video: video(type), activeRun: active, scenes: [], transcriptCount: 1,
                                        passes: [otherRun]).state == .missingExchanges)
        #expect(AnalysisCoverage.report(video: video(type), activeRun: active, scenes: [], transcriptCount: 1,
                                        passes: [completed, failedAgain]).state == .missingExchanges)
    }

    @Test("Unfinished work reads the latest receipt of each pass, not every past failure")
    func unfinishedUsesLatestPerPass() {
        let retried = [pass(.exchanges, .failed, at: "1"), pass(.exchanges, .completed, at: "2")]
        #expect(!AnalysisCoverage.hasUnfinishedPasses(videoID: 1, passes: retried))
        let failedLast = [pass(.exchanges, .completed, at: "1"), pass(.exchanges, .failed, at: "2")]
        #expect(AnalysisCoverage.hasUnfinishedPasses(videoID: 1, passes: failedLast))
        #expect(!AnalysisCoverage.hasUnfinishedPasses(videoID: 2, passes: failedLast))
    }

    @Test("A legacy type-skip receipt is neither unfinished work nor scoring history")
    func legacyTypeSkipIgnored() {
        let skip = pass(.fightScore, .cancelled, at: "1", note: AnalysisCoverage.unsupportedFightNote)
        #expect(!AnalysisCoverage.hasUnfinishedPasses(videoID: 1, passes: [skip]))
        #expect(AnalysisCoverage.fightMessage(videoID: 1, passes: [skip], legacyEvents: []) == "Not scored")
        let cancelled = pass(.fightScore, .cancelled, at: "1", note: "Stopped")
        #expect(AnalysisCoverage.hasUnfinishedPasses(videoID: 1, passes: [cancelled]))
    }
}
