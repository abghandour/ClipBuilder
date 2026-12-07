import AVFoundation
import CreateML
import Foundation
import Testing
@testable import Clip_Builder

/// Phase 5 of docs/Fighter-Tracking-Plan.md: builds strike sequences from
/// the fighter tracks around labelled events, writes them as Create ML
/// activity-classifier CSV, trains a boosted-tree classifier on the
/// flattened windows, and reports its accuracy on held-out
/// examples. Measurement only: nothing here ships in the app.
///
/// Off unless CLIPBUILDER_STRIKESEQ_DIR names a folder holding
/// `manifest.tsv` (video id, file path), `labels.tsv` (video id, time,
/// fighter key, action, detail) and `roster.tsv` (video id, key, name,
/// descriptor). Writes `train.csv`, `test.csv` and `report.txt` there.
@Suite("Strike sequence diagnostic",
       .enabled(if: ProcessInfo.processInfo.environment["CLIPBUILDER_STRIKESEQ_DIR"] != nil))
struct StrikeSequenceDiagnosticTests {
    static func rows(_ url: URL) throws -> [[String]] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
    }

    @Test("build, train and measure", .timeLimit(.minutes(60)))
    func run() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["CLIPBUILDER_STRIKESEQ_DIR"]))
        let labels = try Self.rows(folder.appendingPathComponent("labels.tsv"))
        let roster = try Self.rows(folder.appendingPathComponent("roster.tsv"))
        var report = ""
        var all: [(session: String, example: StrikeSequences.Example)] = []
        for entry in try Self.rows(folder.appendingPathComponent("manifest.tsv")) where entry.count >= 2 {
            let id = entry[0], url = URL(fileURLWithPath: entry[1])
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let size = try await track.load(.naturalSize).applying(try await track.load(.preferredTransform))
            let aspect = abs(size.width) / max(1, abs(size.height))
            let fighters = roster.filter { $0.first == id && $0.count >= 4 }
                .map { FighterTracks.Fighter(key: $0[1], name: $0[2], descriptor: $0[3]) }
            let events: [StrikeSequences.Label] = labels.filter { $0.first == id && $0.count >= 5 }.compactMap { row in
                guard let time = Double(row[1]), let detail = StrikeDetail(row[4]), row[3].contains("strike") || row[3] == "hurt" || row[3] == "knockdown"
                else { return nil }
                return .init(time: time, fighterKey: row[2], label: detail.technique.rawValue, frameSide: detail.frameSide)
            }
            let started = Date()
            let tracks = try #require(await FighterTracking.tracks(url: url, range: 0...duration, fighters: fighters, fixes: [], aspect: aspect))
            let negatives = StrikeSequences.negatives(events: events, keys: fighters.map(\.key), range: 0...duration)
            let examples = StrikeSequences.examples(events + negatives, tracks: tracks, aspect: aspect)
            report += String(format: "video %@: %.0f s, tracked in %.0f s, %d strike labels, %d none, %d examples (%@)\n",
                             id, duration, Date().timeIntervalSince(started), events.count, negatives.count, examples.count,
                             Dictionary(grouping: examples, by: \.label).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
            all += examples.enumerated().map { ("v\(id)-\($0.offset)", $0.element) }
            try report.write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        }
        // Every fifth example is held out, so no recording is in both sets.
        let test = all.enumerated().filter { $0.offset % 5 == 4 }.map(\.element)
        let train = all.enumerated().filter { $0.offset % 5 != 4 }.map(\.element)
        let trainURL = folder.appendingPathComponent("train.csv"), testURL = folder.appendingPathComponent("test.csv")
        try StrikeSequences.csv(train).write(to: trainURL, atomically: true, encoding: .utf8)
        try StrikeSequences.csv(test).write(to: testURL, atomically: true, encoding: .utf8)
        report += "train \(train.count) examples, test \(test.count)\n"
        let labelsSeen = Set(train.map(\.example.label))
        try report.write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        if labelsSeen.count >= 2, !test.isEmpty { do {
            // One row per example, the window flattened: few examples suit a tree model
            // better than a sequence network.
            let width = StrikeSequences.featureCount * StrikeSequences.stills
            func table(_ examples: [(session: String, example: StrikeSequences.Example)]) throws -> MLDataTable {
                var columns: [String: MLDataValueConvertible] = ["label": examples.map(\.example.label)]
                for index in 0..<width {
                    columns["x\(index)"] = examples.map { $0.example.frames.flatMap { $0 }[index] }
                }
                return try MLDataTable(dictionary: columns)
            }
            let classifier = try MLBoostedTreeClassifier(trainingData: try table(train), targetColumn: "label")
            let evaluation = classifier.evaluation(on: try table(test))
            report += String(format: "training accuracy %.2f, held-out accuracy %.2f\n",
                             1 - classifier.trainingMetrics.classificationError, 1 - evaluation.classificationError)
            let majority = Dictionary(grouping: test, by: \.example.label).values.map(\.count).max() ?? 0
            report += String(format: "always guessing the commonest label: %.2f\n", Double(majority) / Double(test.count))
            report += "confusion:\n\(evaluation.confusion)\n"
        } catch { report += "training failed: \(error)\n" } }
        try report.write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        print(report)
        #expect(!all.isEmpty)
    }
}
