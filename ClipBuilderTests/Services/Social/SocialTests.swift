import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

nonisolated private final class FakeStats: DriveTransport {
    struct State {
        var asked: [URL] = []
        var refusal: [String: Any]?
        var waits = false
        var rows = true
        var signedOut = false
    }
    let state = Mutex(State())

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let (refusal, waits, hasRows, signedOut) = state.withLock { state in
            state.asked.append(url)
            nonisolated(unsafe) let refusal = state.refusal
            return (refusal, state.waits, state.rows, state.signedOut)
        }
        func query(_ name: String) -> String? { URLComponents(string: url.absoluteString)!.queryItems?.first { $0.name == name }?.value }
        var code = 200
        var answer: [String: Any] = [:]
        switch url.lastPathComponent {
        case "token" where signedOut:
            code = 400
            answer = ["error": "invalid_grant"]
        case "token": answer = ["access_token": "t", "expires_in": 3600]
        case "channels":
            if waits { try await Task.sleep(for: .milliseconds(200)) }
            answer = ["items": [["id": "UC1", "snippet": ["title": "Brand", "publishedAt": "2020-03-05T10:00:00Z"],
                                 "statistics": ["subscriberCount": "120", "viewCount": "9000", "videoCount": "2"],
                                 "contentDetails": ["relatedPlaylists": ["uploads": "UU1"]]]]]
        case "playlistItems":
            // Two pages.
            answer = query("pageToken") == nil
                ? ["items": [["contentDetails": ["videoId": "b"]]], "nextPageToken": "2"]
                : ["items": [["contentDetails": ["videoId": "a"]], ["contentDetails": ["videoId": "gone"]]]]
        case "videos":
            let all: [String: [String: Any]] = [
                "a": ["id": "a", "snippet": ["title": "First", "publishedAt": "2026-12-01T10:00:00Z"],
                      "status": ["privacyStatus": "public"], "contentDetails": ["duration": "PT1M5S"],
                      "statistics": ["viewCount": "50", "commentCount": "0"]],
                "b": ["id": "b", "snippet": ["title": "Second", "publishedAt": "2026-12-20T10:00:00Z"],
                      "status": ["privacyStatus": "private", "publishAt": "2027-01-04T00:29:01Z"],
                      "contentDetails": ["duration": "PT8S"], "statistics": ["viewCount": "0", "likeCount": "0"]],
            ]
            answer = ["items": query("id")!.split(separator: ",").compactMap { all[String($0)] }]
        case "reports":
            if let refusal {
                code = 403
                answer = ["error": refusal]
            } else if hasRows {
                let metrics = query("metrics")!.split(separator: ",").map(String.init)
                let names = (query("dimensions").map { [$0] } ?? []) + metrics
                func row(_ key: String?, _ value: Int) -> [Any] { (key.map { [$0] } ?? []) + metrics.map { _ in value } }
                answer["columnHeaders"] = names.map { ["name": $0] }
                answer["rows"] = switch query("dimensions") {
                case "day": [row("2026-12-01", 3), row("2026-12-02", 4)]
                case "video": [row("a", 7)]
                default: [row(nil, 7)]
                }
            } else {
                answer = ["columnHeaders": []]
            }
        default: code = 404
        }
        return (try JSONSerialization.data(withJSONObject: answer),
                HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }

    func client() throws -> YouTubeClient {
        let credentials = FakeDriveCredentials()
        try credentials.write(JSONEncoder().encode(DriveCredential(refreshToken: "r", issuedAt: .now, email: "e",
                                                                   channel: .init(id: "UC1", title: "Brand"))), profile: "P")
        let auth = GoogleDriveAuth(configuration: .init(clientID: "c", clientSecret: "s"), transport: self,
                                   credentials: credentials, grant: .youTube)
        return YouTubeClient(auth: auth, profile: "P", transport: self)
    }
}

@Suite("Social menu") @MainActor
struct SocialMenuTests {
    private func makeStore() -> AppStore {
        let profile = Fixtures.brand(name: "One"), settings = AppSettings()
        return AppStore(settings: settings, profiles: [profile], active: profile, ai: AIService(config: settings.ai))
    }

    @Test("Lists connected platforms, followed Instagram accounts and platforms with waiting posts")
    func listing() {
        #expect(SocialMenu().isEmpty && SocialMenu().sections.isEmpty)
        #expect(SocialMenu(instagramFollowed: true).sections == [.instagram, .instagramReports])
        #expect(SocialMenu().canConnectMore && SocialMenu(instagramConnected: true).canConnectMore)
        #expect(!SocialMenu(instagramConnected: true, youTubeConnected: true).canConnectMore)
        #expect(SocialMenu(instagramFollowed: true, instagramConnected: true, youTubeConnected: true).sections
            == [.socialReport, .instagram, .instagramReports, .instagramSchedule, .youTubePosts, .youTubeReports, .youTubeSchedule])
        #expect(SocialMenu(waiting: [.youtube]).sections == [.youTubeSchedule], "a signed-out platform's posts stay in reach")
    }

    @Test("A saved page that is no longer listed leads somewhere that is")
    func settling() {
        let youTube = SocialMenu(youTubeConnected: true)
        #expect(youTube.settled(SidebarSection.schedule.projectDestination) == .youTubeSchedule)
        #expect(youTube.settled(.instagram) == .sources)
        #expect(youTube.settled(.youTubePosts) == .youTubePosts)
        #expect(SocialMenu().settled(.scenes) == .scenes)
        #expect(SidebarSection.youTubePosts.menuTitle == "YouTube Posts" && SidebarSection.youTubePosts.title == "Posts")
    }

    @Test("Nothing is left before everything was read, and a Schedule emptied by the user stays open")
    func waitsForLoading() {
        let store = makeStore()
        store.selectedSection = .youTubePosts
        store.updateSocialMenu()
        #expect(store.selectedSection == .youTubePosts && !store.isSocialMenuReady)
        store.igAccounts = [IGAccountRecord(id: 1, username: "followed", kind: "public")]
        #expect(store.socialMenuNow.sections == [.instagram, .instagramReports])
    }

    @Test("Switched off, an Instagram account is hidden from the profile, not deleted")
    func hiddenAccounts() {
        let store = makeStore()
        let rows = [IGAccountRecord(id: 1, username: "One", kind: "own"), IGAccountRecord(id: 2, username: "two", kind: "own")]
        store.activeProfile.hiddenInstagramAccounts = ["one"]
        #expect(store.shownInstagramAccounts(rows).map(\.username) == ["two"])
        store.activeProfile.hiddenInstagramAccounts = nil
        #expect(store.shownInstagramAccounts(rows) == rows)
    }

    @Test("An expired or refused Instagram token asks to connect again")
    func instagramReconnect() {
        var connection = InstagramConnection(username: "a", igUserID: "1", tokenFlavor: "facebook")
        #expect(!connection.needsReconnect())
        connection.tokenExpiresAt = .now.addingTimeInterval(-1)
        #expect(connection.needsReconnect())
        connection.tokenExpiresAt = nil
        connection.refusedAt = .now
        #expect(connection.needsReconnect())
    }
}

@Suite("YouTube numbers")
struct YouTubeStatsTests {
    @Test("Reads every page of videos, with unknown numbers left unknown")
    func library() async throws {
        let (channel, videos) = try await FakeStats().client().library()
        #expect(channel.subscribers == 120 && channel.createdAt != nil)
        #expect(videos.map(\.id) == ["b", "a"])
        #expect(videos[0].shown == .scheduled && videos[0].goesPublicAt != nil && videos[0].likes == 0)
        #expect(videos[1].shown == .isPublic && videos[1].likes == nil && videos[1].comments == 0 && videos[1].duration == 65)
        #expect(YouTubeClient.seconds("P1DT2H") == 93600)
    }

    @Test("A report has totals, days and titled top videos; no rows is unknown, not zero")
    func report() async throws {
        let fake = FakeStats()
        let report = try await fake.client().report(.last30, channelCreated: nil)
        #expect(report.days.map(\.views) == [3, 4] && report.totals.views == 7 && report.totals.averageViewSeconds == 7)
        #expect(report.top.first?.title == "First")
        #expect(report.covered?.from == ReportDates.date(fromDayKey: "2026-12-01"))
        fake.state.withLock { $0.rows = false }
        let empty = try await fake.client().report(.last30, channelCreated: nil)
        #expect(empty.totals.views == nil && empty.covered == nil)
    }

    @Test("Analytics switched off or not allowed says so")
    func refusals() async throws {
        let fake = FakeStats()
        fake.state.withLock { $0.refusal = ["errors": [["reason": "accessNotConfigured"]], "message": "x"] }
        await #expect(throws: YouTubeError.analyticsOff) { try await fake.client().report(.last7, channelCreated: nil) }
        fake.state.withLock { $0.refusal = ["errors": [["reason": "insufficientPermissions"]], "message": "x"] }
        await #expect(throws: YouTubeError.analyticsNotAllowed) { try await fake.client().report(.last7, channelCreated: nil) }
    }

    @Test("Asks for whole Pacific-time days")
    func ranges() throws {
        // January 1, 2027, 05:00 UTC is still December 31 in California.
        let now = try Date("2027-01-01T05:00:00Z", strategy: .iso8601)
        func days(_ period: ReportPeriod) -> [String] {
            let range = YouTubeAnalyticsRange.days(period, channelCreated: try? Date("2020-03-05T10:00:00Z", strategy: .iso8601), now: now)
            return [range.from, range.to]
        }
        #expect(days(.last7) == ["2026-12-25", "2026-12-31"])
        #expect(days(.monthToDate) == ["2026-12-01", "2026-12-31"])
        #expect(days(.month(year: 2026, month: 2)) == ["2026-02-01", "2026-02-28"])
        #expect(days(.allTime) == ["2020-03-05", "2026-12-31"])
    }

    @Test("Stored numbers last 30 days and are swept for profiles nobody opens")
    func lifetime() async throws {
        let folder = try TempDirectory()
        let store = YouTubeCacheStore(folder: folder.url)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var cache = YouTubeCache(channel: .init(id: "UC1", title: "Brand"), videos: [], fetchedAt: now)
        cache.reports["last7"] = YouTubeReport(fetchedAt: now.addingTimeInterval(-YouTubeCache.lifetime))
        await store.save(cache, "P", ticket: store.ticket())
        #expect(await store.load("P", now: now)?.reports.isEmpty == true)
        await store.save(cache, "Q", ticket: store.ticket())
        await store.sweep(now: now.addingTimeInterval(YouTubeCache.lifetime))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
    }

    @Test("A save that comes after an erase or a newer save is dropped")
    func saveOrder() async throws {
        let folder = try TempDirectory()
        let store = YouTubeCacheStore(folder: folder.url)
        let old = YouTubeCache(channel: .init(id: "UC1", title: "Old"), videos: [], fetchedAt: .now)
        var new = old
        new.channel.title = "New"
        let first = store.ticket(), second = store.ticket()
        await store.save(new, "P", ticket: second)
        await store.save(old, "P", ticket: first)
        #expect(await store.load("P")?.channel.title == "New")
        let late = store.ticket()
        store.erase("P")
        await store.save(new, "P", ticket: late)
        #expect(await store.load("P") == nil)
    }

    @Test("Closing a profile hides its numbers, keeps its file, and drops an answer on its way") @MainActor
    func closed() async throws {
        let folder = try TempDirectory()
        let fake = FakeStats(), client = try fake.client()
        let store = YouTubeCacheStore(folder: folder.url)
        let library = YouTubeLibrary(store: store, client: { _ in client })
        await library.open(profile: "A", channelID: "UC1")
        fake.state.withLock { $0.waits = true }
        let refresh = Task { await library.refresh() }
        while !library.isLoading { await Task.yield() }
        library.close()
        await refresh.value
        #expect(library.cache == nil && !library.isLoading)
        #expect(await store.load("A")?.videos.count == 2)
    }

    @Test("A page that opens while another is still reading waits for the same answer") @MainActor
    func sharedRefresh() async throws {
        let folder = try TempDirectory()
        let fake = FakeStats(), client = try fake.client()
        fake.state.withLock { $0.waits = true }
        let library = YouTubeLibrary(store: YouTubeCacheStore(folder: folder.url), client: { _ in client })
        let left = Task { await library.open(profile: "P", channelID: "UC1") }
        while !library.isLoading { await Task.yield() }
        left.cancel()
        await library.open(profile: "P", channelID: "UC1")
        await library.loadReport(.last30)
        #expect(library.cache?.videos.count == 2 && library.report(.last30)?.totals.views == 7)
    }

    @Test("A refresh during the first read keeps the stored reports, and another channel's numbers never show") @MainActor
    func openingOrder() async throws {
        let folder = try TempDirectory()
        let fake = FakeStats(), client = try fake.client()
        let store = YouTubeCacheStore(folder: folder.url)
        var cache = YouTubeCache(channel: .init(id: "UC1", title: "Brand"), videos: [], fetchedAt: .now)
        cache.reports["last7"] = YouTubeReport(fetchedAt: .now)
        await store.save(cache, "P", ticket: store.ticket())
        let library = YouTubeLibrary(store: store, client: { _ in client })
        let opened = Task { await library.open(profile: "P", channelID: "UC1") }
        while library.profile != "P" { await Task.yield() }
        await library.refresh()
        await opened.value
        #expect(library.cache?.videos.count == 2 && library.report(.last7) != nil)

        cache.channel.id = "OLD"
        await store.save(cache, "Q", ticket: store.ticket())
        let left = Task { await library.open(profile: "Q", channelID: "UC1") }
        while library.profile != "Q" { await Task.yield() }
        left.cancel()
        await left.value
        #expect(library.cache?.channel.id != "OLD")
        #expect(await store.load("Q")?.channel.id != "OLD")
        await library.open(profile: "Q", channelID: "UC1")
        #expect(library.cache?.channel.id == "UC1" && library.report(.last7) == nil)
    }

    @Test("A sign-in Google refuses is reported to the account") @MainActor
    func refusedSignIn() async throws {
        let folder = try TempDirectory()
        let fake = FakeStats(), client = try fake.client()
        fake.state.withLock { $0.signedOut = true }
        let library = YouTubeLibrary(store: YouTubeCacheStore(folder: folder.url), client: { _ in client })
        var refused: [String] = []
        library.onRefused = { refused.append($0) }
        await library.open(profile: "P", channelID: "UC1")
        #expect(refused == ["P"] && library.cache == nil)
    }

    @Test("An erase while YouTube is still answering stays erased") @MainActor
    func eraseDuringRefresh() async throws {
        let folder = try TempDirectory()
        let fake = FakeStats(), client = try fake.client()
        let library = YouTubeLibrary(store: YouTubeCacheStore(folder: folder.url), client: { _ in client })
        await library.open(profile: "P", channelID: "UC1")
        #expect(library.cache?.videos.count == 2)
        fake.state.withLock { $0.waits = true }
        let refresh = Task { await library.refresh() }
        while !library.isLoading { await Task.yield() }
        library.erase(profile: "P")
        await refresh.value
        #expect(library.cache == nil && !library.isLoading)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
    }
}

@Suite("Social Report")
struct SocialReportTests {
    private static let now = ReportDates.date(fromDayKey: "2026-12-27")!.addingTimeInterval(3600)

    private func inputs(period: String, days: [String]) -> IGReportInputs {
        var inputs = IGReportInputs(account: IGAccountRecord(id: 1, username: "brand", kind: "own"))
        inputs.accountInsights = days.map {
            IGAccountInsightRow(metric: "views", period: period, dimension: "", breakdown: "", value: 10, endTime: "\($0)T00:00:00Z")
        }
        inputs.syncState["last_report_sync_at"] = "2026-12-27T00:00:00Z"
        return inputs
    }

    @Test("Instagram: single days give a chart and dates, a window total says what it is")
    func instagramColumn() {
        let daily = SocialColumn.instagram(inputs(period: "day", days: (20...26).map { "2026-12-\($0)" }), period: .last7, now: Self.now)
        #expect(daily.views == 60 && daily.dailyViews.count == 6 && daily.likes == nil, "the 20th is over seven days ago")
        #expect(daily.coverage?.contains("UTC") == true)
        let window = SocialColumn.instagram(inputs(period: "days_28", days: ["2026-12-27"]), period: .last30, now: Self.now)
        #expect(window.views == 10 && window.dailyViews.isEmpty && window.coverage?.contains("28-day") == true)
        #expect(window.leftOut == nil && daily.leftOut == nil)
        let old = SocialColumn.instagram(inputs(period: "days_28", days: ["2026-11-10"]), period: .last30, now: Self.now)
        #expect(old.views == 10 && old.leftOut?.contains("Nov 10, 2026") == true, "still shown, but not another period's total")
        #expect(SocialColumn.instagram(inputs(period: "days_28", days: ["2026-12-27"]), period: .last7, now: Self.now).leftOut != nil)
        var never = inputs(period: "day", days: [])
        never.syncState = [:]
        #expect(SocialColumn.instagram(never, period: .last7, now: Self.now).problem != nil)
    }

    @Test("Totals add what is known and name what is missing")
    func totals() {
        var instagram = SocialColumn(id: "i", platform: .instagram, name: "@brand")
        var youTube = SocialColumn(id: "y", platform: .youtube, name: "Brand")
        instagram.views = 10
        youTube.views = 5
        instagram.shares = 2
        let totals = SocialTotal.all([instagram, youTube])
        #expect(totals[0].value == 15 && totals[0].missing.isEmpty)
        #expect(totals[3].value == 2 && totals[3].missing == ["Brand (YouTube)"])
        instagram.leftOut = "old"
        #expect(SocialTotal.all([instagram, youTube])[0] == SocialTotal(label: "Views", value: 5, missing: ["@brand (Instagram)"]))
        #expect(totals[1].value == nil && totals[1].missing.count == 2)
    }

    @Test("Posts are kept per platform, survive a new post, and pair up")
    func pairs() async throws {
        let temp = try await TempDatabase()
        func export(_ name: String) async throws -> Int64 {
            try await temp.database.insertGeneratedVideo(path: "/tmp/\(name).mp4", duration: 8, timelineJSON: "{}",
                                                         wizardProvider: nil, wizardModel: nil)
        }
        let both = try await export("both"), one = try await export("one")
        let database = temp.database
        try await database.recordPostedReel(videoID: both, platform: .instagram, mediaID: "ig1", accountName: "brand", postedAt: Self.now)
        try await database.recordPostedReel(videoID: both, platform: .youtube, mediaID: "yt1", accountName: "Brand", postedAt: Self.now)
        try await database.recordPostedReel(videoID: both, platform: .youtube, mediaID: "yt1", accountName: nil, postedAt: nil)
        try await database.recordPostedReel(videoID: one, platform: .youtube, mediaID: "yt2", accountName: "Brand", postedAt: Self.now)
        try await database.recordPostedReel(videoID: 999, platform: .youtube, mediaID: "yt3", accountName: "Brand", postedAt: Self.now)
        let posted = try await database.fetchPostedReels()
        #expect(posted.count == 3 && posted.allSatisfy { $0.accountName != nil && $0.postedAt != nil })
        let video = YouTubeVideo(id: "yt1", title: "T", shown: .isPublic, views: 4)
        let pairs = SocialPair.pairs(posted, instagram: [], youTube: [video])
        #expect(pairs.map(\.title) == ["both.mp4"])
        #expect(pairs[0].sides.map(\.platform) == [.instagram, .youtube] && pairs[0].sides.map(\.views) == [nil, 4])
    }

    @Test("Posts from before the table are picked up when the library opens")
    func backfill() async throws {
        let temp = try await TempDatabase()
        let id = try await temp.database.insertGeneratedVideo(path: "/tmp/old.mp4", duration: 8, timelineJSON: "{}",
                                                              wizardProvider: nil, wizardModel: nil)
        try await temp.database.markGeneratedVideoPublished(id: id, instagramMediaID: "ig-old")
        let path = temp.path
        let again = try await Task.detached { try Database(path: path) }.value
        #expect(try await again.fetchPostedReels().map(\.mediaID) == ["ig-old"])
    }
}
