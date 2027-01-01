import Foundation

/// How old a report's numbers are, and its advice in plain sentences. Pure.
nonisolated enum ReportFreshness {
    /// Numbers this recent need no warning: Instagram itself lags a day or two.
    static let fresh: TimeInterval = 3 * 86400

    /// The last moment anything is known of: the last refresh, or the newest
    /// saved follower count or post (imported history has no refresh).
    static func known(through inputs: IGReportInputs) -> Date? {
        ([inputs.syncState["last_report_sync_at"].flatMap(Database.parseISODate)]
            + [inputs.snapshots.last.flatMap { ReportDates.date(fromDayKey: $0.date) }, inputs.media.compactMap(\.postedAt).max()])
            .compactMap { $0 }.max()
    }

    /// Nothing is known of a window that began after the numbers stop: its
    /// zeros would be made up.
    static func isUnknown(since: Date?, through: Date?) -> Bool {
        guard let since, let through else { return through == nil }
        return through < since
    }

    static func isOld(_ through: Date?, period: ReportPeriod, now: Date) -> Bool {
        // A month that is over is complete once it was read after its end.
        let end = min(period.range(now: now).until ?? now, now)
        return through.map { end.timeIntervalSince($0) > fresh } ?? false
    }

    /// "September 4", with the year once it is another one.
    static func day(_ date: Date, now: Date) -> String {
        let calendar = ReportDates.calendar
        var style = Date.FormatStyle(timeZone: calendar.timeZone).month(.wide).day()
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
        return date.formatted(style)
    }

    // MARK: Advice

    /// The measured traits ("length: median 24s (12–40s)") as sentences that
    /// say what to do; the ones nobody can act on are left out.
    static func advice(_ traits: [String]) -> [String] {
        traits.compactMap { trait in
            guard let colon = trait.firstIndex(of: ":") else { return nil }
            let value = trait[trait.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch trait[..<colon] {
            case "hooks":
                guard let match = value.firstMatch(of: /^(.+?) \((\d+) of (\d+)\)/) else { return nil }
                let hook = match.1.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").lowercased()
                return "Open with \(hook.hasSuffix("s") ? "" : "aeiou".contains(hook.prefix(1)) ? "an " : "a ")\(hook): \(match.2) of your \(match.3) best reels do."
            case "length":
                guard let match = value.firstMatch(of: /median (\d+)s/) else { return nil }
                return "Keep it around \(match.1) seconds, like your best reels."
            case "cut cadence":
                guard let match = value.firstMatch(of: /median (\d+) cuts/), let cuts = Int(match.1) else { return nil }
                guard cuts > 0 else { return "Keep it in one shot, like your best reels." }
                let seconds = Int((60 / Double(cuts)).rounded())
                return seconds < 1 ? "Cut more than once a second, like your best reels."
                    : "Change the picture about every \(seconds == 1 ? "second" : "\(seconds) seconds"), like your best reels."
            default: return nil
            }
        }
    }
}
