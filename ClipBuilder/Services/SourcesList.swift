import Foundation

/// The Sources table's find field, filter and one-line status. Pure.
nonisolated enum SourcesList {
    enum Filter: String, CaseIterable, Sendable {
        case all, onThisMac, inDrive
        var title: String {
            switch self {
            case .all: "All"
            case .onThisMac: "On this Mac"
            case .inDrive: "In Drive"
            }
        }

        func takes(_ video: VideoRecord) -> Bool {
            switch self {
            case .all: true
            case .onThisMac: video.isLocal
            case .inDrive: video.driveFileID != nil
            }
        }
    }

    /// Every typed word is in the file name, its type or one of its people.
    static func matches(_ video: VideoRecord, people: Set<String>, search: String) -> Bool {
        let words = search.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        guard !words.isEmpty else { return true }
        let text = fold(([video.filename, video.type?.label ?? ""] + people).joined(separator: " "))
        return words.allSatisfy(text.contains)
    }

    /// The names behind a video's `person:` tags, as People shows them.
    static func names(_ tags: Set<String>, people: [String: String]) -> Set<String> {
        Set(tags.map { people[$0] ?? ($0.hasPrefix("person:") ? String($0.dropFirst(7)) : $0) })
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// What is left out of the list, and why; nil when nothing is.
    static func hiddenLine(_ count: Int) -> String? {
        count == 0 ? nil : count == 1 ? "1 more is not on this Mac and was never uploaded to Drive."
            : "\(count) more are not on this Mac and were never uploaded to Drive."
    }

    struct Status: Equatable, Sendable {
        enum Tone: Sendable { case ready, attention, working }
        var text: String
        var tone: Tone
    }

    /// The step chips in a few words, for when they do not fit.
    static func status(type: VideoType?, chips: [AnalysisStepPresentation.Chip], sceneCount: Int) -> Status {
        if let running = chips.first(where: { $0.state == .running }) { return Status(text: running.title, tone: .working) }
        if type == nil { return Status(text: "Choose a type", tone: .attention) }
        let missing = chips.filter { $0.state == .missing }.count
        if missing > 0, missing == chips.count { return Status(text: "Not analyzed", tone: .attention) }
        if missing > 0 { return Status(text: missing == 1 ? "1 step missing" : "\(missing) steps missing", tone: .attention) }
        if chips.contains(where: { $0.state == .outdated }) { return Status(text: "Needs an update", tone: .attention) }
        return Status(text: "Ready" + (sceneCount > 0 ? " · \(sceneCount) scene\(sceneCount == 1 ? "" : "s")" : ""), tone: .ready)
    }
}

/// Two projects with one name cannot be told apart in the project menu. Pure.
nonisolated enum ProjectNames {
    static func taken(_ name: String, in projects: [ProjectRecord], except id: Int64? = nil) -> ProjectRecord? {
        func fold(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        return projects.first { $0.id != id && fold($0.name) == fold(name) }
    }

    /// Asked instead of making or renaming right away.
    struct Question: Identifiable, Sendable {
        enum Action: Sendable { case create(videoIDs: [Int64]), rename(ProjectRecord) }
        let id = UUID()
        var name: String
        var existing: ProjectRecord
        var action: Action

        var message: String {
            "There is already a project named “\(existing.name)”" + (existing.archived ? ", in the archive." : ".")
        }
    }
}
