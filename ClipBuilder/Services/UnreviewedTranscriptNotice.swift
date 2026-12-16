import Foundation

/// What the unreviewed-transcript warning says before a Generate
/// (docs/Talking-Head-Plan.md, 2d and 3c). Pure: the caller reads the review
/// states off the main actor and decides here whether to warn. Only the
/// languages whose words reach the output count: the spoken language when
/// captions are on or any dub is chosen, and each dub language's translation.
/// One video lists a line per language; several are grouped by language.
nonisolated enum UnreviewedTranscriptNotice {
    struct Line: Equatable, Sendable {
        /// The language code as asked for (a dub target) or as the rows store it.
        var code: String
        var isOriginal: Bool
        var state: TranscriptReview.State
    }

    /// One video's counted languages.
    struct Entry: Equatable, Sendable {
        var videoID: Int64
        var name: String
        var lines: [Line]
    }

    /// Video names listed under one language before "and N more".
    static let namesPerLanguage = 5

    static let message = "Captions and dubs will use the AI's wording as is. You can still check voices and timing in Dub Review."

    /// One line per counted language, the spoken language first.
    static func lines(states: [TranscriptReview.Language: TranscriptReview.State],
                      captions: Bool, dubLanguages: [String]) -> [Line] {
        var lines: [Line] = []
        let dubs = dubLanguages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if captions || !dubs.isEmpty {
            if let spoken = states.first(where: { !$0.key.isTranslation }) {
                lines.append(Line(code: spoken.key.code, isOriginal: true, state: spoken.value))
            } else {
                lines.append(Line(code: "", isOriginal: true, state: .missing))
            }
        }
        for code in dubs {
            // A dub in the spoken language needs no translation.
            if let resolved = TranscriptReview.resolve(code, among: states.keys) {
                guard resolved.isTranslation else { continue }
                lines.append(Line(code: code, isOriginal: false, state: states[resolved] ?? .missing))
            } else {
                lines.append(Line(code: code, isOriginal: false, state: .missing))
            }
        }
        var seen = Set<String>()
        return lines.filter { seen.insert("\($0.isOriginal)|\($0.code.lowercased())").inserted }
    }

    /// Warn only when the warning is on and a counted language is not reviewed.
    static func shouldWarn(_ lines: [Line], enabled: Bool) -> Bool {
        enabled && lines.contains { $0.state != .reviewed }
    }

    static func name(of line: Line) -> String {
        let base = line.code.isEmpty ? "Transcript" : DubLanguageChoices.name(line.code)
        return line.isOriginal && !line.code.isEmpty ? "\(base) (original)" : base
    }

    static func stateText(_ line: Line) -> String {
        switch line.state {
        case .reviewed: "reviewed"
        case .changedSinceReview: "changed since review"
        case .notReviewed: "not reviewed"
        case .missing: line.isOriginal ? "not transcribed yet" : "not translated yet"
        }
    }

    /// "English (original): reviewed · Spanish: not translated yet".
    static func summary(_ lines: [Line]) -> String {
        lines.map { "\(name(of: $0)): \(stateText($0))" }.joined(separator: " · ")
    }

    /// The languages the transcript editor opens on: those not reviewed.
    static func focusLanguages(_ lines: [Line]) -> [String] {
        lines.filter { $0.state != .reviewed && !$0.code.isEmpty }.map(\.code)
    }

    // MARK: Several videos

    static func shouldWarn(_ entries: [Entry], enabled: Bool) -> Bool {
        enabled && entries.contains { shouldWarn($0.lines, enabled: true) }
    }

    /// The first video with a language that is not reviewed: the one the
    /// transcript editor opens on.
    static func firstUnreviewed(_ entries: [Entry]) -> Entry? {
        entries.first { shouldWarn($0.lines, enabled: true) }
    }

    /// One video: "clip.mov: English (original): reviewed · Spanish: not
    /// reviewed". Several: a line per language that is not reviewed
    /// everywhere, naming up to `namesPerLanguage` videos with their state,
    /// then "and N more". Originals are one group whatever each speaks.
    static func summary(_ entries: [Entry], namesPerLanguage limit: Int = namesPerLanguage) -> String {
        if entries.count == 1, let entry = entries.first {
            return "\(entry.name): \(summary(entry.lines))"
        }
        struct Group { var title: String; var codes: Set<String>; var open: [(name: String, line: Line)] }
        var order: [String] = []
        var groups: [String: Group] = [:]
        for entry in entries {
            for line in entry.lines {
                let key = line.isOriginal ? "original" : "dub:" + line.code.lowercased()
                if groups[key] == nil {
                    order.append(key)
                    groups[key] = Group(title: name(of: line), codes: [], open: [])
                }
                groups[key]?.codes.insert(ProjectLanguageResolver.languageCode(line.code).lowercased())
                if line.state != .reviewed { groups[key]?.open.append((entry.name, line)) }
            }
        }
        return order.compactMap { key -> String? in
            guard let group = groups[key], !group.open.isEmpty else { return nil }
            // Originals in several spoken languages are just "Original".
            let title = key == "original" && (group.codes.count != 1 || group.codes.contains("")) ? "Original" : group.title
            let shown = group.open.prefix(max(1, limit)).map { "\($0.name) (\(stateText($0.line)))" }
            let more = group.open.count - shown.count
            return "\(title): " + shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
        }.joined(separator: "\n")
    }
}

// MARK: Dubbing runs (docs/Nano-Steps-Plan.md, point 5)

extension UnreviewedTranscriptNotice {
    /// The alert before a wizard Generate that dubs: it names one language
    /// at a time, the first not reviewed (the spoken language first).
    struct DubPrompt: Equatable, Sendable {
        /// The language the buttons name; empty for an original whose code is unknown.
        var code: String
        var isOriginal: Bool
        /// "Spanish", "English".
        var languageName: String
        var title: String
        var message: String
        /// The video the Review button opens on.
        var videoID: Int64
        /// Skip [Language] is offered: a dub language, and not the only one left.
        var canSkip: Bool
    }

    /// The prompt for a dubbing run, or nil when every counted language is
    /// reviewed. `dubLanguages` are the dubs still in the run (after skips).
    static func dubPrompt(_ entries: [Entry], dubLanguages: [String],
                          namesPerLanguage limit: Int = namesPerLanguage) -> DubPrompt? {
        let dubs = LanguageTarget.cleaned(dubLanguages)
        let open = entries.flatMap { entry in entry.lines.filter { $0.state != .reviewed }.map { (entry, $0) } }
        // The spoken language first: the dubs are translated from it.
        guard let (entry, line) = open.first(where: { $0.1.isOriginal }) ?? open.first else { return nil }
        let language = line.code.isEmpty ? "original" : DubLanguageChoices.languageName(line.code)
        let sameLine: ((Entry, Line)) -> Bool = { pair in
            pair.1.isOriginal == line.isOriginal && (line.isOriginal || pair.1.code.caseInsensitiveCompare(line.code) == .orderedSame)
        }
        let group = open.filter(sameLine)
        let files = group.map(\.0)
        let noun = line.code.isEmpty ? "The transcript" : "The \(language) transcript"
        let title: String
        if files.count <= 1 {
            title = "\(noun) of “\(entry.name)” is \(phrase(line))"
        } else {
            // Originals in several spoken languages are named by none of them.
            let codes = Set(group.map { ProjectLanguageResolver.languageCode($0.1.code).lowercased() })
            let named = !line.code.isEmpty && codes.count == 1 && !codes.contains("")
            let plural = named ? "The \(language) transcripts" : "The transcripts"
            title = "\(plural) of \(files.count) files are not reviewed"
        }
        let missing = group.filter { $0.1.state == .missing }.count
        // "Missing" is said only of what is missing for every file named.
        let allMissing = missing == group.count
        var message: String
        if line.isOriginal {
            message = allMissing ? "There is no transcript to make the dub from yet."
                : "The captions and every dub are made from \(files.count > 1 ? "them" : "it") as the AI heard \(files.count > 1 ? "them" : "it")."
            if !allMissing, missing > 0 { message += " Some are not transcribed yet." }
        } else {
            message = allMissing ? "The dub would be translated as it is made, with nobody checking it."
                : "The dub speaks it as the AI translated it."
            if !allMissing, missing > 0 { message += " Some are not translated yet." }
        }
        if files.count > 1 {
            let shown = files.prefix(max(1, limit)).map(\.name)
            let more = files.count - shown.count
            message += "\n" + shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "") + "."
        } else {
            // What else the run uses, and whether it is reviewed.
            let rest = entry.lines.filter { $0 != line }
            let reviewed = rest.filter { $0.state == .reviewed }.map { $0.code.isEmpty ? "The original" : DubLanguageChoices.languageName($0.code) }
            if !reviewed.isEmpty {
                message += " \(ListFormatter.localizedString(byJoining: reviewed)) \(reviewed.count == 1 ? "is" : "are") reviewed."
            }
        }
        let canSkip = !line.isOriginal && dubs.count > 1
            && dubs.contains { $0.caseInsensitiveCompare(line.code) == .orderedSame }
        return DubPrompt(code: line.code, isOriginal: line.isOriginal, languageName: language,
                         title: title, message: message, videoID: entry.videoID, canSkip: canSkip)
    }

    private static func phrase(_ line: Line) -> String {
        switch line.state {
        case .reviewed: "reviewed"
        case .changedSinceReview: "changed since it was reviewed"
        case .notReviewed: "not reviewed"
        case .missing: line.isOriginal ? "not transcribed yet" : "not translated yet"
        }
    }

    /// The run without one dub language: its lines leave every entry.
    static func skipping(_ code: String, in entries: [Entry]) -> [Entry] {
        entries.map { entry in
            var entry = entry
            entry.lines.removeAll { !$0.isOriginal && $0.code.caseInsensitiveCompare(code) == .orderedSame }
            return entry
        }
    }

    /// The dub languages left once `skipped` are taken out.
    static func remaining(_ dubLanguages: [String], skipping skipped: Set<String>) -> [String] {
        let lowered = Set(skipped.map { $0.lowercased() })
        return LanguageTarget.cleaned(dubLanguages).filter { !lowered.contains($0.lowercased()) }
    }

    /// The targets to render once `skipped` dub languages are taken out of
    /// what was asked (`requested`, nil for every language of the run).
    /// Nothing skipped keeps the request as it was.
    static func targets(requested: [LanguageTarget]?, allDubs: [String], skipping skipped: Set<String>) -> [LanguageTarget]? {
        guard !skipped.isEmpty else { return requested }
        let lowered = Set(skipped.map { $0.lowercased() })
        let asked = requested ?? ([.native] + LanguageTarget.cleaned(allDubs).map { .dub($0) })
        return asked.filter { target in
            guard let code = target.dubLanguage else { return true }
            return !lowered.contains(code.lowercased())
        }
    }
}
