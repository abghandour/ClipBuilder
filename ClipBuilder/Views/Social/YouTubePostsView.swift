import SwiftUI

/// Social → YouTube → Posts: the channel's videos with their numbers.
struct YouTubePostsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible
    @Environment(\.openURL) private var openURL

    enum SortOrder: String, CaseIterable, Identifiable {
        case recent = "Recent", views = "Views", likes = "Likes", comments = "Comments"
        var id: String { rawValue }

        func sorted(_ videos: [YouTubeVideo]) -> [YouTubeVideo] {
            switch self {
            case .recent: videos.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            case .views: videos.sorted { ($0.views ?? -1) > ($1.views ?? -1) }
            case .likes: videos.sorted { ($0.likes ?? -1) > ($1.likes ?? -1) }
            case .comments: videos.sorted { ($0.comments ?? -1) > ($1.comments ?? -1) }
            }
        }
    }

    @State private var sortOrder: SortOrder = .recent
    private var library: YouTubeLibrary { store.youTubeLibrary }

    var body: some View {
        YouTubePage { cache in
            if cache.videos.isEmpty {
                ContentUnavailableView("No Videos Yet", systemImage: "play.rectangle",
                                       description: Text("Choose Publish on an export to put it on YouTube."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 16, alignment: .top)], spacing: 16) {
                        ForEach(sortOrder.sorted(cache.videos)) { video in card(video) }
                    }
                    .padding(Theme.spaceL)
                }
            }
        }
        .screenTitle("YouTube — Posts", subtitle: subtitle)
        .toolbar { if pageVisible { toolbar } }
    }

    private var subtitle: String {
        guard let channel = library.cache?.channel else { return "" }
        return channel.title + (channel.subscribers.map { " · \($0.compactFormatted) subscribers" } ?? "")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem {
            Menu {
                Picker("Sort", selection: $sortOrder) { ForEach(SortOrder.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.inline)
            } label: {
                ToolbarBubbleLabel(text: "Sort: \(sortOrder.rawValue)", systemImage: "arrow.up.arrow.down")
            }
            .help("Order the videos")
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await library.refresh() } }
                .disabled(library.isLoading || library.cache == nil)
                .help("Read the videos and their numbers from YouTube again")
        }
    }

    private func card(_ video: YouTubeVideo) -> some View {
        Button { if let link = video.link { openURL(link) } } label: {
            VStack(alignment: .leading, spacing: 6) {
                YouTubeThumbnail(url: video.thumbnail)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
                    .overlay(alignment: .bottomTrailing) {
                        if let duration = video.duration, duration > 0 { DurationBadge(seconds: duration) }
                    }
                Text(video.title).font(.callout.weight(.medium)).lineLimit(2)
                HStack(spacing: 10) {
                    number("eye", video.views, "views")
                    number("hand.thumbsup", video.likes, "likes")
                    number("bubble.right", video.comments, "comments")
                    Spacer(minLength: 0)
                }
                .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: Theme.spaceXS) {
                    if video.shown != .isPublic {
                        Label(state(video), systemImage: video.shown == .scheduled ? "calendar.badge.clock" : "lock")
                            .foregroundStyle(video.shown == .scheduled ? Color.accentColor : .secondary)
                    }
                    if video.shown != .scheduled, let date = video.publishedAt {
                        Text(date.formatted(.relative(presentation: .named))).foregroundStyle(.tertiary)
                    }
                }
                .font(.caption2).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open on YouTube")
        .accessibilityLabel("Open \(video.title) on YouTube, \(state(video))")
    }

    private func state(_ video: YouTubeVideo) -> String {
        switch video.shown {
        case .isPublic: "Public"
        case .unlisted: "Unlisted"
        case .isPrivate: "Private"
        case .scheduled: "Public " + (video.goesPublicAt?.formatted(date: .abbreviated, time: .shortened) ?? "later")
        }
    }

    private func number(_ symbol: String, _ value: Int?, _ name: String) -> some View {
        Label(value.map(\.compactFormatted) ?? "–", systemImage: symbol)
            .labelStyle(.titleAndIcon).lineLimit(1).help(name.capitalized)
    }
}
