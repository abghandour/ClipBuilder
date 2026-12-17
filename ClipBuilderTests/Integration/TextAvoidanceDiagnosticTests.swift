import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

/// Renders saved takes twice, Avoid text and faces off and then on
/// (docs/Text-Avoidance-Plan.md), and reports what moved and what it cost.
/// Off unless CLIPBUILDER_AVOID_DB names a profile database copy whose
/// takes (CLIPBUILDER_AVOID_TAKES, comma separated) point at local footage;
/// the report goes to CLIPBUILDER_AVOID_REPORT. The model is stubbed to fail.
@Suite("Text avoidance diagnostic",
       .enabled(if: ProcessInfo.processInfo.environment["CLIPBUILDER_AVOID_DB"] != nil))
struct TextAvoidanceDiagnosticTests {
    private final class Lines: Sendable {
        private let storage = Mutex<[String]>([])
        func append(_ line: String) { storage.withLock { $0.append(line) } }
        var all: [String] { storage.withLock { $0 } }
    }

    @Test("render takes with avoidance off and on", .timeLimit(.minutes(60)))
    func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        let dbPath = try #require(environment["CLIPBUILDER_AVOID_DB"])
        let takeIDs = (environment["CLIPBUILDER_AVOID_TAKES"] ?? "").split(separator: ",").compactMap { Int64($0) }
        let reportPath = environment["CLIPBUILDER_AVOID_REPORT"] ?? dbPath + ".avoid.txt"
        let root = URL(fileURLWithPath: dbPath).deletingLastPathComponent()
        let database = try Database(path: URL(fileURLWithPath: dbPath))
        let ai = AIService(config: AIConfig()) { _, _, _, _, _, _ in throw AIError.unusableResponse("diagnostic: no model") }
        let engine = WizardEngine(ai: ai, render: RenderEngine())
        var report: [String] = ["Avoid text and faces, \(Date())", ""]

        for takeID in takeIDs {
            let take = try #require(try await database.wizardSelectionTake(id: takeID))
            let selection = try #require(try await database.wizardSelection(id: take.selectionID))
            let scenes = try await database.scenesForSavedPlan(take.plan, projectID: selection.projectID)
            report.append("Take \(takeID): footage \(take.plan.footage.map { $0.map { "\($0.sceneID) \($0.start ?? -1)-\($0.end ?? -1) dur \($0.videoDuration ?? -1)" } } ?? [])")
            report.append("  scenes: " + scenes.map { "\($0.id) \($0.startTime)-\($0.endTime) dur \($0.videoDuration) path \($0.videoPath)" }.joined(separator: "; "))
            report.append("  resolves: \(WizardSelectionRules.resolvedPlan(take.plan, scenes: scenes) != nil)")
            try report.joined(separator: "\n").write(toFile: reportPath, atomically: true, encoding: .utf8)
            // Off; the two-pass way (faces found on a clean render); one pass
            // with faces brought from the source. Each from a cold render cache.
            for (avoid, twoPass) in [(false, false), (true, true), (true, false)] {
                try? FileManager.default.removeItem(at: SettingsStore.cacheDirectory.appendingPathComponent("render-segments"))
                var profile = Fixtures.brand(name: "Avoid")
                profile.outputFolder = root.appendingPathComponent("outputs/take\(takeID)-\(avoid ? (twoPass ? "two-pass" : "on") : "off")").path
                try? FileManager.default.removeItem(atPath: profile.outputFolder)
                try FileManager.default.createDirectory(atPath: profile.outputFolder, withIntermediateDirectories: true)
                var options = WizardOptions.merge(step1: selection.step1Options, step2: WizardOptions().step2)
                options.projectID = selection.projectID
                options.critiqueLoop = false
                options.useMusic = false
                options.addCaptions = true
                options.nameTags = true
                options.dubLanguage = ""
                options.dubLanguages = nil
                options.lipSync = false
                var values = TextAvoidanceValues()
                if !avoid { for kind in TextAvoidanceOptions.Kind.allCases { values.set(kind, false) } }
                values.apply(to: &options)
                let log = Lines()
                let started = ContinuousClock.now
                let finish = try await ExpressRenderTesting.$twoPassExtract.withValue(twoPass) {
                    try await engine.makeReel(take: take, options: options, profile: profile, database: database,
                        batchID: UUID().uuidString, tagTextPrepared: true, deferFinish: true, emit: log.append)
                }
                let seconds = (ContinuousClock.now - started).seconds
                if let finish { try await finish { _ in } }
                report.append("Take \(takeID), avoid \(avoid ? (twoPass ? "on, two passes" : "on, one pass") : "off"): \(String(format: "%.1f", seconds)) s until playable")
                report += log.all.filter { $0.contains("avoid") || $0.contains("Overlay '") || $0.contains("geometry") || $0.contains(": face ") || $0.contains("Faces:") }.map { "  " + $0 }
                let outputs = FileManager.default.enumerator(atPath: profile.outputFolder)?
                    .compactMap { $0 as? String }.filter { $0.hasSuffix(".mp4") } ?? []
                report += outputs.map { "  output: " + profile.outputFolder + "/" + $0 }
                report.append("")
            }
        }
        try report.joined(separator: "\n").write(toFile: reportPath, atomically: true, encoding: .utf8)
    }
}
