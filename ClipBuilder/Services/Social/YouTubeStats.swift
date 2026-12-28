import Foundation

/// One of the channel's videos with its numbers to date. Nil where YouTube
/// gives none, for example hidden likes.
nonisolated struct YouTubeVideo: Codable, Sendable, Identifiable, Hashable {
    enum Shown: String, Codable, Sendable { case isPublic, unlisted, isPrivate, scheduled }

    var id: String
    var title: String
    var publishedAt: Date?
    /// Set while YouTube holds the video back until this time.
    var goesPublicAt: Date?
    var thumbnail: URL?
    var shown: Shown
    var duration: Double?
    var views: Int?
    var likes: Int?
    var comments: Int?

    var link: URL? { URL(string: YouTubePublishTarget.link(id)) }
    var date: Date? { goesPublicAt ?? publishedAt }
}

nonisolated struct YouTubeChannelStats: Codable, Sendable, Equatable {
    var id: String
    var title: String
    var createdAt: Date?
    /// Nil when the channel hides it.
    var subscribers: Int?
    var views: Int?
    var videoCount: Int?
}

/// A channel's own Analytics numbers for one period.
nonisolated struct YouTubeReport: Codable, Sendable, Equatable {
    struct Day: Codable, Sendable, Equatable, Identifiable {
        /// YYYY-MM-DD, YouTube's Pacific-time day.
        var day: String
        var views = 0, minutesWatched = 0, likes = 0, comments = 0, shares = 0
        var subscribersGained = 0, subscribersLost = 0
        var id: String { day }
        var date: Date? { ReportDates.date(fromDayKey: day) }
    }
    struct Totals: Codable, Sendable, Equatable {
        var views: Int?, minutesWatched: Int?, averageViewSeconds: Double?
        var likes: Int?, comments: Int?, shares: Int?, subscribersGained: Int?, subscribersLost: Int?
    }
    struct TopVideo: Codable, Sendable, Equatable, Identifiable {
        var id: String
        var title: String?
        var views = 0, minutesWatched = 0, likes = 0, comments = 0, shares = 0
    }

    var fetchedAt: Date
    var totals = Totals()
    var days: [Day] = []
    var top: [TopVideo] = []

    var covered: SocialCoverage? {
        guard let first = days.first?.date, let last = days.last?.date else { return nil }
        return SocialCoverage(from: first, to: last, zone: "Pacific time")
    }
}

/// The dates a set of numbers really covers.
nonisolated struct SocialCoverage: Sendable, Equatable {
    var from: Date
    var to: Date
    var zone: String

    var text: String {
        var style = Date.IntervalFormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = ReportDates.calendar.timeZone
        return (from == to ? from.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: style.timeZone))
                : (from..<to).formatted(style)) + ", \(zone)"
    }
}

nonisolated enum YouTubeAnalyticsRange {
    /// First and last day to ask for, in YouTube's Pacific-time days.
    static func days(_ period: ReportPeriod, channelCreated: Date?, now: Date) -> (from: String, to: String) {
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func key(_ date: Date) -> String {
            let parts = pacific.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        }
        let today = key(now)
        func back(_ days: Int) -> String { key(pacific.date(byAdding: .day, value: -days, to: now)!) }
        switch period {
        case .last7: return (back(6), today)
        case .last30: return (back(29), today)
        case .monthToDate: return (today.prefix(8) + "01", today)
        case .month(let year, let month):
            let first = pacific.date(from: DateComponents(year: year, month: month, day: 1, hour: 12))!
            let last = pacific.date(byAdding: DateComponents(month: 1, day: -1), to: first)!
            return (key(first), min(key(last), today))
        // YouTube opened in 2005; no channel is older.
        case .allTime: return (channelCreated.map(key) ?? "2005-02-14", today)
        }
    }
}

nonisolated extension YouTubeClient {
    /// For reading numbers: nothing is left in the shared web cache.
    static func reader(auth: GoogleDriveAuth, profile: String) -> YouTubeClient {
        YouTubeClient(auth: auth, profile: profile, transport: URLSessionDriveTransport(session: readerSession))
    }
    private static let readerSession = URLSession(configuration: .ephemeral)

    /// The channel's numbers and its newest videos.
    func library(limit: Int = 200) async throws -> (channel: YouTubeChannelStats, videos: [YouTubeVideo]) {
        let answer = try await call("GET", "channels", query: ["part": "snippet,statistics,contentDetails", "mine": "true"])
        guard let item = (answer["items"] as? [[String: Any]])?.first, let id = item["id"] as? String else {
            throw YouTubeError.noChannel
        }
        let snippet = item["snippet"] as? [String: Any], statistics = item["statistics"] as? [String: Any]
        let channel = YouTubeChannelStats(
            id: id, title: snippet?["title"] as? String ?? id, createdAt: Self.date(snippet?["publishedAt"]),
            subscribers: statistics?["hiddenSubscriberCount"] as? Bool == true ? nil : Self.count(statistics?["subscriberCount"]),
            views: Self.count(statistics?["viewCount"]), videoCount: Self.count(statistics?["videoCount"]))
        let playlists = (item["contentDetails"] as? [String: Any])?["relatedPlaylists"] as? [String: Any]
        guard let uploads = playlists?["uploads"] as? String, !uploads.isEmpty else { return (channel, []) }

        var ids: [String] = [], page: String?
        repeat {
            var query = ["part": "contentDetails", "playlistId": uploads, "maxResults": "50"]
            query["pageToken"] = page
            let list: [String: Any]
            do {
                list = try await call("GET", "playlistItems", query: query)
            } catch YouTubeError.api where ids.isEmpty && channel.videoCount ?? 0 == 0 {
                // A channel that never uploaded has no such playlist.
                return (channel, [])
            }
            ids += (list["items"] as? [[String: Any]] ?? []).compactMap {
                ($0["contentDetails"] as? [String: Any])?["videoId"] as? String
            }
            page = list["nextPageToken"] as? String
        } while page != nil && ids.count < limit
        return (channel, try await videos(Array(ids.prefix(limit))))
    }

    /// In the order asked for; videos that no longer exist are left out.
    func videos(_ ids: [String]) async throws -> [YouTubeVideo] {
        var found: [String: YouTubeVideo] = [:]
        for start in stride(from: 0, to: ids.count, by: 50) {
            let batch = ids[start..<min(start + 50, ids.count)].joined(separator: ",")
            let answer = try await call("GET", "videos", query: ["part": "snippet,status,statistics,contentDetails", "id": batch])
            for item in answer["items"] as? [[String: Any]] ?? [] {
                if let video = Self.video(item) { found[video.id] = video }
            }
        }
        return ids.compactMap { found.removeValue(forKey: $0) }
    }

    func report(_ period: ReportPeriod, channelCreated: Date?, now: Date = Date()) async throws -> YouTubeReport {
        let range = YouTubeAnalyticsRange.days(period, channelCreated: channelCreated, now: now)
        let counts = "views,estimatedMinutesWatched,likes,comments,shares"
        func ask(_ extra: [String: String]) async throws -> [[String: Any]] {
            var query = ["ids": "channel==MINE", "startDate": range.from, "endDate": range.to]
            query.merge(extra) { $1 }
            let answer = try await call("GET", "reports", query: query, base: "https://youtubeanalytics.googleapis.com/v2/")
            let names = (answer["columnHeaders"] as? [[String: Any]] ?? []).map { $0["name"] as? String ?? "" }
            return (answer["rows"] as? [[Any]] ?? []).map { row in
                Dictionary(zip(names, row), uniquingKeysWith: { $1 })
            }
        }
        var report = YouTubeReport(fetchedAt: now)
        let all = counts + ",subscribersGained,subscribersLost"
        report.days = try await ask(["metrics": all, "dimensions": "day", "sort": "day"]).compactMap { row in
            guard let day = row["day"] as? String else { return nil }
            func value(_ name: String) -> Int { Self.count(row[name]) ?? 0 }
            return .init(day: day, views: value("views"), minutesWatched: value("estimatedMinutesWatched"), likes: value("likes"),
                         comments: value("comments"), shares: value("shares"),
                         subscribersGained: value("subscribersGained"), subscribersLost: value("subscribersLost"))
        }
        // No rows at all is "nothing yet", which is not the same as zero.
        if let row = try await ask(["metrics": all + ",averageViewDuration"]).first {
            report.totals = .init(views: Self.count(row["views"]), minutesWatched: Self.count(row["estimatedMinutesWatched"]),
                                  averageViewSeconds: (row["averageViewDuration"] as? NSNumber)?.doubleValue,
                                  likes: Self.count(row["likes"]), comments: Self.count(row["comments"]),
                                  shares: Self.count(row["shares"]), subscribersGained: Self.count(row["subscribersGained"]),
                                  subscribersLost: Self.count(row["subscribersLost"]))
        }
        report.top = try await ask(["metrics": counts, "dimensions": "video", "sort": "-views", "maxResults": "10"]).compactMap { row in
            guard let id = row["video"] as? String else { return nil }
            func value(_ name: String) -> Int { Self.count(row[name]) ?? 0 }
            return .init(id: id, views: value("views"), minutesWatched: value("estimatedMinutesWatched"),
                         likes: value("likes"), comments: value("comments"), shares: value("shares"))
        }
        if !report.top.isEmpty {
            let titles = Dictionary(try await videos(report.top.map(\.id)).map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
            for index in report.top.indices { report.top[index].title = titles[report.top[index].id] }
        }
        return report
    }

    static func video(_ item: [String: Any]) -> YouTubeVideo? {
        guard let id = item["id"] as? String else { return nil }
        let snippet = item["snippet"] as? [String: Any] ?? [:]
        let statistics = item["statistics"] as? [String: Any] ?? [:]
        let thumbnails = snippet["thumbnails"] as? [String: Any] ?? [:]
        let thumbnail = ["medium", "high", "default"].lazy.compactMap { (thumbnails[$0] as? [String: Any])?["url"] as? String }.first
        var video = YouTubeVideo(
            id: id, title: snippet["title"] as? String ?? id, publishedAt: date(snippet["publishedAt"]),
            thumbnail: thumbnail.flatMap(URL.init(string:)), shown: .isPrivate,
            duration: ((item["contentDetails"] as? [String: Any])?["duration"] as? String).flatMap(seconds),
            views: count(statistics["viewCount"]), likes: count(statistics["likeCount"]), comments: count(statistics["commentCount"]))
        switch visibility(item["status"] as? [String: Any] ?? [:]) {
        case .isPublic: video.shown = .isPublic
        case .unlisted: video.shown = .unlisted
        case .isPrivate: video.shown = .isPrivate
        case .scheduled(let date): video.shown = .scheduled; video.goesPublicAt = date
        }
        return video
    }

    /// YouTube sends counts as text in one API and as numbers in the other.
    private static func count(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text) }
        return (value as? NSNumber).map { Int($0.doubleValue.rounded()) }
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    /// "PT1H2M3S", with days in front for very long ones.
    static func seconds(_ text: String) -> Double? {
        guard text.hasPrefix("P") else { return nil }
        var total = 0.0, digits = ""
        let units: [Character: Double] = ["D": 86400, "H": 3600, "M": 60, "S": 1]
        for character in text.dropFirst() {
            if let unit = units[character] { total += (Double(digits) ?? 0) * unit; digits = "" }
            else if character != "T" { digits.append(character) }
        }
        return total
    }
}
