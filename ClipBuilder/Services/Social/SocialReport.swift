import Foundation

/// One account's numbers for a period, as its platform gives them. Nil is
/// "not known" and is never shown as zero.
nonisolated struct SocialColumn: Sendable, Equatable, Identifiable {
    var id: String
    var platform: ScheduledPost.Platform
    var name: String
    var views: Int?, likes: Int?, comments: Int?, shares: Int?
    /// Followers or subscribers today.
    var audience: Int?
    var posts: Int?
    /// The dates the numbers really cover.
    var coverage: String?
    var dailyViews: [InstagramReport.DatedValue] = []
    var problem: String?
    /// Why these numbers do not belong in a total for the period.
    var leftOut: String?

    /// Numbers may lag a few days; a week behind they are another period's.
    private static func outdated(_ last: Date, _ period: ReportPeriod, now: Date) -> String? {
        let end = min(period.range(now: now).until ?? now, now)
        guard end.timeIntervalSince(last) > 8 * 86400 else { return nil }
        let day = last.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: ReportDates.calendar.timeZone))
        return "Not in the total: these numbers end \(day)."
    }

    static func instagram(_ inputs: IGReportInputs, period: ReportPeriod, now: Date = Date()) -> SocialColumn {
        let account = inputs.account
        var column = SocialColumn(id: "instagram:\(account.username)", platform: .instagram, name: "@\(account.username)")
        column.audience = inputs.snapshots.last { $0.followers != nil }?.followers ?? account.followers
        let resolved = InstagramReportBuilder.accountInsights(inputs.accountInsights, period: period, now: now)
        func total(_ metric: String) -> Int? { resolved.total(metric).map { Int($0.rounded()) } }
        column.views = total("views")
        column.likes = total("likes")
        column.comments = total("comments")
        column.shares = total("shares")
        guard inputs.syncState["last_report_sync_at"] != nil || !inputs.media.isEmpty else {
            column.problem = "No numbers yet. Refresh this account in Instagram → Reports."
            return column
        }
        column.posts = inputs.media.count { !$0.isStory && period.contains($0.postedAt, now: now) }
        guard resolved.isDaily else {
            column.coverage = resolved.note
            if let end = resolved.windowEnd.flatMap(ReportDates.date(fromDayKey:)) {
                column.leftOut = switch period {
                case .last7, .monthToDate, .allTime: "Not in the total: Instagram only has a 28- or 30-day number here."
                case .last30, .month: outdated(end, period, now: now)
                }
            }
            return column
        }
        let (since, until) = period.range(now: now)
        let rows = inputs.accountInsights.filter { row in
            guard row.period == "day", row.metric != "follower_count", let date = ReportDates.date(fromDayKey: row.endDate) else { return false }
            return since.map { date >= $0 } ?? true && until.map { date < $0 } ?? true
        }
        let dates = Set(rows.map(\.endDate)).compactMap(ReportDates.date(fromDayKey:)).sorted()
        if let first = dates.first, let last = dates.last {
            column.coverage = SocialCoverage(from: first, to: last, zone: "UTC").text
            column.leftOut = outdated(last, period, now: now)
        }
        // Older days may only have the numbers split by content type.
        let views = Dictionary(grouping: rows.filter { $0.metric == "views" }, by: \.endDate)
        column.dailyViews = views.compactMap { day, rows in
            let plain = rows.filter(\.dimension.isEmpty)
            let counted = plain.isEmpty ? rows.filter { $0.dimension == "media_product_type" } : plain
            guard !counted.isEmpty, let date = ReportDates.date(fromDayKey: day) else { return nil }
            return .init(date: date, value: counted.reduce(0) { $0 + $1.value })
        }.sorted { $0.date < $1.date }
        return column
    }

    static func youTube(channel: YouTubeChannel, cache: YouTubeCache?, period: ReportPeriod, problem: String?,
                        now: Date = Date()) -> SocialColumn {
        var column = SocialColumn(id: "youtube:\(channel.id)", platform: .youtube, name: channel.title)
        column.problem = problem
        guard let cache else { return column }
        column.audience = cache.channel.subscribers
        column.posts = cache.videos.count { $0.shown == .isPublic && period.contains($0.publishedAt, now: now) }
        guard let report = cache.reports[period.id] else { return column }
        column.views = report.totals.views
        column.likes = report.totals.likes
        column.comments = report.totals.comments
        column.shares = report.totals.shares
        column.leftOut = report.covered.flatMap { outdated($0.to, period, now: now) }
        column.coverage = report.covered?.text ?? "YouTube has no numbers for these dates yet"
        column.dailyViews = report.days.compactMap { day in day.date.map { .init(date: $0, value: Double(day.views)) } }
        return column
    }
}

/// Numbers of several accounts added up. Clip Builder's own sum, kept apart
/// from the platforms' numbers: YouTube's API terms do not allow it, and the
/// user chose to have it (docs/Social-Menu-Plan.md, December 27, 2026).
/// Delete this type and `SocialTotalsCard` to take it out.
nonisolated struct SocialTotal: Sendable, Equatable, Identifiable {
    var label: String
    var value: Int?
    /// Accounts whose number is not known, or left out, and so not in the sum.
    var missing: [String]
    var id: String { label }

    static func all(_ columns: [SocialColumn]) -> [SocialTotal] {
        func sum(_ label: String, _ value: (SocialColumn) -> Int?) -> SocialTotal {
            func number(_ column: SocialColumn) -> Int? { column.leftOut == nil ? value(column) : nil }
            let known = columns.compactMap(number)
            return SocialTotal(label: label, value: known.isEmpty ? nil : known.reduce(0, +),
                               missing: columns.filter { number($0) == nil }.map { "\($0.name) (\($0.platform.name))" })
        }
        return [sum("Views", \.views), sum("Likes", \.likes), sum("Comments", \.comments), sum("Shares", \.shares)]
    }
}

/// One export on more than one platform, with each one's numbers to date.
nonisolated struct SocialPair: Sendable, Equatable, Identifiable {
    struct Side: Sendable, Equatable, Identifiable {
        var platform: ScheduledPost.Platform
        var mediaID: String
        var accountName: String?
        var link: URL?
        var views: Int?, likes: Int?, comments: Int?, shares: Int?
        var id: String { platform.rawValue + mediaID }
    }
    var videoID: Int64
    var title: String
    var sides: [Side]
    var id: Int64 { videoID }

    static func pairs(_ posted: [PostedReel], instagram: [IGReportMediaRow], youTube: [YouTubeVideo]) -> [SocialPair] {
        let reels = Dictionary(instagram.compactMap { row in row.mediaID.map { ($0, row) } }, uniquingKeysWith: { a, _ in a })
        let videos = Dictionary(youTube.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var order: [Int64] = [], grouped: [Int64: [PostedReel]] = [:]
        for post in posted {
            if grouped[post.videoID] == nil { order.append(post.videoID) }
            grouped[post.videoID, default: []].append(post)
        }
        return order.compactMap { id in
            guard let posts = grouped[id], Set(posts.map(\.platform)).count > 1 else { return nil }
            let sides = posts.sorted { $0.platform.rawValue < $1.platform.rawValue }.map { post in
                var side = Side(platform: post.platform, mediaID: post.mediaID, accountName: post.accountName)
                switch post.platform {
                case .instagram:
                    let row = reels[post.mediaID]
                    side.link = row?.permalinkURL
                    side.views = row?.views; side.likes = row?.likes; side.comments = row?.comments; side.shares = row?.shares
                case .youtube:
                    let video = videos[post.mediaID]
                    side.link = URL(string: YouTubePublishTarget.link(post.mediaID))
                    side.views = video?.views; side.likes = video?.likes; side.comments = video?.comments
                }
                return side
            }
            return SocialPair(videoID: id, title: posts[0].title, sides: sides)
        }
    }
}
