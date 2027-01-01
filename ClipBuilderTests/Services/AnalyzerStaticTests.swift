import Foundation
import CoreGraphics
import Testing
@testable import Clip_Builder

@Suite("Analyzer static logic")
struct AnalyzerStaticTests {
    @Test("Visual runs persist their own pipeline stamp and preserve captured settings")
    func pipelineStamp() async throws {
        let temp = try await TempDatabase()
        let videoID = try await temp.seedVideo()
        let original = AnalysisRunSettings(instructions: "Keep action", sampleInterval: 2,
                                           smartSampling: true, pipeline: 999)
        let settings = Analyzer.runSettings(original)
        let runID = try await temp.database.saveAnalysis(
            videoID: videoID, runName: "Visual", instructions: settings.instructions, sampleInterval: 2,
            notesJSON: nil, tagRanges: [:], moments: [], analyzedTags: [],
            provider: nil, model: nil, mode: "visual", settings: settings)
        let run = try #require(try await temp.database.fetchAnalysisRuns().first { $0.id == runID })
        let restored = try #require(AISettingsJSON.decode(AnalysisRunSettings.self, run.settingsJSON))
        #expect(restored.pipeline == AnalysisPipeline.visualPass)
        #expect(restored.instructions == original.instructions && restored.sampleInterval == original.sampleInterval)
        #expect(restored.smartSampling == true)
    }

    @Test("frame sampling covers short and long windows")
    func frameTimestamps() {
        #expect(Analyzer.frameTimestamps(duration: 0.4) == [0.2])
        let short = Analyzer.frameTimestamps(duration: 5)
        #expect(short.first == 0.5)
        #expect(short.last == 4.5)

        let dense = Analyzer.frameTimestamps(start: 10, end: 310, interval: 0.2)
        #expect((Analyzer.maxCustomFrames - 1)...Analyzer.maxCustomFrames ~= dense.count)
        #expect(dense.first == 10.5)
        #expect((dense.last ?? 0) > 300)
    }

    @Test("model budget uses rounded image tokens and both request limits")
    func frameBudget() {
        let wideTokens = Analyzer.estimatedImageTokens(width: 1536, height: 864)
        #expect(wideTokens == 1770)
        #expect(Analyzer.estimatedImageTokens(width: 864, height: 1536) == wideTokens)
        #expect(Analyzer.estimatedImageTokens(width: 1, height: 1) == 1)
        let dense = Analyzer.budgetedFrameIndices(tokens: Array(repeating: wideTokens, count: 112))
        #expect(dense.count == 84)
        #expect(dense.first == 0 && dense.last == 111)
        #expect(dense.count * wideTokens <= 150_000)
        let stretched = Analyzer.frameTimestamps(start: 0, end: 223, interval: 2, frameLimit: dense.count)
        #expect((83...84).contains(stretched.count))
        #expect((stretched.last ?? 0) > 219)
        let step = stretched[1] - stretched[0]
        #expect(step > 2)
        #expect(zip(stretched, stretched.dropFirst()).allSatisfy { abs(($0.1 - $0.0) - step) < 0.000_001 })
        #expect(Analyzer.budgetedFrameIndices(tokens: Array(repeating: 100, count: 120)).count == 100)
        #expect(Analyzer.budgetedFrameIndices(tokens: Array(repeating: 1500, count: 100)).count == 100)
        #expect(Analyzer.budgetedFrameIndices(tokens: Array(repeating: 1501, count: 100)).count == 99)
    }

    @Test("analysis timeouts increase only above thirty sampled frames")
    func analysisTimeouts() {
        #expect(Analyzer.analysisTimeout(sampledFrameCount: 0) == 300)
        #expect(Analyzer.analysisTimeout(sampledFrameCount: 16) == 300)
        #expect(Analyzer.analysisTimeout(sampledFrameCount: 30) == 300)
        #expect(Analyzer.analysisTimeout(sampledFrameCount: 31) == 600)
        #expect(Analyzer.analysisTimeout(sampledFrameCount: 84) == 600)
    }

    @Test("model budget reserves references and preserves automatic grids")
    func referenceBudget() {
        let automatic = Analyzer.frameTimestamps(duration: 223)
        #expect(automatic.count <= 30)
        #expect(Analyzer.budgetedFrameIndices(tokens: Array(repeating: 1770, count: automatic.count))
            == Array(automatic.indices))
        #expect(Analyzer.budgetedFrameIndices(tokens: Array(repeating: 1770, count: 100),
                                              referenceTokens: [1770, 1770]).count == 82)
        #expect(Analyzer.budgetedFrameIndices(tokens: Array(repeating: 100, count: 100),
                                              referenceTokens: [100, 100]).count == 98)
        #expect(Analyzer.budgetedFrameIndices(tokens: [1], referenceTokens: [150_000]).isEmpty)
        #expect(Analyzer.budgetedFrameIndices(tokens: [150_001]).isEmpty)
        #expect(Analyzer.budgetedFrameIndices(tokens: []).isEmpty)
        let mixed = [100, 40_000, 100, 80_000, 100, 40_000, 100]
        let indices = Analyzer.budgetedFrameIndices(tokens: mixed)
        #expect(indices.reduce(0) { $0 + mixed[$1] } <= 150_000)
        #expect(indices.first == 0 && indices.last == 6)
    }

    @Test("filename cleanup only accepts a spelling correction")
    func filenameSuggestion() {
        #expect(Analyzer.sanitizedFilenameSuggestion("Jon Jones", currentFilename: "Jonn Jones.mp4") == "Jon Jones")
        #expect(Analyzer.isSpellingFix(of: "Jonn Jones", candidate: "Jon Jones"))
        #expect(!Analyzer.isSpellingFix(of: "Sean", candidate: "Juan"))
        #expect(Analyzer.sanitizedFilenameSuggestion("same", currentFilename: "same.mp4") == nil)
    }

    @Test("Smart Sampling window map clamps to its window and keeps only known tags")
    func windowMap() {
        let json = """
            {"activity": 8.4, "tags": {"striking": [{"start": 290, "end": 320}, {"start": 400, "end": 390}],
             "made-up": [{"start": 300, "end": 310}]},
             "sequences": [{"start": 305, "end": 312, "narrative": "A lands a combo", "score": 12}],
             "moments": [{"at": 301.5, "note": "bell"}, {"at": 700, "note": "late"}]}
            """
        let map = Analyzer.parseWindowMap(json, window: (300, 600), allTags: ["striking"])
        #expect(map.activity == 8.4)
        #expect(map.tags.keys.sorted() == ["striking"])
        #expect(map.tags["striking"]?.count == 1)
        #expect(map.tags["striking"]?.first?.start == 300 && map.tags["striking"]?.first?.end == 320)
        #expect(map.sequences.count == 1 && map.sequences.first?.score == 10)
        #expect(map.moments.count == 1 && map.moments.first?.at == 301.5)
        let garbage = Analyzer.parseWindowMap("not json", window: (0, 10), allTags: [])
        // A saved window round-trips through the checkpoint unchanged.
        let restored = Analyzer.WindowMap(map.checkpointResult)
        #expect(restored.window == map.window)
        #expect(restored.activity == map.activity)
        #expect(restored.tags.mapValues { $0.map(\.start) } == map.tags.mapValues { $0.map(\.start) })
        #expect(restored.sequences.map(\.narrative) == map.sequences.map(\.narrative))
        #expect(garbage.activity == 0 && garbage.tags.isEmpty)
        let prompt = Analyzer.windowMapPrompt(domain: "MMA", start: 300, end: 600,
                                              tags: ["action": ["striking"]], instructions: "")
        #expect(prompt.contains("300.0s to 600.0s") && prompt.contains("\"activity\"") && prompt.contains("striking"))
    }

    @Test("primary people boxes discard contained faces")
    func primaryPeopleBoxes() {
        let large = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        let contained = CGRect(x: 0.2, y: 0.2, width: 0.1, height: 0.1)
        let separate = CGRect(x: 0.7, y: 0.2, width: 0.2, height: 0.3)
        let result = Analyzer.primaryPeopleBoxes([contained, separate, large])
        #expect(result.contains(large))
        #expect(result.contains(separate))
        #expect(!result.contains(contained))
    }

    @Test("an unusable answer skips the window; a provider failure stops the run so it can resume")
    func skippableWindowErrors() {
        #expect(Analyzer.isSkippableWindowError(AIError.emptyResponse("x")))
        #expect(Analyzer.isSkippableWindowError(AIError.unusableResponse("x")))
        #expect(Analyzer.isSkippableWindowError(AIError.promptTooLong("x")))
        #expect(!Analyzer.isSkippableWindowError(AIError.providerFailed(provider: "Claude", detail: "500")))
        #expect(!Analyzer.isSkippableWindowError(AIError.quotaExhausted("x")))
        #expect(!Analyzer.isSkippableWindowError(AIError.notAuthenticated(provider: "claude", detail: "")))
        #expect(!Analyzer.isSkippableWindowError(URLError(.notConnectedToInternet)))
    }

    @Test("a window is left out only when it failed before and the provider answers")
    func windowsLeftOut() {
        let failure = AIError.providerFailed(provider: "Claude", detail: "500")
        #expect(!Analyzer.leavesOutWindow(failure, failedBefore: false, providerAnswers: true))
        #expect(!Analyzer.leavesOutWindow(failure, failedBefore: true, providerAnswers: false))
        #expect(Analyzer.leavesOutWindow(failure, failedBefore: true, providerAnswers: true))
        #expect(Analyzer.leavesOutWindow(AIError.emptyResponse("x"), failedBefore: false, providerAnswers: false))
        #expect(!Analyzer.leavesOutWindow(AIError.quotaExhausted("x"), failedBefore: true, providerAnswers: true))
    }

    @Test("parts left out survive the saved batch and are named once, in order")
    func leftOutNote() throws {
        var checkpoint = AnalysisCheckpoint(videoID: 1, startedAt: .now, updatedAt: .now, runName: "r", plan: .init())
        checkpoint.visual = .init()
        checkpoint.visual?.leftOut = [.init(600, 900), .init(0, 300), .init(600, 900)]
        checkpoint.dropPhaseResults()
        #expect(checkpoint.visual == nil)
        checkpoint.dropPhaseResults()
        let note = try #require(AnalysisCheckpoint.leftOutNote(checkpoint.leftOut))
        #expect(note.hasPrefix("0:00–5:00") && note.contains("10:00–15:00") && note.hasSuffix("could not be analyzed"))
        #expect(AnalysisCheckpoint.leftOutNote(nil) == nil)
    }
}
