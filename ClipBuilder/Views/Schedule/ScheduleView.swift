import SwiftUI

/// Where a scheduled post stands, in one line: used here, on export cards
/// and in the Publish sheet.
struct ScheduledPostStatus: View {
    let post: ScheduledPost

    private var time: String { post.dueAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) }

    private var parts: (text: String, symbol: String, color: Color) {
        switch post.state {
        case .scheduled:
            if post.attempts > 0 { ("Trying again shortly", "arrow.clockwise", .orange) }
            else if post.platform.publishesByItself { ("Waiting to upload", "arrow.up.circle", .accentColor) }
            else { ("Scheduled \(time)", "calendar.badge.clock", .accentColor) }
        case .uploading: ("Uploading", "arrow.up.circle", .accentColor)
        case .publishing: ("Publishing", "paperplane", .accentColor)
        case .handed: ("Goes public \(time)", "calendar.badge.checkmark", .accentColor)
        case .posted: ("Posted \((post.postedAt ?? post.dueAt).formatted(date: .abbreviated, time: .shortened))",
                       "checkmark.circle.fill", .green)
        case .cancelling: ("Cancelling", "xmark.circle", .secondary)
        case .cancelled: ("Cancelled", "xmark.circle", .secondary)
        case .attention:
            switch post.attention {
            case .missed: ("Missed \(time)", "exclamationmark.triangle.fill", .orange)
            case .unclear: ("May already be posted", "questionmark.circle.fill", .orange)
            case .moved: ("Confirm this post", "exclamationmark.triangle.fill", .orange)
            case .stopped: ("Stopped", "stop.circle", .orange)
            case .failed, nil: ("Not posted", "exclamationmark.triangle.fill", .red)
            }
        }
    }

    var body: some View {
        Label("\(post.platform.name): \(parts.text)", systemImage: parts.symbol)
            .foregroundStyle(parts.color)
            .lineLimit(1)
    }
}

/// One platform's scheduled posts, from every profile: a week at a glance, then the
/// posts that need the user, the ones waiting and the ones that went out.
struct ScheduleView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible
    let platform: ScheduledPost.Platform
    @State private var weekStart = ScheduleWeek.start(of: Date())
    @State private var editing: ScheduledPost?
    @State private var postingNow: ScheduledPost?

    private var posts: [ScheduledPost] { store.publishing.posts.filter { $0.platform == platform } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceL) {
                if store.publishing.postsElsewhere {
                    Label("Another copy of Clip Builder is open and does the posting. If you close it, this one takes over.",
                          systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                SocialReconnectNotice(platform: platform)
                weekHeader
                weekGrid
                if posts.isEmpty {
                    ContentUnavailableView("Nothing Scheduled", systemImage: "calendar.badge.clock",
                        description: Text("Choose Publish on an export, then Schedule, to post it at a set time."))
                        .frame(maxWidth: .infinity)
                } else {
                    section("Needs you", posts.filter { $0.state == .attention })
                    section("Waiting", posts.filter { $0.isOpen && $0.state != .attention })
                    section("Done", posts.filter { !$0.isOpen }.sorted { ($0.postedAt ?? $0.dueAt) > ($1.postedAt ?? $1.dueAt) })
                }
            }
            .padding(Theme.spaceL)
        }
        .screenTitle("\(platform.name) — Schedule", subtitle: subtitle)
        .sheet(item: $editing) { ScheduledPostEditor(post: $0) }
        .confirmationDialog("Post \(postingNow?.title ?? "") now?", isPresented: Binding(
            get: { postingNow != nil }, set: { if !$0 { postingNow = nil } }), presenting: postingNow) { post in
                Button(post.attention == .unclear && !post.platform.publishesByItself ? "Post Again" : "Post Now") { store.publishing.postNow(post) }
                Button("Not Now", role: .cancel) {}
            } message: { post in
                Text(post.attention == .unclear && !post.platform.publishesByItself
                     ? "Instagram may already have this reel. Check \(post.accountLabel) first: posting again could put it there twice."
                     : "It goes to \(post.accountLabel) on \(post.platform.name) right away and is public.")
            }
    }

    private var subtitle: String {
        let open = posts.count(where: \.isOpen)
        return open == 0 ? "" : "\(open) waiting"
    }

    private var weekHeader: some View {
        HStack(spacing: Theme.spaceS) {
            Text(ScheduleWeek.title(weekStart)).font(.headline).lineLimit(1).fixedSize()
            Spacer()
            Button("Previous Week", systemImage: "chevron.left") { move(-1) }.labelStyle(.iconOnly).help("Previous week")
            Button("This Week") { weekStart = ScheduleWeek.start(of: Date()) }.lineLimit(1).fixedSize()
            Button("Next Week", systemImage: "chevron.right") { move(1) }.labelStyle(.iconOnly).help("Next week")
        }
    }

    private func move(_ weeks: Int) {
        weekStart = Calendar.current.date(byAdding: .weekOfYear, value: weeks, to: weekStart) ?? weekStart
    }

    private var weekGrid: some View {
        HStack(alignment: .top, spacing: Theme.spaceXS) {
            ForEach(ScheduleWeek.days(from: weekStart), id: \.self) { day in
                let today = Calendar.current.isDateInToday(day)
                VStack(alignment: .leading, spacing: Theme.spaceXS) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated).day()))
                        .font(.caption.weight(today ? .bold : .regular))
                        .foregroundStyle(today ? Color.accentColor : .secondary)
                        .lineLimit(1)
                    ForEach(ScheduleWeek.posts(posts, on: day)) { post in chip(post) }
                    Spacer(minLength: 0)
                }
                .padding(Theme.spaceXS)
                .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.mediaRadius))
            }
        }
    }

    private func chip(_ post: ScheduledPost) -> some View {
        Button { if post.isEditable { editing = post } } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(post.dueAt.formatted(date: .omitted, time: .shortened)).font(.caption2.bold().monospacedDigit())
                Text(post.title).font(.caption2)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.spaceXS)
            .background(color(post).opacity(0.18), in: RoundedRectangle(cornerRadius: Theme.chipRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(post.title) · \(post.platform.name) · \(post.accountLabel)")
    }

    private func color(_ post: ScheduledPost) -> Color {
        switch post.state {
        case .posted: .green
        case .attention: .orange
        default: .accentColor
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ posts: [ScheduledPost]) -> some View {
        if !posts.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                Text(title).font(.headline)
                ForEach(posts) { post in
                    ScheduledPostRow(post: post, edit: { editing = post }, postNow: { postingNow = post })
                }
            }
        }
    }
}

nonisolated enum ScheduleWeek {
    static func start(of date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    static func days(from start: Date, calendar: Calendar = .current) -> [Date] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// Cancelled posts leave the calendar; posted ones stay on their day.
    static func posts(_ posts: [ScheduledPost], on day: Date, calendar: Calendar = .current) -> [ScheduledPost] {
        posts.filter { $0.state != .cancelled && calendar.isDate($0.dueAt, inSameDayAs: day) }
    }

    static func title(_ start: Date, calendar: Calendar = .current) -> String {
        let end = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        return (start..<end).formatted(.interval.day().month(.abbreviated).year())
    }
}

private struct ScheduledPostRow: View {
    @Environment(AppStore.self) private var store
    let post: ScheduledPost
    let edit: () -> Void
    let postNow: () -> Void
    @State private var video: URL?
    @State private var removing = false

    var body: some View {
        HStack(alignment: .top, spacing: Theme.spaceM) {
            Group {
                if let video, post.isOpen {
                    VideoThumbnail(url: video, time: post.coverTime ?? 0)
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.mediaRadius))
                }
            }
            .frame(width: 45, height: 80)
            VStack(alignment: .leading, spacing: 3) {
                Text(post.headline.isEmpty ? post.title : post.headline).font(.callout.weight(.medium)).lineLimit(1)
                ScheduledPostStatus(post: post).font(.caption)
                Text("\(post.accountLabel) · \(post.profileName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let message = post.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !post.caption.isEmpty {
                    Text(post.caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: Theme.spaceS)
            buttons
        }
        .padding(Theme.cardPadding)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .task(id: post.id) { video = await store.publishing.videoURL(post) }
    }

    private var buttons: some View {
        HStack(spacing: Theme.spaceXS) {
            if post.state == .handed, let link = post.permalink.flatMap(URL.init(string:)) {
                Link("View on YouTube", destination: link)
            }
            if post.isEditable {
                if post.attention == .unclear {
                    Button("It's Posted") { store.publishing.markPosted(post) }
                        .help("You found it on the account: mark it as posted")
                }
                Button(post.state == .attention ? "Reschedule…" : "Edit…", action: edit)
                Button(post.attention == .unclear && !post.platform.publishesByItself ? "Post Again…" : "Post Now…", action: postNow)
                Button("Cancel Post", role: .destructive) { store.publishing.cancel(post) }
                    .help(post.state == .handed ? "It stays on YouTube as a private video." : "Take it off the schedule. The export stays in Exports.")
                if post.platform.publishesByItself, post.attention == .stopped || post.attention == .unclear, post.containerID != nil {
                    Button("Remove…") { removing = true }
                        .help("Take it off this list without asking YouTube")
                }
            } else if post.isRunning {
                ProgressView().controlSize(.small)
            } else {
                if let link = post.permalink.flatMap(URL.init(string:)) {
                    Link("View on \(post.platform.name)", destination: link)
                }
                Button("Remove") { store.publishing.remove(post) }
                    .help("Take it off this list; nothing changes on \(post.platform.name)")
            }
        }
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize()
        .confirmationDialog("Remove \(post.headline) from this list?", isPresented: $removing) {
            Button("Remove", role: .destructive) { store.publishing.remove(post) }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("YouTube is not told. If the video still has a publishing time there, it goes public then. Check YouTube Studio first.")
        }
    }
}

private struct ScheduledPostEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let post: ScheduledPost
    @State private var draft: ScheduledPost
    @State private var failure: String?

    init(post: ScheduledPost) {
        self.post = post
        var draft = post
        draft.dueAt = max(post.dueAt, Date().addingTimeInterval(600))
        _draft = State(initialValue: draft)
    }

    private var problem: String? {
        if draft.dueAt <= Date() { return "Choose a time in the future." }
        if post.platform == .youtube {
            return PublishRules.youTubeProblem(title: draft.headline, description: draft.caption)
        }
        guard let connection = store.settings.instagram.connection(for: post.accountName) else {
            return "@\(post.accountName) is not connected. Reconnect it in Settings → Instagram."
        }
        return PublishRules.captionProblem(draft.caption) ?? PublishRules.tokenProblem(connection, dueAt: draft.dueAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text(post.title).font(.headline).lineLimit(1)
            Text("\(post.platform.name) · \(post.accountLabel)").font(.caption).foregroundStyle(.secondary)
            if post.platform == .youtube {
                TextField("Title", text: $draft.headline)
            }
            TextEditor(text: $draft.caption)
                .font(.body)
                .frame(height: 160)
                .padding(4)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            if post.platform == .youtube { YouTubeAudienceToggles(madeForKids: $draft.madeForKids, altered: $draft.altered) }
            DatePicker("Post at", selection: $draft.dueAt, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                .fixedSize()
            if let text = problem ?? failure {
                Label(text, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 460)
        .modalCloseButton { dismiss() }
        .onChange(of: draft) { failure = nil }
    }

    private func save() {
        // Its time may have passed while this was open.
        failure = problem
        guard failure == nil else { return }
        var approved = draft
        approved.headline = draft.headline.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await store.publishing.reschedule(approved)
                dismiss()
            } catch {
                failure = error.userMessage
            }
        }
    }
}

/// The two answers YouTube asks every uploader for.
struct YouTubeAudienceToggles: View {
    @Binding var madeForKids: Bool
    @Binding var altered: Bool

    var body: some View {
        Toggle("Made for kids", isOn: $madeForKids)
            .help("YouTube requires this answer. It turns off comments and personalized ads.")
        Toggle("Realistic AI-made or altered content", isOn: $altered)
            .help("Turn on for things such as a cloned or dubbed voice of a real person. YouTube adds a label.")
    }
}
