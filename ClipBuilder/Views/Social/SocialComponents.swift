import Charts
import SwiftUI

/// The period every social report is read for.
struct SocialPeriodPicker: View {
    @Binding var periodID: String
    /// No month before this is offered.
    var since: Date?

    /// The last twelve whole months, newest first.
    static func months(since: Date?, now: Date = Date()) -> [ReportPeriod] {
        let calendar = ReportPeriod.utcCalendar
        return (1...12).compactMap { back in
            guard let date = calendar.date(byAdding: .month, value: -back, to: calendar.dateInterval(of: .month, for: now)!.start),
                  since.map({ calendar.date(byAdding: .month, value: 1, to: date)! > $0 }) ?? true else { return nil }
            let parts = calendar.dateComponents([.year, .month], from: date)
            return .month(year: parts.year!, month: parts.month!)
        }
    }

    var body: some View {
        Picker("Period", selection: $periodID) {
            ForEach([ReportPeriod.last7, .last30, .monthToDate, .allTime]) { Text($0.label).tag($0.id) }
            Divider()
            ForEach(Self.months(since: since)) { Text($0.label).tag($0.id) }
        }
        .frame(maxWidth: 220)
    }
}

/// Views per day. `dates` lines charts of several accounts up.
struct DailyViewsChart: View {
    let series: [InstagramReport.DatedValue]
    var color = ReportColors.accent
    var dates: ClosedRange<Date>?

    var body: some View {
        Chart(series) { point in
            BarMark(x: .value("Date", point.date, unit: .day, calendar: ReportDates.calendar), y: .value("Views", point.value))
                .foregroundStyle(color)
                .cornerRadius(2)
        }
        .chartXScale(domain: dates ?? (series.first?.date ?? .now)...(series.last?.date.addingTimeInterval(86400) ?? .now))
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { _ in
            AxisGridLine(); AxisTick(); AxisValueLabel(format: .dateTime.month(.abbreviated).day())
        } }
        .chartYAxis { AxisMarks { value in
            AxisGridLine()
            AxisValueLabel { if let number = value.as(Double.self) { Text(Int(number).compactFormatted) } }
        } }
        .environment(\.timeZone, ReportDates.calendar.timeZone)
        .frame(height: 160)
    }
}

extension Optional where Wrapped == Int {
    /// "–" for a number that is not known: never a zero that was not given.
    var orDash: String { map { $0.formatted() } ?? "–" }
}

/// YouTube's pictures, kept in memory only.
struct YouTubeThumbnail: View {
    let url: URL?
    @State private var image: NSImage?

    private static let session = URLSession(configuration: .ephemeral)

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Color.clear.overlay { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }.clipped()
            } else {
                Image(systemName: "play.rectangle").font(.title).foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            image = nil
            guard let url, url.scheme == "https", let (data, _) = try? await Self.session.data(from: url), !Task.isCancelled else { return }
            image = NSImage(data: data)
        }
    }
}

/// The states every YouTube page starts from; `content` once there is data.
struct YouTubePage<Content: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"
    @ViewBuilder let content: (YouTubeCache) -> Content

    private var profile: String { store.activeProfile.profileName }
    private var library: YouTubeLibrary { store.youTubeLibrary }

    var body: some View {
        VStack(spacing: 0) {
            SocialReconnectNotice(platform: .youtube, inset: Theme.spaceM)
            if let channel = store.youTube.channel(profile: profile) {
                // Not a Group: it would hand the frame and the task to each child.
                VStack(spacing: 0) {
                    if let cache = library.cache {
                        if let problem = library.problem {
                            Label("Showing the numbers from \(cache.fetchedAt.formatted(.relative(presentation: .named))). \(problem)",
                                  systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding([.horizontal, .top], Theme.spaceM)
                        }
                        content(cache)
                    } else if library.isLoading {
                        ProgressView("Reading \(channel.title) from YouTube…").controlSize(.small)
                    } else if let problem = library.problem {
                        ContentUnavailableView {
                            Label("YouTube Could Not Be Read", systemImage: "play.rectangle")
                        } description: { Text(problem) } actions: {
                            Button("Try Again") { Task { await library.refresh() } }.buttonStyle(.borderedProminent)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: "\(profile) \(channel.id)") { await library.open(profile: profile, channelID: channel.id) }
            } else if case .reconnect = store.youTube.statuses[profile] {
                ContentUnavailableView("Sign In to YouTube Again", systemImage: "play.rectangle",
                                       description: Text("This channel's numbers show again once you reconnect it."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("YouTube Is Not Connected", systemImage: "play.rectangle")
                } description: { Text("Connect the channel \(profile) posts to in Settings → Accounts.") } actions: {
                    Button("Open Settings…") {
                        settingsTab = "publishing"
                        openSettings()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
