import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

/// Times the rough-draft path on real takes, for judging speed changes:
/// the rough-cut timeline built cold and again (black-bar detection cached),
/// its preview render, and a full Generate split into the part before the
/// reel is playable and the finishing work after it. The model is stubbed
/// to fail, so every AI step takes its local fallback and the numbers are
/// local work only. Off unless CLIPBUILDER_TIMING_DB names a profile
/// database copy whose takes (CLIPBUILDER_TIMING_TAKES, comma separated)
/// point at local footage; the report goes to CLIPBUILDER_TIMING_REPORT.
@Suite("Rough draft timing diagnostic",
       .enabled(if: ProcessInfo.processInfo.environment["CLIPBUILDER_TIMING_DB"] != nil))
struct RoughDraftTimingDiagnosticTests {
    private final class Lines: Sendable {
        private let storage = Mutex<[String]>([])
        func append(_ line: String) { storage.withLock { $0.append(line) } }
        var all: [String] { storage.withLock { $0 } }
    }

    @Test("time the rough cut and Generate on real takes", .timeLimit(.minutes(60)))
    func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        let dbPath = try #require(environment["CLIPBUILDER_TIMING_DB"])
        let takeIDs = (environment["CLIPBUILDER_TIMING_TAKES"] ?? "").split(separator: ",").compactMap { Int64($0) }
        let reportPath = environment["CLIPBUILDER_TIMING_REPORT"] ?? dbPath + ".timing.txt"
        let root = URL(fileURLWithPath: dbPath).deletingLastPathComponent()
        let database = try Database(path: URL(fileURLWithPath: dbPath))
        var profile = Fixtures.brand(name: "Timing")
        profile.outputFolder = root.appendingPathComponent("outputs").path
        try FileManager.default.createDirectory(atPath: profile.outputFolder, withIntermediateDirectories: true)
        let ai = AIService(config: AIConfig()) { _, _, _, _, _, _ in throw AIError.unusableResponse("timing run: no model") }
        let engine = WizardEngine(ai: ai, render: RenderEngine())
        let renderer = MultitrackRenderer(render: RenderEngine(),
            segmentCache: RenderSegmentCache(directory: root.appendingPathComponent("cache-\(UUID().uuidString)")),
            finishingCacheEnabled: false, framingCacheEnabled: false)
        var report: [String] = ["Rough draft timing, \(Date())", ""]
        func seconds(_ start: ContinuousClock.Instant) -> String {
            String(format: "%.2f s", (ContinuousClock.now - start).seconds)
        }

        for takeID in takeIDs {
            let take = try #require(try await database.wizardSelectionTake(id: takeID))
            let selection = try #require(try await database.wizardSelection(id: take.selectionID))
            var options = WizardOptions.merge(step1: selection.step1Options, step2: WizardOptions().step2)
            options.projectID = selection.projectID
            options.critiqueLoop = false
            options.useMusic = false
            report.append("Take \(takeID): \(take.plan.clips.count) clips, preset \(options.formatPreset)")

            // Rough cut: the timeline cold, then again with detection cached
            // (what a Regenerate rebuilt before timelines were reused).
            let rough = WizardRoughCut.options(options)
            let eligibility = WizardRoughCut.pauseEligibilityOptions(options, extras: RoughCutExtras(), oneReel: true)
            let log = Lines()
            var started = ContinuousClock.now
            let cold = WizardRoughCut.strip(try await engine.editorDocument(take: take, options: rough, profile: profile,
                database: database, tagTextPrepared: true, pauseEligibilityOptions: eligibility, emit: log.append),
                extras: RoughCutExtras())
            report.append("  rough-cut timeline, cold: \(seconds(started))")
            started = ContinuousClock.now
            _ = try await engine.editorDocument(take: take, options: rough, profile: profile, database: database,
                tagTextPrepared: true, pauseEligibilityOptions: eligibility, emit: { _ in })
            report.append("  rough-cut timeline, again (black bars cached; skipped entirely when reused): \(seconds(started))")
            let scenes = try await database.fetchScenes(ids: Set(take.sceneIDs).union(cold.videoTrack.compactMap(\.sceneID)))
            started = ContinuousClock.now
            let preview = try await renderer.render(document: cold, scenes: scenes, profile: profile, database: database,
                                                    preview: true, emit: { _ in })
            try? FileManager.default.removeItem(at: preview.url)
            report.append("  rough-cut render: \(seconds(started)) for \(String(format: "%.1f", preview.duration)) s of video")

            // Generate: playable at the end of render, finishing after.
            started = ContinuousClock.now
            let finish = try await engine.makeReel(take: take, options: options, profile: profile, database: database,
                batchID: UUID().uuidString, tagTextPrepared: true, deferFinish: true, emit: { _ in })
            report.append("  Generate until playable: \(seconds(started))")
            if let finish {
                started = ContinuousClock.now
                try await finish { _ in }
                report.append("  Generate finishing (traits, report; the sheet no longer waits): \(seconds(started))")
            }
            let timing = log.all.compactMap(WizardTiming.parse)
            if !timing.isEmpty {
                report.append("  cold timeline stages: " + timing.map { "\($0.stage) \(String(format: "%.2f", $0.seconds))" }
                    .joined(separator: ", "))
            }
            report.append("")
        }
        try report.joined(separator: "\n").write(toFile: reportPath, atomically: true, encoding: .utf8)
    }
}
