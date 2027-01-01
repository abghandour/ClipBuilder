import Foundation

/// What an export's card says: its title, where it was posted and how it
/// did, and which cards a filter and the find field show. Pure.
nonisolated enum ExportCard {
    /// "alice-rotina-de-atleta-en-34s-2.mp4" reads "Alice rotina de atleta (2)";
    /// "Alice - Timeline 3 - 12-30-26.mp4" reads "Alice - Timeline 3".
    static func title(filename: String, language: String? = nil) -> String {
        var name = (filename as NSString).deletingPathExtension
        var copy = ""
        if let match = name.firstMatch(of: /-\d+s(?:-(\d+))?$/) {
            copy = match.1.map { " (\($0))" } ?? ""
            name = String(name[..<match.range.lowerBound])
            if let suffix = LanguageTarget.fileSuffix(language, runIncludesDub: true), name.lowercased().hasSuffix("-" + suffix) {
                name = String(name.dropLast(suffix.count + 1))
            }
        } else if let match = name.firstMatch(of: /\ -\ \d{2}-\d{2}-\d{2}(?:\ (\d+))?$/) {
            copy = match.1.map { " (\($0))" } ?? ""
            name = String(name[..<match.range.lowerBound])
        }
        if !name.contains(" ") { name = name.replacing(/[-_]+/, with: " ") }
        name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return filename }
        return name.prefix(1).uppercased() + name.dropFirst() + copy
    }

    /// "Dec 30", with the year once it is another one. `sqlite` is UTC.
    static func day(_ sqlite: String?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let sqlite, let date = date(sqlite) else { return nil }
        return day(date, now: now, calendar: calendar)
    }

    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        var style = Date.FormatStyle(timeZone: calendar.timeZone).month(.abbreviated).day()
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
        return date.formatted(style)
    }

    private static func date(_ sqlite: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: sqlite)
    }

    // MARK: Posts

    enum Status: Equatable, Sendable {
        case scheduled(ScheduledPost.Platform, Date)
        /// Nil date: posted before the app kept it.
        case posted(ScheduledPost.Platform, Date?)
        case notPosted
    }

    static func status(videoID: Int64, instagramMediaID: String?, posted: [PostedReel],
                       waiting: [(platform: ScheduledPost.Platform, dueAt: Date)]) -> Status {
        if let next = waiting.min(by: { $0.dueAt < $1.dueAt }) { return .scheduled(next.platform, next.dueAt) }
        if let post = posted.filter({ $0.videoID == videoID }).max(by: { ($0.postedAt ?? .distantPast) < ($1.postedAt ?? .distantPast) }) {
            return .posted(post.platform, post.postedAt)
        }
        return instagramMediaID == nil ? .notPosted : .posted(.instagram, nil)
    }

    /// The usual views of this account's posted reels; nil under five, where
    /// one reel would be compared with itself.
    static func usualViews(_ stats: [IGStats]) -> Double? {
        let views = stats.compactMap(\.views).filter { $0 > 0 }.sorted()
        guard views.count >= 5 else { return nil }
        let middle = views.count / 2
        return views.count.isMultiple(of: 2) ? Double(views[middle - 1] + views[middle]) / 2 : Double(views[middle])
    }

    /// "8,041 views · 2.3x your usual"; nil without numbers.
    static func result(_ stats: IGStats?, usual: Double?) -> String? {
        guard let views = stats?.views, views > 0 else { return nil }
        var text = "\(views.formatted()) view\(views == 1 ? "" : "s")"
        if let usual, usual > 0 {
            text += " · \((Double(views) / usual).formatted(.number.precision(.fractionLength(1))))x your usual"
        }
        return text
    }

    // MARK: Filter and find

    enum Filter: String, CaseIterable, Sendable {
        case all = "All", toPost = "To post", posted = "Posted"

        func shows(_ statuses: [Status]) -> Bool {
            switch self {
            case .all: true
            case .toPost: statuses.allSatisfy { $0 == .notPosted }
            case .posted: statuses.contains { if case .posted = $0 { true } else { false } }
            }
        }
    }

    /// Every word typed is somewhere in the title, file name or post text;
    /// accents and capitals do not matter.
    static func matches(_ query: String, in texts: [String]) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        return words.allSatisfy { word in
            texts.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}
