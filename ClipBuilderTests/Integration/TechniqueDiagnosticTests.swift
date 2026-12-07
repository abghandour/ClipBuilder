import AppKit
import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

/// Runs the technique analysis prompt on a real recording with the real
/// provider and writes what came back, for judging the prompt and the body
/// part placement by eye before any UI depends on them: `report.txt`, and
/// one picture per moment (its frame with the skeletons read from it, the
/// placed figures and the overlay text).
///
/// Off unless CLIPBUILDER_TECHNIQUE_VIDEO names a local file outside
/// ~/Documents. CLIPBUILDER_TECHNIQUE_OUT is the folder,
/// CLIPBUILDER_TECHNIQUE_RANGE "start-end" in seconds (default: the whole
/// file), CLIPBUILDER_TECHNIQUE_FIGHTERS "key|name|descriptor;…",
/// CLIPBUILDER_TECHNIQUE_HINTS "time|fighter|action;…",
/// CLIPBUILDER_TECHNIQUE_DEPTH brief, standard or detailed,
/// CLIPBUILDER_TECHNIQUE_POINTING places by model pointing as the app does, and
/// CLIPBUILDER_TECHNIQUE_PROVIDER / _MODEL choose who answers (default: the
/// app's routing).
@Suite("Technique analysis diagnostic",
       .enabled(if: ProcessInfo.processInfo.environment["CLIPBUILDER_TECHNIQUE_VIDEO"] != nil))
struct TechniqueDiagnosticTests {
    private struct WindowResult: Sendable {
        var window: TechniqueAnalysis.Range
        var raw: String
        var answeredBy: String
        var seconds: Double
        var sheets: Int
        var moments: [TechniqueAnalysis.Moment]
    }

    @Test("analyse the reference footage and draw every moment", .timeLimit(.minutes(60)))
    func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        let url = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_TECHNIQUE_VIDEO"]))
        let out = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_TECHNIQUE_OUT"]))
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        func fields(_ key: String) -> [[String]] {
            (environment[key] ?? "").split(separator: ";").map { $0.split(separator: "|", omittingEmptySubsequences: false).map(String.init) }
        }
        let fighters = fields("CLIPBUILDER_TECHNIQUE_FIGHTERS").filter { $0.count >= 2 }.map {
            TechniqueAnalysis.Fighter(key: $0[0], name: $0[1], descriptor: $0.count > 2 ? $0[2] : "")
        }
        let hints = fields("CLIPBUILDER_TECHNIQUE_HINTS").compactMap { item -> TechniqueAnalysis.Hint? in
            guard item.count >= 3, let time = Double(item[0]) else { return nil }
            return TechniqueAnalysis.Hint(time: time, fighter: item[1], action: item[2])
        }
        let bounds = (environment["CLIPBUILDER_TECHNIQUE_RANGE"] ?? "").split(separator: "-").compactMap { Double($0) }
        let range = bounds.count == 2 && bounds[1] > bounds[0] ? bounds[0]...bounds[1] : 0...duration
        let windows = TechniqueAnalysis.windows(scope: .segment(range), eventTimes: [], duration: duration)
        let depth = TechniqueAnalysis.Depth(rawValue: environment["CLIPBUILDER_TECHNIQUE_DEPTH"] ?? "") ?? .brief
        let provider = environment["CLIPBUILDER_TECHNIQUE_PROVIDER"], model = environment["CLIPBUILDER_TECHNIQUE_MODEL"]

        let lines = Mutex<[String]>([])
        let ai = AIService(config: AIConfig())
        let results = try await BoundedConcurrency.map(windows, limit: FightSampling.concurrency) { index, window -> WindowResult in
            let sheets = FightSampling.sheets(FightSampling.timestamps(window: window))
            let extraction = await FightFrameSheets.frames(url: url, sheets: sheets)
            let inside = hints.filter { $0.time >= window.start && $0.time <= window.end }
            let prompt = TechniqueAnalysis.prompt(window: window, fighters: fighters, hints: inside, depth: depth)
            let started = ContinuousClock.now
            do {
                let response = try await ai.call(prompt: prompt, task: .technique, frames: extraction.frames,
                                                 model: model, provider: provider,
                                                 log: { line in lines.withLock { $0.append("[\(index + 1)] \(line)") } })
                let moments = TechniqueAnalysis.parse(response.text, window: window, fighters: fighters,
                                                      stills: extraction.extracted.sorted(), depth: depth)
                return WindowResult(window: window, raw: response.text,
                                    answeredBy: "\(response.provider) \(response.model ?? "")",
                                    seconds: (ContinuousClock.now - started).seconds, sheets: extraction.frames.count,
                                    moments: moments)
            } catch {
                return WindowResult(window: window, raw: "FAILED: \(error)", answeredBy: "-",
                                    seconds: (ContinuousClock.now - started).seconds, sheets: extraction.frames.count,
                                    moments: [])
            }
        }

        var report = "\(url.lastPathComponent): \(windows.count) window(s), "
            + "\(results.reduce(0) { $0 + $1.moments.count }) moment(s)\n\n"
        var placed = 0, total = 0
        for result in results {
            report += String(format: "== %.2f–%.2f  %d sheet(s), %@, %.0f s, %d moment(s)\n", result.window.start,
                             result.window.end, result.sheets, result.answeredBy, result.seconds, result.moments.count)
            for moment in result.moments {
                let stills = await ThumbnailService.jpegFrames(url: url, at: [moment.time], maxDimension: TechniqueFrames.stillEdge, tolerance: 0)
                guard let jpeg = stills.first ?? nil, let rep = NSBitmapImageRep(data: jpeg), let image = rep.cgImage,
                      let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    report += String(format: "%7.2f  no frame\n", moment.time)
                    continue
                }
                let poses = await StrikeHighlightFinder.poses(jpeg) ?? []
                let aspect = CGFloat(image.width) / CGFloat(image.height)
                let figures: [Telestration.Figure]
                if let mode = environment["CLIPBUILDER_TECHNIQUE_POINTING"] {
                    // As the app places them: fighters boxed, then parts pointed
                    // at on a close-up of each. "whole" is the one-call way it
                    // replaced; "compare" draws that too, as whole_<time>.jpg.
                    let still = TechniqueFrames.Still(jpeg: jpeg, aspect: aspect)
                    func pointed(whole: Bool) async -> [Telestration.Figure] {
                        (try? await TechniqueFrames.figures(for: moment, fighters: fighters, still: still, ai: ai,
                                                            model: model, provider: provider, whole: whole)) ?? []
                    }
                    figures = await pointed(whole: mode == "whole")
                    report += "         placed \(figures.count) of \(moment.marks.count) by pointing\n"
                    if mode == "compare",
                       let before = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                        let old = await pointed(whole: true)
                        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                        before.draw(image, in: frame)
                        TelestrationPainter.draw(TechniqueAnalysis.drawing(for: moment, figures: old), in: before,
                                                 rect: frame, topLeftOrigin: false)
                        if let drawn = before.makeImage() {
                            try NSBitmapImageRep(cgImage: drawn).representation(using: .jpeg, properties: [.compressionFactor: 0.75])?
                                .write(to: out.appendingPathComponent(String(format: "whole_%06.2f.jpg", moment.time)))
                        }
                        report += "         whole-frame pointing placed \(old.count)\n"
                    }
                } else {
                    figures = TechniqueAnalysis.place(moment, poses: poses, aspect: aspect)
                }
                let drawing = TechniqueAnalysis.drawing(for: moment, figures: figures)
                placed += figures.count
                total += moment.marks.count

                let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                context.draw(image, in: rect)
                // The skeletons the placement had to work with.
                for (index, pose) in poses.enumerated() {
                    context.setFillColor(index.isMultiple(of: 2) ? NSColor.magenta.cgColor : NSColor.orange.cgColor)
                    for point in pose.joints.values {
                        context.fillEllipse(in: CGRect(x: point.x * rect.width - 4, y: (1 - point.y) * rect.height - 4,
                                                       width: 8, height: 8))
                    }
                }
                TelestrationPainter.draw(drawing, in: context, rect: rect, topLeftOrigin: false)
                let caption = [String(format: "%.2f", moment.time), moment.fighterName, moment.side?.rawValue ?? "?",
                               moment.kicker ?? "", moment.line ?? ""].joined(separator: "  ")
                let label = NSAttributedString(string: " \(caption) ", attributes: [
                    .font: NSFont.boldSystemFont(ofSize: 20), .foregroundColor: NSColor.yellow, .backgroundColor: NSColor.black])
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                label.draw(at: CGPoint(x: 8, y: 8))
                NSGraphicsContext.restoreGraphicsState()
                if let drawn = context.makeImage() {
                    try NSBitmapImageRep(cgImage: drawn).representation(using: .jpeg, properties: [.compressionFactor: 0.75])?
                        .write(to: out.appendingPathComponent(String(format: "moment_%06.2f.jpg", moment.time)))
                }

                report += String(format: "%7.2f  %@ (%@ side)  %@\n", moment.time, moment.fighterName,
                                 moment.side?.rawValue ?? "?", moment.title)
                report += "         text: \(moment.kicker ?? "-") / \(moment.line ?? "-")\n"
                report += "         \(poses.count) skeleton(s), \(figures.count) of \(moment.marks.count) figure(s) placed, "
                    + String(format: "pause %.1f s\n", drawing.duration)
                for mark in moment.marks {
                    let end = mark.to.map { " -> \($0.who.rawValue).\($0.part.rawValue)" } ?? ""
                    let said = mark.say.map { "  “\($0)”" } ?? ""
                    let start = "\(mark.on.who.rawValue).\(mark.on.part.rawValue)"
                    report += "         \(mark.kind.rawValue) \(mark.color.rawValue) \(start)\(end)\(said)\n"
                }
                if let summary = moment.summary { report += "         summary “\(summary)”\n" }
                for cue in TelestrationScript.cues(of: drawing) {
                    report += String(format: "         cue %5.2f s  %@\n", cue.start, cue.text)
                }
            }
            report += "\n"
        }
        report += "placed \(placed) of \(total) figure(s)\n\n"
        for result in results {
            report += String(format: "---- raw %.2f–%.2f\n%@\n\n", result.window.start, result.window.end, result.raw)
        }
        report += "log:\n" + lines.withLock { $0.joined(separator: "\n") } + "\n"
        try report.write(to: out.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        #expect(!results.isEmpty)
    }
}

/// Points at one fixed moment, each way and with each model named, so the
/// placement can be judged without the analysis call changing the moment.
/// CLIPBUILDER_POINT_VIDEO, CLIPBUILDER_POINT_OUT, CLIPBUILDER_POINT_TIME,
/// CLIPBUILDER_POINT_MODELS "a,b" (provider claude).
@Suite("Technique pointing diagnostic",
       .enabled(if: ProcessInfo.processInfo.environment["CLIPBUILDER_POINT_VIDEO"] != nil))
struct TechniquePointingDiagnosticTests {
    @Test("point at one moment every way", .timeLimit(.minutes(30)))
    func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        let url = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_POINT_VIDEO"]))
        let out = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_POINT_OUT"]))
        let time = Double(environment["CLIPBUILDER_POINT_TIME"] ?? "") ?? 0
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let fighters = [
            TechniqueAnalysis.Fighter(key: "b", name: "Blachowicz",
                                      descriptor: "buzz-cut light hair, red/maroon patterned shorts, red gloves"),
            TechniqueAnalysis.Fighter(key: "u", name: "Ulberg", descriptor: "short dark hair, navy/blue shorts, blue gloves"),
        ]
        let moment = TechniqueAnalysis.Moment(
            id: 0, time: time, fighterKey: "u", fighterName: "Ulberg", side: nil, title: "Rear hand from range",
            kicker: "REAR HAND", line: "Ulberg lines up his rear hand on Blachowicz's head.",
            marks: [.init(kind: .oval, color: .yellow, on: .init(who: .opponent, part: .head)),
                    .init(kind: .cross, color: .cyan, on: .init(who: .fighter, part: .leadFoot)),
                    .init(kind: .arrow, color: .red, on: .init(who: .fighter, part: .rearHand),
                          to: .init(who: .opponent, part: .head))],
            summary: nil)
        let still = try #require(await TechniqueFrames.still(url: url, time: time))
        let image = try #require(NSBitmapImageRep(data: still.jpeg)?.cgImage)
        let ai = AIService(config: AIConfig())
        // "tracked": the fighter tracker's boxes stand in for the box call and spots snap to joints.
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        let tracked = await AppStore.trackedFighters(
            url: url, moment: moment, roster: fighters.map { .init(key: $0.key, name: $0.name, descriptor: $0.descriptor) },
            fixes: [], duration: duration, aspect: still.aspect)
        var report = "tracked: \(tracked.count) fighters\n"
        for model in (environment["CLIPBUILDER_POINT_MODELS"] ?? "").split(separator: ",").map(String.init) {
            for mode in ["whole", "zoom", "tracked"] {
                let name = "\(model)-\(mode)"
                let calls = Mutex(Set<String>())
                let started = Date()
                let figures = (try? await TechniqueFrames.figures(
                    for: moment, fighters: fighters, still: still, ai: ai, model: model, provider: "claude", whole: mode == "whole",
                    tracked: mode == "tracked" ? tracked : [:],
                    trace: { file, data in
                        calls.withLock { _ = $0.insert(file.components(separatedBy: "-").first ?? file) }
                        try? data.write(to: out.appendingPathComponent("\(name)-\(file)"))
                    })) ?? []
                report += String(format: "%@: %d figures, traced %@, %.0f s\n", name, figures.count,
                                 calls.withLock { $0.sorted().joined(separator: ",") }, Date().timeIntervalSince(started))
                let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                context.draw(image, in: rect)
                TelestrationPainter.draw(TechniqueAnalysis.drawing(for: moment, figures: figures), in: context, rect: rect,
                                         topLeftOrigin: false)
                let drawn = try #require(context.makeImage())
                try NSBitmapImageRep(cgImage: drawn).representation(using: .jpeg, properties: [.compressionFactor: 0.75])?
                    .write(to: out.appendingPathComponent("\(name).jpg"))
            }
        }
        try report.write(to: out.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
    }
}
