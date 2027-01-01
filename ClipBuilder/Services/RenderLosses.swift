import Foundation
import Synchronization

/// Something a reel was asked to have and was made without, because that
/// step failed or its file is gone. Saved with the reel's quality report.
nonisolated enum ReelPart: String, Codable, Sendable, CaseIterable {
    case music, captions, titles, logo, bumper, drawings

    fileprivate var name: String { self == .logo ? "logo" : rawValue }
    fileprivate var isPlural: Bool { self == .captions || self == .titles || self == .drawings }

    /// "Music is missing, make it again"; nil when nothing is.
    static func warning(_ missing: [String]) -> String? {
        let parts = allCases.filter { missing.contains($0.rawValue) }
        guard let first = parts.first else { return nil }
        let names = parts.map(\.name).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        return "\(names.prefix(1).uppercased() + names.dropFirst()) \(parts.count > 1 || first.isPlural ? "are" : "is") missing, make it again"
    }
}

/// Collects what a render went on without. Every render that runs while it is
/// the task-local `current` adds to it (child tasks inherit it).
nonisolated final class RenderLosses: Sendable {
    @TaskLocal static var current: RenderLosses?

    private let parts = Mutex<Set<ReelPart>>([])

    init() {}

    func note(_ part: ReelPart) { _ = parts.withLock { $0.insert(part) } }
    static func note(_ part: ReelPart) { current?.note(part) }

    /// As saved: nil when the reel has everything.
    var missing: [String]? {
        let found = parts.withLock { $0 }
        return found.isEmpty ? nil : ReelPart.allCases.filter(found.contains).map(\.rawValue)
    }

    /// The report of a reel nobody else judges (an export from Timelines),
    /// only when something is missing.
    var report: ReelQualityReport? {
        missing.map { ReelQualityReport(score: 100, verdict: .publishable, checks: [], warnings: [], failures: [], missing: $0) }
    }
}
