import Foundation

/// The files one "Export Other Formats" run writes.
nonisolated enum SocialExportPlan {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    enum Shape: String, CaseIterable, Identifiable, Sendable {
        case story, square, portrait
        var id: String { rawValue }

        var label: String {
            switch self {
            case .story: "Story or reel · 9:16"
            case .square: "Feed post · 1:1"
            case .portrait: "Feed post · 4:5"
            }
        }
        var preset: RenderPreset {
            switch self {
            case .story: .portrait1080
            case .square: .square1080
            case .portrait: .feedPortrait1080
            }
        }
        var suffix: String {
            switch self {
            case .story: "story"
            case .square: "feed-square"
            case .portrait: "feed-portrait"
            }
        }
    }

    /// `folder/stem-suffix.ext`, numbered when something is there already: a
    /// folder picker, unlike a save panel, never asked about replacing it.
    static func destination(stem: String, suffix: String, extension ext: String, in folder: URL,
                            exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        func url(_ number: Int) -> URL {
            let name = [stem, suffix, number > 1 ? String(number) : ""].filter { !$0.isEmpty }.joined(separator: "-")
            return folder.appending(path: ext.isEmpty ? name : "\(name).\(ext)", directoryHint: ext.isEmpty ? .isDirectory : .notDirectory)
        }
        var number = 1
        while exists(url(number)) { number += 1 }
        return url(number)
    }
}
