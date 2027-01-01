import SwiftUI
import UniformTypeIdentifiers

/// Instagram → Reports: the peace-grappler analytics pages rebuilt natively
/// from the data the Refresh button stores — Overview & growth, post
/// performance, commenters & community rankings, audience demographics.
struct InstagramReportsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings

    enum Page: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case posts = "Posts"
        case commenters = "Commenters"
        case audience = "Audience"
        case editing = "Editing"
        case aiReports = "AI Reports"
        var id: String { rawValue }
    }

    private enum RankingScope: String, CaseIterable, Identifiable {
        case period, allTime
        var id: String { rawValue }
    }

    private enum AudienceScope: String, CaseIterable, Identifiable {
        case followers = "Followers"
        case engaged = "Engaged Audience"
        var id: String { rawValue }
    }

    @AppStorage("instagram.reportPage") private var page: Page = .overview
    @State private var sortOrder = [KeyPathComparator(\InstagramReport.PostRow.date, order: .reverse)]
    @State private var rankingScope: RankingScope = .period
    @State private var audienceScope: AudienceScope = .followers
    @State private var trendScope = "Reels"
    @State private var showIgnored = false
    @State private var ignoredAccounts: [String] = []
    @State private var newIgnored = ""

    private var selectedAccount: IGAccountRecord? {
        store.igAccounts.first { $0.id == store.igSelectedAccountID }
    }

    var body: some View {
        Group {
            if let account = selectedAccount {
                PageTabs(tabs: Page.allCases, selection: $page, label: \.rawValue, fills: true, padding: 0) { page in
                    if page == .aiReports {
                        SavedAIReportsView(accountID: account.id)
                            .id("\(store.profileGeneration):\(account.id)")
                    } else if !store.isGraphAccount(account) && store.igReport?.hasData != true {
                        notConnected(account)
                    } else if let report = store.igReport, report.hasData {
                        content(report, account: account)
                    } else if store.isLoadingIGReport || store.isFetchingInstagram || store.isImportingPeaceGrappler {
                        working
                    } else {
                        noData(account)
                    }
                }
                .padding(Theme.spaceS)
                .accessibilityLabel("Page")
            } else {
                ContentUnavailableView("No Account", systemImage: "chart.bar.xaxis",
                                       description: Text("Pick an account from the Accounts menu."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The report is built here, on demand, rather than at launch.
        .task(id: store.igSelectedAccountID) { store.ensureIGReportLoaded() }
        .onChange(of: store.pendingIGAIReport, initial: true) { _, report in
            if report?.accountID == store.igSelectedAccountID, report != nil { page = .aiReports }
        }
    }

    // MARK: - Empty states

    private func notConnected(_ account: IGAccountRecord) -> some View {
        ContentUnavailableView {
            Label("Reports need the connected account", systemImage: "chart.bar.xaxis")
        } description: {
            Text("Reports use the official Instagram API — account insights, per-post metrics, comments and demographics are only available for your own connected account.\n\nConnect @\(account.username) in Settings → Accounts (Own Account), then press Refresh.")
        } actions: {
            SettingsLink { Text("Open Settings…") }
                .buttonStyle(.borderedProminent)
        }
    }

    private func noData(_ account: IGAccountRecord) -> some View {
        ContentUnavailableView {
            Label("No report data yet", systemImage: "chart.bar.xaxis")
        } description: {
            if PeaceGrapplerImporter.historyBelongs(to: account.username) {
                Text("Press Refresh to fetch @\(account.username)'s posts, insights and comments. To see history from before today, import the older reports in Settings → Accounts → Report History.")
            } else {
                Text("Press Refresh to fetch @\(account.username)'s posts, insights and comments.")
            }
        } actions: {
            HStack {
                Button("Refresh") { store.refreshInstagram(username: account.username) }
                    .buttonStyle(.borderedProminent)
                if PeaceGrapplerImporter.historyBelongs(to: account.username) {
                    Button("Import Report History") { store.importPeaceGrapplerReports() }
                }
            }
        }
    }

    private var working: some View {
        VStack(spacing: Theme.spaceM) {
            ProgressView(store.isImportingPeaceGrappler ? "Importing report history…"
                         : store.isFetchingInstagram ? "Fetching report data…" : "Building report…")
                .controlSize(.small)
        }
        .padding()
    }

    // MARK: - Content

    private func content(_ report: InstagramReport, account: IGAccountRecord) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spaceL) {
                header(report, account: account)
                if report.importedThrough == nil, store.canImportPeaceGrapplerHistory,
                   PeaceGrapplerImporter.historyBelongs(to: account.username),
                   !store.isImportingPeaceGrappler {
                    importBanner
                }
                if let through = report.numbersThrough, ReportFreshness.isOld(through, period: report.period, now: Date()) {
                    oldNumbersBanner(through, account: account)
                }
                switch page {
                case .overview: overview(report)
                case .posts: posts(report)
                case .commenters: commenters(report)
                case .audience: audience(report)
                case .editing: EditingPerformanceView()
                case .aiReports: EmptyView() // Presented outside the analytics scroll view.
                }
            }
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
            .padding(Theme.spaceL)
        }
    }

    /// The Graph API reaches back ~30 days for account insights; the
    /// peace-grappler reports carry the months before that.
    private var importBanner: some View {
        HStack(spacing: Theme.spaceM) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.title2)
                .foregroundStyle(Theme.instagramTint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Months of older numbers can be imported")
                    .font(.subheadline.weight(.semibold))
                Text("The Instagram API only reaches back ~30 days for account insights. Importing the committed reports adds follower growth since April, per-post metric history, monthly commenter rankings, demographics, and the daily AI reel analyses.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Import History") { store.importPeaceGrapplerReports() }
                .buttonStyle(.borderedProminent)
                .help("Reads the reports folder (Settings → Accounts → Report History sets the folder) — safe to run again, live data always wins")
        }
        .padding(Theme.spaceL)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
    }

    private func oldNumbersBanner(_ through: Date, account: IGAccountRecord) -> some View {
        let signedOut = store.instagramAccountsToReconnect.contains { $0.caseInsensitiveCompare(account.username) == .orderedSame }
        return HStack(spacing: Theme.spaceM) {
            Image(systemName: "exclamationmark.triangle").font(.title3).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("These numbers stop on \(ReportFreshness.day(through, now: Date())).").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(signedOut ? "This account is signed out, so newer posts are missing."
                     : store.isGraphAccount(account) ? "Newer posts are missing until you refresh."
                     : "This account is not connected, so newer posts are missing.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            if signedOut || !store.isGraphAccount(account) {
                Button(signedOut ? "Sign In Again…" : "Connect…") {
                    UserDefaults.standard.set("instagram", forKey: "settings.selectedTab")
                    openSettings()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Refresh") { store.refreshInstagram(username: account.username) }
                    .buttonStyle(.borderedProminent).disabled(store.isFetchingInstagram)
            }
        }
        .padding(Theme.spaceM)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
    }

    private func header(_ report: InstagramReport, account: IGAccountRecord) -> some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            // Every number below belongs to this account.
            HStack(spacing: Theme.spaceS) {
                Label("@\(account.username)",
                      systemImage: store.isGraphAccount(account) ? "checkmark.seal.fill" : "person.crop.circle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(store.isGraphAccount(account) ? Theme.instagramTint : .primary)
                    .lineLimit(1)
                    .fixedSize()
                Text(store.isGraphAccount(account) ? "Connected · official API" : "Not connected · stored data only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            HStack {
                Picker("Period", selection: Binding(
                    get: { store.igReportPeriod.id },
                    set: { store.setIGReportPeriod(ReportPeriod.from(id: $0)) }
                )) {
                    Text("Last 7 Days").tag(ReportPeriod.last7.id)
                    Text("Last 30 Days").tag(ReportPeriod.last30.id)
                    Text("This Month").tag(ReportPeriod.monthToDate.id)
                    Text("All Time").tag(ReportPeriod.allTime.id)
                    if !report.availableMonths.isEmpty {
                        Divider()
                        ForEach(report.availableMonths) { month in
                            Text(month.label).tag(month.id)
                        }
                    }
                }
                .frame(maxWidth: 220)
                if store.isLoadingIGReport { ProgressView().controlSize(.small) }
            }
            HStack(spacing: Theme.spaceS) {
                if let refreshed = report.lastRefreshed {
                    Text("Last refreshed \(refreshed.formatted(.relative(presentation: .named)))")
                } else {
                    Text("Not refreshed yet — press Refresh for live data")
                }
                if let imported = report.importedThrough {
                    Text("·")
                    Text("History imported through \(imported)")
                }
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Overview

    private let statColumns = [GridItem(.adaptive(minimum: 150), spacing: Theme.spaceS)]

    private func overview(_ report: InstagramReport) -> some View {
        let overview = report.overview
        return VStack(alignment: .leading, spacing: Theme.spaceL) {
            decisionSummary(report)
            LazyVGrid(columns: statColumns, spacing: Theme.spaceS) {
                ForEach(overview.kpis) { StatCard(stat: $0, accent: true) }
            }

            SectionCard(title: "Follower Growth",
                        subtitle: overview.newFollowersTotal > 0
                            ? "\(overview.newFollowersTotal.formatted()) new followers in the chart window" : nil) {
                HStack(spacing: Theme.spaceS) {
                    ForEach(overview.followerGrowth) { GrowthCardView(card: $0) }
                }
                FollowerLineChart(series: overview.followerSeries)
                if !overview.newFollowersSeries.isEmpty {
                    Text("New followers per day").font(.caption).foregroundStyle(.secondary)
                    NewFollowersChart(series: overview.newFollowersSeries)
                }
            }

            HStack(alignment: .top, spacing: Theme.spaceL) {
                SectionCard(title: "Content Published") {
                    Grid(alignment: .leading, horizontalSpacing: Theme.spaceL, verticalSpacing: 6) {
                        GridRow {
                            Text("Period").foregroundStyle(.secondary)
                            Text("Total").foregroundStyle(.secondary)
                            Text("Reels").foregroundStyle(.secondary)
                            Text("Feed").foregroundStyle(.secondary)
                            Text("Carousels").foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        Divider().gridCellUnsizedAxes(.horizontal)
                        ForEach(overview.contentPublished) { row in
                            GridRow {
                                Text(row.label)
                                Text(row.total.formatted()).monospacedDigit()
                                Text(row.reels.formatted()).monospacedDigit()
                                Text(row.feed.formatted()).monospacedDigit()
                                Text(row.carousels.formatted()).monospacedDigit()
                            }
                        }
                    }
                    .font(.callout)
                }
                SectionCard(title: "Content Mix", subtitle: report.periodLabel) {
                    ContentMixDonut(items: overview.contentMix)
                }
            }

            SectionCard(title: "Engagement Analytics", subtitle: "Engagement = likes + comments") {
                ForEach(overview.engagement) { window in
                    VStack(alignment: .leading, spacing: Theme.spaceS) {
                        SectionLabel(window.label)
                        LazyVGrid(columns: statColumns, spacing: Theme.spaceS) {
                            StatCard(stat: .init(label: "Total Engagement", value: window.totalEngagement.formatted()), accent: true)
                            StatCard(stat: .init(label: "Likes", value: window.likes.formatted()))
                            StatCard(stat: .init(label: "Comments", value: window.comments.formatted()))
                            StatCard(stat: .init(label: "Shares", value: window.shares.formatted()))
                            StatCard(stat: .init(label: "Saves", value: window.saves.formatted()))
                            StatCard(stat: .init(label: "Reach", value: window.reach.formatted()))
                            StatCard(stat: .init(label: "Views", value: window.views.formatted()))
                            StatCard(stat: .init(label: "Posts", value: window.posts.formatted()))
                            StatCard(stat: .init(label: "Avg per Post", value: window.avgPerPost.formatted()))
                        }
                    }
                }
            }

            SectionCard(title: "Account Insights (\(report.periodLabel))",
                        subtitle: overview.accountInsightsNote ?? "Account-level totals from Instagram, with breakdowns by content type") {
                if overview.accountInsights.isEmpty {
                    EmptyNote(text: "No account insights for this period yet — they arrive with Refresh (last 30 days) or the history import.")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: Theme.spaceS)], spacing: Theme.spaceS) {
                        if let rate = overview.interactionRate {
                            StatCard(stat: .init(label: "Interaction Rate", value: String(format: "%.2f%%", rate),
                                                 note: "interactions ÷ reach"), accent: true)
                        }
                        ForEach(overview.accountInsights) { StatCard(stat: $0) }
                    }
                }
            }

            if !overview.reachByType.isEmpty || !overview.viewsByType.isEmpty || !overview.interactionsByType.isEmpty {
                HStack(alignment: .top, spacing: Theme.spaceL) {
                    SectionCard(title: "Reach", subtitle: followSplit(overview.reachByFollow)) {
                        BreakdownBarChart(items: overview.reachByType,
                                          colors: [ReportColors.silver, ReportColors.pink, ReportColors.green, ReportColors.orange])
                    }
                    SectionCard(title: "Views", subtitle: followSplit(overview.viewsByFollow)) {
                        BreakdownBarChart(items: overview.viewsByType,
                                          colors: [ReportColors.silver, ReportColors.pink, ReportColors.green, ReportColors.orange])
                    }
                    SectionCard(title: "Interactions", subtitle: "By content type") {
                        BreakdownBarChart(items: overview.interactionsByType,
                                          colors: [ReportColors.silver, ReportColors.pink, ReportColors.green, ReportColors.orange])
                    }
                }
            }

            HStack(alignment: .top, spacing: Theme.spaceL) {
                SectionCard(title: "Reach by Post", subtitle: "Chronological, colored by type") {
                    ReachPerPostBars(bars: overview.reachPerPost)
                }
                if !overview.linkTaps.isEmpty {
                    SectionCard(title: "Profile Link Taps", subtitle: "By contact button") {
                        HorizontalBars(items: overview.linkTaps)
                    }
                    .frame(maxWidth: 380)
                }
            }
        }
    }

    /// The overview starts with the three decisions a creator actually needs
    /// to make; the KPI and chart detail remains directly below for follow-up.
    private func decisionSummary(_ report: InstagramReport) -> some View {
        let changed = report.overview.kpis.first { $0.delta != nil }
        let topPost = report.posts.topByEngagement.first
        let advice = ReportFreshness.advice(store.igBenchmarks?.topTraits ?? [])
        return SectionCard(title: "What to do next", subtitle: "A short read before the detailed metrics") {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                LabeledContent("What changed") {
                    if let changed {
                        HStack(spacing: 6) {
                            Text("\(changed.label): \(changed.value)")
                            if let delta = changed.delta { DeltaText(delta: delta) }
                        }
                    } else {
                        Text("Nothing to compare yet. Numbers from two different days are needed.")
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Why") {
                    if let topPost {
                        Text("Your strongest post was a \(topPost.type.lowercased()) with \(topPost.engagement.formatted()) likes and comments.")
                    } else {
                        Text("There is not enough post data to identify a driver yet.")
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("What to post next") {
                    if !advice.isEmpty {
                        Text(advice.prefix(2).joined(separator: " "))
                    } else {
                        Text("Compare the strongest posts to choose one repeatable idea.")
                            .foregroundStyle(.secondary)
                    }
                }
                Button("See Post Performance") { page = .posts }
                    .controlSize(.small)
            }
        }
    }

    private func followSplit(_ items: [InstagramReport.LabeledValue]) -> String? {
        guard !items.isEmpty else { return nil }
        return items.map { "\($0.label) \($0.intValue.compactFormatted)" }.joined(separator: " · ")
    }

    // MARK: - Posts

    private func posts(_ report: InstagramReport) -> some View {
        let posts = report.posts
        return VStack(alignment: .leading, spacing: Theme.spaceL) {
            if let benchmarks = store.igBenchmarks {
                benchmarksCard(benchmarks)
            }
            calibrationCard()
            if let status = posts.algorithmStatus {
                SectionCard(title: "Algorithm Status", subtitle: "Views of the 5 newest posts against the 5 before them") {
                    HStack(spacing: Theme.spaceL) {
                        Text("\(status.verdict) — \(status.detail)")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(status.verdict == "HIGH" ? ReportColors.green
                                             : status.verdict == "LOW" ? ReportColors.red : ReportColors.orange)
                        Spacer()
                        Text("Recent 5: \(status.recentViews.formatted()) views · Previous 5: \(status.previousViews.formatted()) views")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            SectionCard(title: "Reels", subtitle: "\(report.periodLabel) · deltas against the preceding period") {
                LazyVGrid(columns: statColumns, spacing: Theme.spaceS) {
                    ForEach(posts.reelsSummary) { StatCard(stat: $0) }
                }
            }
            SectionCard(title: "Feed Posts", subtitle: "\(report.periodLabel) · deltas against the preceding period") {
                LazyVGrid(columns: statColumns, spacing: Theme.spaceS) {
                    ForEach(posts.postsSummary) { StatCard(stat: $0) }
                }
            }

            SectionCard(title: "Daily Trends", subtitle: "Metrics bucketed by publish date") {
                Picker("Content", selection: $trendScope) {
                    Text("Reels").tag("Reels")
                    Text("Feed Posts").tag("Posts")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 220)
                let points = trendScope == "Reels" ? posts.reelsDaily : posts.postsDaily
                HStack(alignment: .top, spacing: Theme.spaceL) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reach & Views").font(.caption).foregroundStyle(.secondary)
                        DailyTrendChart(points: points, series: [
                            .init(label: "Reach", color: ReportColors.accent, keyPath: \.reach),
                            .init(label: "Views", color: ReportColors.pink, keyPath: \.views),
                        ])
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Interactions").font(.caption).foregroundStyle(.secondary)
                        DailyTrendChart(points: points, series: [
                            .init(label: "Likes", color: ReportColors.accent, keyPath: \.likes),
                            .init(label: "Comments", color: ReportColors.pink, keyPath: \.comments),
                            .init(label: "Saves", color: ReportColors.green, keyPath: \.saves),
                            .init(label: "Shares", color: ReportColors.orange, keyPath: \.shares),
                        ])
                    }
                }
            }

            SectionCard(title: "Post Performance", subtitle: "\(posts.rows.count) posts in \(report.periodLabel) · click a column to sort") {
                if posts.rows.isEmpty {
                    EmptyNote(text: "No posts in this period.")
                } else {
                    postsTable(posts.rows)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.spaceL, alignment: .top),
                                GridItem(.flexible(), spacing: Theme.spaceL, alignment: .top)],
                      alignment: .leading, spacing: Theme.spaceL) {
                rankedList("Top 10 by Engagement", subtitle: "Likes + comments · \(report.periodLabel)",
                           rows: posts.topByEngagement) { "\($0.engagement.formatted()) engagement" }
                rankedList("Top 10 Most Liked", subtitle: report.periodLabel,
                           rows: posts.topLiked) { "\($0.likes.formatted()) likes" }
                rankedList("Top 10 Most Discussed", subtitle: "All time",
                           rows: posts.topDiscussed) { "\($0.comments.formatted()) comments" }
                rankedList("Top Shared & Reposted", subtitle: report.periodLabel,
                           rows: posts.topShared) { "\($0.shares.formatted()) shares" }
            }

            if !posts.reelAnalyses.isEmpty {
                SectionCard(title: "Reel Analyses",
                            subtitle: "Imported from your daily video reports: each reel's AI review (score vs the account's 90-day benchmarks at the time)") {
                    VStack(alignment: .leading, spacing: Theme.spaceM) {
                        ForEach(posts.reelAnalyses) { analysis in
                            reelAnalysisRow(analysis)
                        }
                    }
                }
            }

            SectionCard(title: "Hashtag Performance", subtitle: "Top 15 by use · average reach and interactions per post") {
                if posts.hashtags.isEmpty {
                    EmptyNote(text: "No hashtags in this period's captions.")
                } else {
                    Grid(alignment: .leading, horizontalSpacing: Theme.spaceL, verticalSpacing: 4) {
                        GridRow {
                            Text("Hashtag").foregroundStyle(.secondary)
                            Text("Posts").foregroundStyle(.secondary)
                            Text("Avg Reach").foregroundStyle(.secondary)
                            Text("Avg Interactions").foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        Divider().gridCellUnsizedAxes(.horizontal)
                        ForEach(posts.hashtags) { tag in
                            GridRow {
                                Text(tag.tag).foregroundStyle(ReportColors.accent)
                                Text(tag.count.formatted()).monospacedDigit()
                                Text(tag.avgReach.formatted()).monospacedDigit()
                                Text(tag.avgInteractions.formatted()).monospacedDigit()
                            }
                        }
                    }
                    .font(.callout)
                }
            }
        }
    }

    /// The measured numbers that steer the wizard, the critic, and captions.
    private func benchmarksCard(_ benchmarks: AccountBenchmarks) -> some View {
        SectionCard(title: "What Performs Here",
                    subtitle: "Measured from @\(benchmarks.username)'s reels — these numbers steer the AI Wizard's plan, its critic's engagement forecast, captions, and the publish sheet") {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(benchmarks.summaryLines, id: \.self) { line in
                    Label(line, systemImage: "checkmark.circle").font(.callout)
                }
            }
            let advice = ReportFreshness.advice(benchmarks.topTraits)
            if !advice.isEmpty {
                Text(advice.joined(separator: " ")).font(.callout).foregroundStyle(.secondary)
                    .help((["Best quarter"] + benchmarks.topTraits + ["Weakest quarter"] + benchmarks.bottomTraits).joined(separator: "\n"))
            }
        }
    }

    /// Published reels: the critic's score and forecast against the audience.
    private func calibrationCard() -> some View {
        let published = store.generatedVideos.filter { $0.instagramMediaID != nil }
        let measured = published.compactMap { video -> (forecast: Int, actual: Int)? in
            guard let forecast = video.critique?.forecast, let actual = video.audiencePercentile else { return nil }
            return (forecast, actual)
        }
        return SectionCard(title: "Critic vs Audience",
                           subtitle: "Reels this app generated and published: the critic's score and engagement forecast next to how the audience actually responded") {
            if published.isEmpty {
                EmptyNote(text: "Publish a generated reel from Exports to start calibrating the critic.")
            } else {
                if measured.count >= 3 {
                    let error = Double(measured.reduce(0) { $0 + abs($1.forecast - $1.actual) }) / Double(measured.count)
                    Text(String(format: "Average forecast error: %.0f points over %d reels (forecast percentile vs audience percentile)",
                                error, measured.count))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Grid(alignment: .leading, horizontalSpacing: Theme.spaceL, verticalSpacing: 6) {
                    GridRow {
                        Text("Reel"); Text("Critic"); Text("Forecast"); Text("Audience quality"); Text("Beat")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(published) { video in
                        GridRow {
                            Text(video.filename).lineLimit(1)
                            Text(video.critique.map { "\($0.score)/100" } ?? "–").monospacedDigit()
                            Text(video.critique?.forecast.map { "\($0)" } ?? "–").monospacedDigit()
                            Text(video.audienceScore.map { String(format: "%.1f", $0) } ?? "pending").monospacedDigit()
                            Text(video.audiencePercentile.map { "\($0)% of reels" } ?? "–").monospacedDigit()
                                .foregroundStyle((video.audiencePercentile ?? 0) >= 75 ? ReportColors.green
                                                 : (video.audiencePercentile ?? 50) < 40 ? ReportColors.red : .primary)
                        }
                    }
                }
                .font(.callout)
            }
        }
    }

    private struct SortKey: Equatable {
        var rows: [InstagramReport.PostRow]
        var order: [KeyPathComparator<InstagramReport.PostRow>]
    }

    /// Sorted once per (rows, order) instead of on every body pass.
    @State private var sortedRowsMemo = MemoBox<SortKey, [InstagramReport.PostRow]>()

    private func postsTable(_ rows: [InstagramReport.PostRow]) -> some View {
        let sorted = sortedRowsMemo(SortKey(rows: rows, order: sortOrder)) { rows.sorted(using: sortOrder) }
        return Table(sorted, sortOrder: $sortOrder) {
            TableColumn("Date", value: \.date) { row in
                Text(row.date.formatted(date: .abbreviated, time: .omitted)).monospacedDigit()
            }
            .width(min: 90, ideal: 100)
            // Table cells are hosted per row by AppKit and can be updated after
            // their host environment is gone; carry the store in each cell that
            // holds store-reading views (see the Sources table for the trap).
            TableColumn("Type", value: \.type) { row in TypeBadge(type: row.type).environment(store) }
                .width(min: 70, ideal: 80)
            TableColumn("Caption", value: \.caption) { row in
                HStack(spacing: Theme.spaceS) {
                    PostCell(media: row.media, showThumbnail: true)
                    Spacer(minLength: 0)
                    OpenPostButton(media: row.media)
                }
                .environment(store)
            }
            .width(min: 240, ideal: 380)
            TableColumn("Reach", value: \.reach) { Text($0.reach.formatted()).monospacedDigit() }.width(70)
            TableColumn("Views", value: \.views) { Text($0.views.formatted()).monospacedDigit() }.width(70)
            TableColumn("Likes", value: \.likes) { Text($0.likes.formatted()).monospacedDigit() }.width(60)
            TableColumn("Comments", value: \.comments) { Text($0.comments.formatted()).monospacedDigit() }.width(75)
            TableColumn("Shares", value: \.shares) { Text($0.shares.formatted()).monospacedDigit() }.width(60)
            TableColumn("Saves", value: \.saves) { Text($0.saves.formatted()).monospacedDigit() }.width(60)
            TableColumn("Quality", value: \.quality) { row in
                Text(String(format: "%.1f", row.quality)).monospacedDigit()
                    .help("Normalized save/share/comment/like score (the same one the grid's Quality sort uses)")
            }
            .width(60)
        }
        .frame(height: min(560, CGFloat(rows.count) * 46 + 32))
    }

    private func reelAnalysisRow(_ analysis: InstagramReport.ReelAnalysis) -> some View {
        let color: Color = analysis.tier.hasPrefix("Top") ? ReportColors.green
            : analysis.tier.hasPrefix("Average") ? ReportColors.orange : ReportColors.red
        return HStack(alignment: .top, spacing: Theme.spaceM) {
            VStack(spacing: Theme.spaceXS) {
                Text("\(analysis.score)")
                    .font(.title3.bold().monospacedDigit())
                    .foregroundStyle(color)
                Text(analysis.tier)
                    .font(.badgeCompact)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: Theme.chipRadius))
                    .foregroundStyle(color)
                    .lineLimit(1)
            }
            .frame(width: 100)
            VStack(alignment: .leading, spacing: Theme.spaceXS) {
                PostCell(media: analysis.media)
                if let tip = analysis.topTip {
                    Label(tip, systemImage: "lightbulb")
                        .font(.caption)
                        .foregroundStyle(ReportColors.orange)
                        .lineLimit(2)
                }
                if !analysis.good.isEmpty {
                    Text("✓ " + analysis.good.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(ReportColors.green)
                        .lineLimit(2)
                }
                if !analysis.bad.isEmpty {
                    Text("✗ " + analysis.bad.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(ReportColors.red)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: Theme.spaceXS) {
                Text(analysis.date).font(.caption2).foregroundStyle(.secondary)
                OpenPostButton(media: analysis.media)
            }
        }
        .help((analysis.good.map { "✓ \($0)" } + analysis.bad.map { "✗ \($0)" }
               + (analysis.topTip.map { ["💡 \($0)"] } ?? [])).joined(separator: "\n"))
    }

    private func rankedList(_ title: String, subtitle: String, rows: [InstagramReport.PostRow],
                            metric: @escaping (InstagramReport.PostRow) -> String) -> some View {
        SectionCard(title: title, subtitle: subtitle) {
            if rows.isEmpty {
                EmptyNote(text: "Nothing to rank yet.")
            } else {
                VStack(spacing: 6) {
                    ForEach(rows) { row in
                        HStack(spacing: Theme.spaceS) {
                            RankBadge(rank: row.rank)
                            PostCell(media: row.media, showThumbnail: false)
                            Spacer(minLength: 4)
                            Text(metric(row)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            OpenPostButton(media: row.media)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Commenters

    private func commenters(_ report: InstagramReport) -> some View {
        let community = report.community
        return VStack(alignment: .leading, spacing: Theme.spaceL) {
            SectionCard(title: "Top Active Commenters (\(report.periodLabel))",
                        subtitle: community.topCommentersNote ?? "Comments and replies per account, with the posts they engage with most") {
                if community.topCommenters.isEmpty {
                    EmptyNote(text: "No comments for this period yet — Refresh fetches them for the connected account.")
                } else {
                    Grid(alignment: .leading, horizontalSpacing: Theme.spaceL, verticalSpacing: 6) {
                        GridRow {
                            Text("#").foregroundStyle(.secondary)
                            Text("Username").foregroundStyle(.secondary)
                            Text("Comments").foregroundStyle(.secondary)
                            Text("Replies").foregroundStyle(.secondary)
                            Text("Total").foregroundStyle(.secondary)
                            Text("Top Posts Commented On").foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        Divider().gridCellUnsizedAxes(.horizontal)
                        ForEach(Array(community.topCommenters.enumerated()), id: \.element.id) { index, row in
                            GridRow {
                                RankBadge(rank: index + 1)
                                Text("@\(row.username)").fontWeight(.medium)
                                Text(row.comments.formatted()).monospacedDigit()
                                Text(row.replies.formatted()).monospacedDigit()
                                Text(row.total.formatted()).monospacedDigit().foregroundStyle(ReportColors.accent)
                                Text(row.topPosts.joined(separator: "\n"))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                    }
                    .font(.callout)
                }
            }

            SectionCard(title: "Commenter Breakdown: Last 5 Posts", subtitle: "Who commented on each of the most recent posts") {
                if community.perPost.isEmpty {
                    EmptyNote(text: "No posts yet.")
                } else {
                    VStack(alignment: .leading, spacing: Theme.spaceM) {
                        ForEach(community.perPost) { post in
                            VStack(alignment: .leading, spacing: 4) {
                                PostCell(media: post.media)
                                if post.entries.isEmpty {
                                    Text("No comments fetched yet").font(.caption).foregroundStyle(.tertiary)
                                } else {
                                    Text("\(post.uniqueCount) unique commenter\(post.uniqueCount == 1 ? "" : "s")")
                                        .font(.caption).foregroundStyle(.secondary)
                                    BreakdownChips(items: post.entries.map {
                                        .init(label: "@\($0.label)", value: $0.value)
                                    })
                                }
                            }
                            .padding(Theme.spaceS)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                        }
                    }
                }
            }

            SectionCard(title: "Community Engagement Rankings",
                        subtitle: "Text comment 5 pts · text reply 7 pts · emoji comment 1 pt · emoji reply 2 pts · ×2 within 30 minutes of the post") {
                HStack {
                    Picker("Scope", selection: $rankingScope) {
                        Text(report.periodLabel).tag(RankingScope.period)
                        Text("All Time").tag(RankingScope.allTime)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    Spacer()
                    Button("Ignored Accounts…") {
                        Task { ignoredAccounts = await store.igIgnoredAccounts() }
                        showIgnored = true
                    }
                    .popover(isPresented: $showIgnored) { ignoredPopover }
                }
                if let note = community.rankingsNote {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                let rows = rankingScope == .allTime ? community.rankingsAllTime : community.rankingsPeriod
                if rows.isEmpty {
                    EmptyNote(text: "No ranked commenters yet.")
                } else {
                    rankingsTable(Array(rows.prefix(50)))
                }
            }

            SectionCard(title: "Followers Online Activity",
                        subtitle: community.heatmapNote ?? "When your audience comments, by weekday and hour (UTC) — a proxy for when they're online") {
                if community.heatmap.allSatisfy({ $0 == 0 }) {
                    EmptyNote(text: "No comment activity for this period yet.")
                } else {
                    CommentHeatmap(counts: community.heatmap)
                }
            }
        }
    }

    private func rankingsTable(_ rows: [IGCommenterRankingRow]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: Theme.spaceM, verticalSpacing: 5) {
            GridRow {
                Text("#"); Text("Username"); Text("Score"); Text("Early")
                Text("Text").help("Text comments"); Text("Emoji").help("Emoji-only comments")
                Text("Text Replies"); Text("Emoji Replies"); Text("Total")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                GridRow {
                    RankBadge(rank: index + 1)
                    Text("@\(row.username)").fontWeight(.medium)
                    Text(row.score.formatted()).monospacedDigit().foregroundStyle(ReportColors.accent)
                    Text(row.early.formatted()).monospacedDigit().foregroundStyle(ReportColors.orange)
                    Text(row.textComments.formatted()).monospacedDigit()
                    Text(row.emojiComments.formatted()).monospacedDigit()
                    Text(row.textReplies.formatted()).monospacedDigit()
                    Text(row.emojiReplies.formatted()).monospacedDigit()
                    Text(row.total.formatted()).monospacedDigit()
                }
            }
        }
        .font(.callout)
    }

    private var ignoredPopover: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            Text("Ignored Accounts").font(.headline)
            Text("Left out of the rankings and commenter lists (your own handle, bots, staff).")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(ignoredAccounts, id: \.self) { username in
                HStack {
                    Text("@\(username)")
                    Spacer()
                    Button {
                        store.removeIGIgnoredAccount(username)
                        ignoredAccounts.removeAll { $0 == username }
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderlessHover)
                }
            }
            HStack {
                TextField("@username", text: $newIgnored)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addIgnored)
                Button("Add", action: addIgnored)
                    .disabled(newIgnored.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding()
        .frame(width: 300)
    }

    private func addIgnored() {
        let handle = newIgnored.trimmingCharacters(in: CharacterSet(charactersIn: "@ \n\t"))
        guard !handle.isEmpty else { return }
        store.addIGIgnoredAccount(handle)
        if !ignoredAccounts.contains(where: { $0.caseInsensitiveCompare(handle) == .orderedSame }) {
            ignoredAccounts.append(handle)
        }
        newIgnored = ""
    }

    // MARK: - Audience

    private func audience(_ report: InstagramReport) -> some View {
        let audience = report.audience
        let engaged = audienceScope == .engaged
        let age = engaged ? audience.engagedAge : audience.age
        let gender = engaged ? audience.engagedGender : audience.gender
        let countries = engaged ? audience.engagedCountries : audience.countries
        let cities = engaged ? audience.engagedCities : audience.cities
        let asOf = engaged ? audience.engagedAsOf : audience.asOf
        return VStack(alignment: .leading, spacing: Theme.spaceL) {
            HStack {
                Picker("Audience", selection: $audienceScope) {
                    ForEach(AudienceScope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 300)
                Spacer()
                if let asOf {
                    Text("As of \(asOf)").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top, spacing: Theme.spaceL) {
                SectionCard(title: "Age Distribution", subtitle: engaged ? "Engaged audience" : "Followers") {
                    AgeBars(items: age, color: engaged ? ReportColors.pink : ReportColors.accent)
                }
                SectionCard(title: "Gender", subtitle: engaged ? "Engaged audience" : "Followers") {
                    GenderDonut(items: gender)
                }
                .frame(maxWidth: 400)
            }
            HStack(alignment: .top, spacing: Theme.spaceL) {
                SectionCard(title: "Top Countries", subtitle: "By \(engaged ? "engaged accounts" : "followers")") {
                    if countries.isEmpty { EmptyNote(text: "No country data yet.") }
                    else { HorizontalBars(items: countries, color: ReportColors.green) }
                }
                SectionCard(title: "Top Cities", subtitle: "By \(engaged ? "engaged accounts" : "followers")") {
                    if cities.isEmpty { EmptyNote(text: "No city data yet.") }
                    else { HorizontalBars(items: cities, color: ReportColors.orange) }
                }
            }
        }
    }
}

private struct SavedAIReportsView: View {
    @Environment(AppStore.self) private var store
    let accountID: Int64
    @State private var reports: [AIReportRecord] = []
    @State private var selectedID: UUID?
    @State private var loading = true
    @State private var deleting = false
    @State private var loadError: String?

    private var selected: AIReportRecord? { reports.first { $0.id == selectedID } }
    private var loadKey: String { "\(store.profileGeneration):\(accountID)" }

    var body: some View {
        HSplitView {
            List(selection: $selectedID) {
                ForEach(reports) { report in
                    VStack(alignment: .leading, spacing: Theme.spaceXS) {
                        Text(report.prompt).lineLimit(2)
                        Text(report.createdAt, format: .dateTime.month().day().year())
                            .font(.caption).foregroundStyle(.secondary)
                        Text(report.provider).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(report.id)
                }
            }
            .frame(minWidth: 200, idealWidth: 260, maxWidth: 340)
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                if let selected {
                    HStack {
                        Button("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(selected.markdown, forType: .string)
                        }
                        Button("Save…", systemImage: "square.and.arrow.down") { save(selected) }
                        Spacer()
                        Button("Delete", role: .destructive) { delete(selected) }
                            .disabled(deleting)
                    }
                    .lineLimit(1).fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        LearnedRichTextView(text: selected.markdown)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if loading {
                    ProgressView("Loading AI reports…")
                } else if let loadError {
                    ContentUnavailableView("Could not load reports", systemImage: "exclamationmark.triangle",
                                           description: Text(loadError))
                } else {
                    ContentUnavailableView("AI Reports", systemImage: "sparkles",
                        description: Text("Use Ask AI to create a report, then choose Keep to save it here."))
                }
            }
            .padding(Theme.spaceL)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: loadKey) { await load() }
        // A report kept while this page is already showing: reload to list it.
        .onChange(of: store.pendingIGAIReport) { _, report in
            if report != nil { Task { await load() } }
        }
    }

    private func load() async {
        let key = loadKey
        let generation = store.profileGeneration
        reports = []
        loading = true
        loadError = nil
        guard let database = store.database else { loading = false; return }
        do {
            let loaded = try await database.fetchIGAIReports(accountID: accountID)
            guard !Task.isCancelled, loadKey == key, store.profileGeneration == generation else { return }
            reports = loaded
            if let pending = store.pendingIGAIReport, pending.accountID == accountID,
               loaded.contains(where: { $0.id == pending.id }) {
                selectedID = pending.id
                // Consumed: a later visit to Reports opens on its own page again.
                store.pendingIGAIReport = nil
            } else if !loaded.contains(where: { $0.id == selectedID }) {
                selectedID = loaded.first?.id
            }
            loading = false
        } catch {
            guard !Task.isCancelled, loadKey == key, store.profileGeneration == generation else { return }
            loading = false
            loadError = error.userMessage
        }
    }

    private func delete(_ report: AIReportRecord) {
        guard !deleting, let database = store.database else { return }
        let generation = store.profileGeneration
        deleting = true
        Task {
            do {
                try await database.deleteIGAIReport(id: report.id)
                guard store.profileGeneration == generation, store.igSelectedAccountID == accountID else { return }
                reports.removeAll { $0.id == report.id }
                selectedID = reports.first?.id
                if store.pendingIGAIReport?.id == report.id { store.pendingIGAIReport = nil }
                deleting = false
            } catch {
                guard store.profileGeneration == generation else { return }
                deleting = false
                store.presentError("Could not delete AI report", error)
            }
        }
    }

    private func save(_ report: AIReportRecord) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        // Local date, matching the list; dayKey is UTC for report periods.
        panel.nameFieldStringValue = "AI-Report-\(report.createdAt.formatted(.iso8601.year().month().day())).md"
        let generation = store.profileGeneration
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    try await AppJobWork.run { try report.markdown.write(to: url, atomically: true, encoding: .utf8) }
                } catch {
                    guard store.profileGeneration == generation else { return }
                    store.presentError("Could not export AI report", error)
                }
            }
        }
    }
}
