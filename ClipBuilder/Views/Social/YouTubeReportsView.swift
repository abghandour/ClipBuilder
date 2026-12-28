import SwiftUI

/// Social → YouTube → Reports: the channel's Analytics for one period.
struct YouTubeReportsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible
    @AppStorage("social.youTubePeriod") private var periodID = ReportPeriod.last30.id
    private var library: YouTubeLibrary { store.youTubeLibrary }
    private var period: ReportPeriod { .from(id: periodID) }
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: Theme.spaceS)]

    var body: some View {
        YouTubePage { cache in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spaceL) {
                    header(cache)
                    if let problem = library.reportProblem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if let report = library.report(period) {
                        content(report)
                    } else if library.loadingPeriods.contains(period.id) {
                        ProgressView("Reading the report from YouTube…").controlSize(.small).frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: 1100).frame(maxWidth: .infinity)
                .padding(Theme.spaceL)
            }
            .task(id: "\(cache.channel.id) \(periodID)") { await library.loadReport(period) }
        }
        .screenTitle("YouTube — Reports", subtitle: library.cache?.channel.title ?? "")
        .toolbar {
            if pageVisible {
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task {
                            await library.refresh()
                            await library.loadReport(period, force: true)
                        }
                    }
                    .disabled(library.isLoading || !library.loadingPeriods.isEmpty || library.cache == nil)
                    .help("Read the numbers from YouTube again")
                }
            }
        }
    }

    private func header(_ cache: YouTubeCache) -> some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            HStack(spacing: Theme.spaceS) {
                Label(cache.channel.title, systemImage: "play.rectangle").font(.title3.weight(.semibold)).lineLimit(1)
                Text("From YouTube Analytics").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
            }
            HStack {
                SocialPeriodPicker(periodID: $periodID, since: cache.channel.createdAt)
                if library.loadingPeriods.contains(period.id) { ProgressView().controlSize(.small) }
            }
            if let report = library.report(period) {
                Text("\(report.covered.map { "Covers \($0.text)" } ?? "YouTube has no numbers for these dates yet") · YouTube runs a few days behind · read \(report.fetchedAt.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func content(_ report: YouTubeReport) -> some View {
        let totals = report.totals
        LazyVGrid(columns: columns, spacing: Theme.spaceS) {
            StatCard(stat: .init(label: "Views", value: totals.views.orDash), accent: true)
            StatCard(stat: .init(label: "Watch Time", value: totals.minutesWatched.map { Self.hours($0) } ?? "–"))
            StatCard(stat: .init(label: "Average View", value: totals.averageViewSeconds.map { Self.clock($0) } ?? "–"))
            StatCard(stat: .init(label: "Likes", value: totals.likes.orDash))
            StatCard(stat: .init(label: "Comments", value: totals.comments.orDash))
            StatCard(stat: .init(label: "Shares", value: totals.shares.orDash))
            StatCard(stat: .init(label: "Subscribers Gained", value: totals.subscribersGained.orDash))
            StatCard(stat: .init(label: "Subscribers Lost", value: totals.subscribersLost.orDash))
        }
        SectionCard(title: "Views per Day") {
            if report.days.isEmpty {
                EmptyNote(text: "No daily numbers for these dates yet.")
            } else {
                DailyViewsChart(series: report.days.compactMap { day in day.date.map { .init(date: $0, value: Double(day.views)) } },
                                color: ReportColors.red)
            }
        }
        if !report.days.isEmpty {
            SectionCard(title: "Subscribers Gained per Day") {
                NewFollowersChart(series: report.days.compactMap { day in
                    day.date.map { .init(date: $0, value: Double(day.subscribersGained)) }
                }, calendar: ReportDates.calendar)
                .environment(\.timeZone, ReportDates.calendar.timeZone)
            }
        }
        SectionCard(title: "Top Videos", subtitle: "Most viewed in this period") {
            if report.top.isEmpty {
                EmptyNote(text: "No video was watched in this period.")
            } else {
                Grid(alignment: .leading, horizontalSpacing: Theme.spaceL, verticalSpacing: 6) {
                    GridRow {
                        ForEach(["Video", "Views", "Watch Time", "Likes", "Comments", "Shares"], id: \.self) {
                            Text($0).foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(report.top) { video in
                        GridRow {
                            if let link = URL(string: YouTubePublishTarget.link(video.id)) {
                                Link(video.title ?? video.id, destination: link).lineLimit(1)
                            }
                            Text(video.views.formatted()).monospacedDigit()
                            Text(Self.hours(video.minutesWatched)).monospacedDigit()
                            Text(video.likes.formatted()).monospacedDigit()
                            Text(video.comments.formatted()).monospacedDigit()
                            Text(video.shares.formatted()).monospacedDigit()
                        }
                    }
                }
                .font(.callout)
            }
        }
    }

    static func hours(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : (Double(minutes) / 60).formatted(.number.precision(.fractionLength(0...1))) + " h"
    }
    static func clock(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
    }
}
