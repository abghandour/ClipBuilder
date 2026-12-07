import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Clip_Builder

/// Runs the bundled fighter model on a folder of JPEG stills and writes
/// what it found, in the JSON the phase 0 trial scripts read (see
/// docs/Fighter-Tracking-Plan.md): one entry per image with its poses
/// (joints 0…1, top-left) and boxes, plus the median time per still.
///
/// Off unless CLIPBUILDER_FIGHTERPOSE_FRAMES names the folder;
/// CLIPBUILDER_FIGHTERPOSE_OUT is the JSON file to write.
@Suite("Fighter pose diagnostic",
       .enabled(if: ProcessInfo.processInfo.environment["CLIPBUILDER_FIGHTERPOSE_FRAMES"] != nil))
struct FighterPoseDiagnosticTests {
    @Test("read every still in the folder", .timeLimit(.minutes(10)))
    func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_FIGHTERPOSE_FRAMES"]))
        let out = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_FIGHTERPOSE_OUT"]))
        let models = try #require(FighterPose.models())
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var results: [[String: Any]] = []
        var times: [Double] = []
        for file in files {
            let data = try Data(contentsOf: file)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let start = Date()
            let people = try FighterPose.read(image, models: models)
            times.append(Date().timeIntervalSince(start) * 1000)
            results.append([
                "image": file.lastPathComponent,
                "poses": people.map { person in
                    Dictionary(uniqueKeysWithValues: person.pose.joints.map { ($0.key.rawValue, [Double($0.value.x), Double($0.value.y), 1.0]) })
                },
                "bare": people.map { $0.pose.bare.map(Double.init) ?? -1 },
                "boxes": people.map { [$0.box.minX, $0.box.minY, $0.box.maxX, $0.box.maxY].map(Double.init) },
            ])
        }
        times.sort()
        let median = times.isEmpty ? 0 : times[times.count / 2]
        let json = try JSONSerialization.data(withJSONObject: ["results": results, "ms": median], options: [.sortedKeys])
        try json.write(to: out)
        print("FighterPose diagnostic: \(files.count) stills, median \(String(format: "%.1f", median)) ms")
        #expect(!files.isEmpty)
    }
}
