import SwiftUI

/// Social → Social Report: every connected account side by side.
struct SocialReportView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible
    @AppStorage("social.reportPeriod") private var periodID = ReportPeriod.last30.id
    @State private var instagram: [SocialColumn] = []
    @State private var pairs: [SocialPair] = []
    @State private var posted: [PostedReel] = []
    @State private var problem: String?
    @State private var refreshing = false

    private var period: ReportPeriod { .from(id: periodID) }
    private var library: YouTubeLibrary { store.youTubeLibrary }
    private var profile: String { store.activeProfile.profileName }
    private var channel: YouTubeChannel? { store.youTube.channel(profile: profile) }

    private var columns: [SocialColumn] {
        instagram + (channel.map { [SocialColumn.youTube(channel: $0, cache: library.cache, period: period,
                                                         problem: library.reportProblem ?? library.problem)] } ?? [])
    }

    /// Changes whenever something the Instagram side reads has changed.
    private var instagramKey: String {
        let accounts = store.instagramPublishAccounts.map { "\($0.id):\($0.lastFetchedAt?.timeIntervalSince1970 ?? 0)" }
        return "\(store.profileGeneration) \(periodID) \(accounts) \(store.isFetchingInstagram) \(library.cache?.fetchedAt.timeIntervalSince1970 ?? 0)"
    }

    private var upcoming: [ScheduledPost] {
        store.publishing.open.filter { $0.profileName == profile }.sorted { $0.dueAt < $1.dueAt }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                HStack {
                    SocialPeriodPicker(periodID: $periodID)
                    if refreshing || library.isLoading || !library.loadingPeriods.isEmpty { ProgressView().controlSize(.small) }
                    Spacer()
                }
                SocialReconnectNotice(platform: .instagram)
                SocialReconnectNotice(platform: .youtube)
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            .frame(maxWidth: 1100)
            .padding(.horizontal, Theme.spaceL).padding(.vertical, Theme.spaceM)
            report
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenTitle("Social Report", subtitle: period.label)
        .toolbar {
            if pageVisible {
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                        .disabled(refreshing || store.isFetchingInstagram || library.isLoading)
                        .help("Read the numbers of every connected account again")
                }
            }
        }
        .task(id: instagramKey) { await loadInstagram() }
        .task(id: "\(profile) \(channel?.id ?? "") \(periodID)") {
            guard let channel else { return }
            await library.open(profile: profile, channelID: channel.id)
            await library.loadReport(period)
        }
    }

    private var report: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceL) {
                if columns.isEmpty {
                    ContentUnavailableView("No Connected Accounts", systemImage: "chart.pie",
                                           description: Text("Connect Instagram or YouTube in Settings → Accounts."))
                } else {
                    if columns.count > 1 { SocialTotalsCard(columns: columns) }
                    accountColumns
                    pairsCard
                    sentCard
                    upcomingCard
                }
            }
            .frame(maxWidth: 1100).frame(maxWidth: .infinity)
            .padding([.horizontal, .bottom], Theme.spaceL)
        }
    }

    private func loadInstagram() async {
        guard let database = store.database else { return }
        let generation = store.profileGeneration
        do {
            var read: [SocialColumn] = [], media: [IGReportMediaRow] = []
            for account in store.instagramPublishAccounts {
                let inputs = try await store.instagram.socialInputs(account: account, database: database)
                read.append(.instagram(inputs, period: period))
                media += inputs.media
            }
            let posted = try await database.fetchPostedReels()
            guard generation == store.profileGeneration, !Task.isCancelled else { return }
            instagram = read
            self.posted = posted
            pairs = SocialPair.pairs(posted, instagram: media, youTube: library.cache?.videos ?? [])
            problem = nil
        } catch {
            if !(error is CancellationError) { problem = "Instagram's stored numbers could not be read: \(error.userMessage)" }
        }
    }

    /// Instagram accounts one after another: the store fetches one at a time.
    private func refresh() async {
        refreshing = true
        defer { refreshing = false }
        async let youTube: Void = refreshYouTube()
        let generation = store.profileGeneration
        for account in store.instagramPublishAccounts where generation == store.profileGeneration {
            store.refreshInstagram(username: account.username)
            await store.igFetchTask?.value
        }
        await youTube
    }

    private func refreshYouTube() async {
        guard channel != nil else { return }
        await library.refresh()
        await library.loadReport(period, force: true)
    }

    // MARK: - Accounts

    private var chartDates: ClosedRange<Date>? {
        let dates = columns.flatMap { $0.dailyViews.map(\.date) }
        guard let first = dates.min(), let last = dates.max() else { return nil }
        return first...last.addingTimeInterval(86400)
    }

    private var accountColumns: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: Theme.spaceL, alignment: .top)], alignment: .leading, spacing: Theme.spaceL) {
            ForEach(columns) { column in
                SectionCard(title: "\(column.platform.name) · \(column.name)",
                            subtitle: column.platform == .youtube ? "Numbers from YouTube" : "Numbers from Instagram, not from YouTube") {
                    if let problem = column.problem {
                        Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Grid(alignment: .leading, horizontalSpacing: Theme.spaceL, verticalSpacing: 6) {
                        line("Views", column.views)
                        line("Likes", column.likes)
                        line("Comments", column.comments)
                        line("Shares", column.shares)
                        line(column.platform == .youtube ? "Subscribers" : "Followers", column.audience)
                        line("Posts published", column.posts)
                    }
                    if let coverage = column.coverage {
                        Text("Covers: \(coverage)").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let leftOut = column.leftOut, columns.count > 1 {
                        Label(leftOut, systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !column.dailyViews.isEmpty {
                        Text("Views per day").font(.caption).foregroundStyle(.secondary)
                        DailyViewsChart(series: column.dailyViews,
                                        color: column.platform == .youtube ? ReportColors.red : ReportColors.pink, dates: chartDates)
                    } else if column.views != nil {
                        EmptyNote(text: "Only a total for these dates, so no daily chart.")
                    }
                }
            }
        }
    }

    private func line(_ label: String, _ value: Int?) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value.orDash).monospacedDigit().gridColumnAlignment(.trailing)
        }
        .font(.callout)
    }

    // MARK: - Posted from Clip Builder

    @ViewBuilder
    private var pairsCard: some View {
        SectionCard(title: "Same Reel, Both Places",
                    subtitle: "Reels posted from Clip Builder to more than one platform. Numbers to date, each from its own platform; they update when you refresh.") {
            if pairs.isEmpty {
                EmptyNote(text: "Nothing yet. Post an export to Instagram and YouTube and it shows here.")
            } else {
                Grid(alignment: .leading, horizontalSpacing: Theme.spaceL, verticalSpacing: 6) {
                    GridRow {
                        ForEach(["Platform", "Views", "Likes", "Comments", "Shares"], id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                    .font(.caption)
                    ForEach(pairs.prefix(20)) { pair in
                        Divider().gridCellUnsizedAxes(.horizontal)
                        Text(pair.title).font(.callout.weight(.medium)).lineLimit(1).gridCellColumns(5)
                        ForEach(pair.sides) { side in
                            GridRow {
                                if let link = side.link { Link(side.platform.name, destination: link) } else { Text(side.platform.name) }
                                Text(side.views.orDash).monospacedDigit()
                                Text(side.likes.orDash).monospacedDigit()
                                Text(side.comments.orDash).monospacedDigit()
                                Text(side.shares.orDash).monospacedDigit()
                            }
                            .font(.callout)
                        }
                    }
                }
            }
        }
    }

    private var sentCard: some View {
        let sent = posted.filter { period == .allTime || period.contains($0.postedAt, now: Date()) }
        return SectionCard(title: "Sent from Clip Builder", subtitle: "\(period.label), counted by Clip Builder") {
            HStack(spacing: Theme.spaceS) {
                StatCard(stat: .init(label: "Posts", value: sent.count.formatted()), accent: true)
                ForEach(ScheduledPost.Platform.allCases) { platform in
                    StatCard(stat: .init(label: platform.name, value: sent.count { $0.platform == platform }.formatted()))
                }
            }
        }
    }

    @ViewBuilder
    private var upcomingCard: some View {
        SectionCard(title: "Coming Up", subtitle: "\(profile)'s next posts on every platform") {
            if upcoming.isEmpty {
                EmptyNote(text: "Nothing is scheduled.")
            } else {
                ForEach(upcoming.prefix(10)) { post in
                    HStack(spacing: Theme.spaceS) {
                        Text(post.headline.isEmpty ? post.title : post.headline).lineLimit(1)
                        Spacer(minLength: Theme.spaceS)
                        ScheduledPostStatus(post: post).font(.caption)
                        Button("Open") { store.openSchedule(post.platform) }.controlSize(.small).help("Open \(post.platform.name) Schedule")
                    }
                }
            }
        }
    }
}

/// Clip Builder's own sum across platforms; see `SocialTotal`.
struct SocialTotalsCard: View {
    let columns: [SocialColumn]

    var body: some View {
        SectionCard(title: "All Accounts Together",
                    subtitle: "Added up by Clip Builder; not a number from YouTube or Instagram. Each platform counts views its own way and may cover other dates.") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Theme.spaceS)], spacing: Theme.spaceS) {
                ForEach(SocialTotal.all(columns)) { total in
                    StatCard(stat: .init(label: total.label, value: total.value.orDash,
                                         note: total.missing.isEmpty ? nil : "Without \(total.missing.joined(separator: ", "))"), accent: true)
                }
            }
        }
    }
}
