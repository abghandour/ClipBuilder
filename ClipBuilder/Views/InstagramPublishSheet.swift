import SwiftUI

/// Publish a Library video to Instagram, YouTube or both: edit the text and
/// each platform's choices, now or at a set time. The
/// store owns publishing after this setup closes and keeps the permalink for
/// review; `PublishScheduler` owns scheduled posts and everything for YouTube.
struct InstagramPublishSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let video: GeneratedVideoRecord

    @State private var caption = ""
    @State private var shareToFeed = true

    @State private var selectedAccountID: Int64?
    @State private var later = false
    @State private var dueAt = Date().addingTimeInterval(3600)
    @State private var scheduling = false
    @State private var scheduleError: String?
    @State private var sending: Task<Void, Never>?
    @AppStorage("publish.toInstagram") private var wantsInstagram = true
    @AppStorage("publish.toYouTube") private var wantsYouTube = false
    @AppStorage("publish.youtube.madeForKids") private var kidsByDefault = false
    @AppStorage("settings.selectedTab") private var settingsTab = "profile"
    @Environment(\.openSettings) private var openSettings
    /// Platforms this sheet already handed off, when another one failed.
    @State private var sent: Set<ScheduledPost.Platform> = []
    @State private var headline = ""
    @State private var madeForKids = false
    @State private var altered = false

    private var waiting: [ScheduledPost] {
        store.publishing.waitingPosts(for: video.id, profile: store.activeProfile.profileName)
    }
    private var channel: YouTubeChannel? { store.youTube.channel(profile: store.activeProfile.profileName) }
    private var toInstagram: Bool { wantsInstagram && connected && !sent.contains(.instagram) }
    private var toYouTube: Bool { wantsYouTube && channel != nil && !sent.contains(.youtube) }

    private var problem: String? {
        if !toInstagram, !toYouTube { return "Choose where to post." }
        if toInstagram {
            if later {
                if let problem = store.scheduleProblem(video: video, caption: caption, account: selectedAccount, dueAt: dueAt) {
                    return problem
                }
            } else if caption.count > PublishRules.captionLimit {
                return "The caption is over \(PublishRules.captionLimit) characters."
            }
        }
        guard toYouTube else { return nil }
        return store.youTubeProblem(video: video, title: headline, description: caption, dueAt: later ? dueAt : nil)
    }

    @ViewBuilder
    private var youTubeOptions: some View {
        HStack {
            Toggle("YouTube", isOn: Binding(get: { wantsYouTube && channel != nil }, set: { wantsYouTube = $0 }))
                .disabled(channel == nil)
            Spacer()
            if let channel {
                Text(channel.title).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Button("Connect YouTube…") {
                    settingsTab = "publishing"
                    dismiss()
                    openSettings()
                }
                .controlSize(.small).lineLimit(1).fixedSize()
            }
        }
        if toYouTube {
            TextField("YouTube title", text: $headline)
            Text("\(headline.count)/100. The caption above becomes the description. YouTube picks the cover.")
                .font(.caption2).foregroundStyle(headline.count > 100 ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
            YouTubeAudienceToggles(madeForKids: $madeForKids, altered: $altered)
        }
    }

    /// When to post: now, or a time with this account's best slots at hand.
    @ViewBuilder
    private var timing: some View {
        Picker("When", selection: $later) {
            Text("Post Now").tag(false)
            Text("Schedule").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        ForEach(waiting) { ScheduledPostStatus(post: $0).font(.caption) }
        if later {
            DatePicker("Post at", selection: $dueAt, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                .fixedSize()
            if let benchmarks = store.igBenchmarks, !benchmarks.bestPostingSlots.isEmpty,
               selectedAccount?.username.caseInsensitiveCompare(benchmarks.username) == .orderedSame {
                HStack(spacing: 6) {
                    Text("Best times").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    ForEach(benchmarks.bestPostingSlots) { slot in
                        Button(slot.label) {
                            if let date = PublishRules.nextDate(for: slot, after: Date()) { dueAt = date }
                        }
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .help("The next \(slot.label), when this account's reels reached the most")
                    }
                }
            }
            if toInstagram {
                Text("Instagram: Clip Builder must be open and the Mac awake at that time. Up to two hours late it posts by itself; after that it asks you.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if toYouTube {
                Text("YouTube: uploads privately now and goes public at that time by itself.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if let text = scheduleError ?? problem {
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var accounts: [IGAccountRecord] { store.instagramPublishAccounts }
    private var selectedAccount: IGAccountRecord? {
        accounts.first { $0.id == selectedAccountID } ?? store.defaultInstagramPublishAccount
    }
    private var connected: Bool { selectedAccount != nil }

    /// What the account's own numbers say about timing and hashtags.
    @ViewBuilder
    private func publishTips(_ benchmarks: AccountBenchmarks) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !benchmarks.bestPostingSlots.isEmpty {
                Label("Best times to post: " + benchmarks.bestPostingSlots.map(\.label).joined(separator: ", ")
                      + " (your local time — where this account's reels reached the most)",
                      systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if benchmarks.topHashtags.contains(where: { $0.lift >= 1 }) {
                HStack(spacing: 8) {
                    Button("Add Top Hashtags") { addTopHashtags(benchmarks) }
                        .lineLimit(1)
                        .fixedSize()
                        .controlSize(.small)
                        .help("Appends the hashtags that ride this account's best-reaching posts")
                    Text(benchmarks.topHashtags.filter { $0.lift >= 1 }.prefix(5).map(\.tag).joined(separator: " "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func addTopHashtags(_ benchmarks: AccountBenchmarks) {
        let present = Set(ReportHTML.matches(#"(#[\p{L}0-9_]+)"#, in: caption).map { $0[0].lowercased() })
        let missing = benchmarks.topHashtags.filter { $0.lift >= 1 }.prefix(6).map(\.tag)
            .filter { !present.contains($0.lowercased()) }
        guard !missing.isEmpty else { return }
        caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
            + (caption.isEmpty ? "" : "\n") + missing.joined(separator: " ")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Publish", systemImage: "paperplane")
                    .font(.headline)
                    .lineLimit(1)
                    .fixedSize()
                Spacer()
                if accounts.count > 1 {
                    Picker("Account", selection: $selectedAccountID) {
                        ForEach(accounts) { account in
                            Text("@\(account.username)").tag(Optional(account.id))
                        }
                    }
                    .labelsHidden()
                    .lineLimit(1)
                    .fixedSize()
                    .help("The account this reel publishes to")
                } else if let account = selectedAccount {
                    Label("@\(account.username)", systemImage: "person.crop.circle.badge.checkmark")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .help("The connected account this reel publishes to")
                }
            }
            .padding(16)
            Divider()

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    VideoThumbnail(url: video.url, time: video.coverTime ?? 0)
                        .aspectRatio(9 / 16, contentMode: .fit)
                        .frame(width: 160)
                        .overlay(alignment: .bottomTrailing) {
                            DurationBadge(seconds: video.duration)
                        }
                    Text(video.coverTime == nil ? "Cover: the first frame. Choose one with Pick Cover Frame on the export."
                         : "Cover: the frame you chose.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(width: 160, alignment: .leading)
                }

                ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if toYouTube, !connected {
                        EmptyView()
                    } else if !connected, store.settings.instagram.isGraphConnected {
                        Label("Choose which connected account this profile uses in Settings → Social first.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } else if !connected {
                        Label("No Instagram account is connected. Connect a business/creator account in Settings → Instagram (the token needs the instagram_content_publish permission).",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }

                    HStack(spacing: Theme.spaceS) {
                        SectionLabel("Caption")
                        Spacer(minLength: 0)
                        let writing = store.isWritingPostText(for: video)
                        if writing {
                            ProgressView().controlSize(.small)
                        }
                        Button(caption.isEmpty ? "Write Post Text" : "Rewrite") {
                            var seed = video
                            seed.caption = caption
                            store.writePostText(for: seed)
                        }
                        .controlSize(.small)
                        .disabled(writing)
                        .help(caption.isEmpty ? "Ask the model for the caption and hashtags"
                              : "Ask the model for a fresh caption; the edited text above is what it replaces")
                        MiniModelButton(tasks: ["captions"])
                    }
                    TextEditor(text: $caption)
                        .font(.body)
                        .frame(minHeight: 100, maxHeight: 160)
                        .padding(4)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                    Text("\(caption.count)/2200")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(caption.count > 2200 ? AnyShapeStyle(.red)
                                                              : AnyShapeStyle(.tertiary))
                        .frame(maxWidth: .infinity, alignment: .trailing)

                    Toggle("Instagram", isOn: Binding(get: { wantsInstagram && connected }, set: { wantsInstagram = $0 }))
                        .disabled(!connected)
                    if toInstagram {
                        Toggle("Also show in the main feed", isOn: $shareToFeed)
                            .help("Off = the reel appears only in the Reels tab, not the profile feed")
                            .padding(.leading, 20)
                    }
                    youTubeOptions

                    if let benchmarks = store.igBenchmarks,
                       selectedAccount?.username.caseInsensitiveCompare(benchmarks.username) == .orderedSame {
                        publishTips(benchmarks)
                    }

                    Divider()
                    timing
                }
                }
            }
            .padding(16)
            .frame(maxHeight: .infinity, alignment: .top)

            Divider()
            HStack {
                Spacer()
                if scheduling { ProgressView().controlSize(.small) }
                Button(later ? "Schedule" : "Publish Now", systemImage: later ? "calendar.badge.clock" : "paperplane.fill",
                       action: send)
                    .lineLimit(1)
                    .fixedSize()
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(scheduling || problem != nil
                              || (!later && toInstagram && store.isPublishingToInstagram))
            }
            .padding(16)
        }
        .frame(width: 620, height: 680)
        .appJobSetupPresentation()
        .modalCloseButton { dismiss() }
        .onDisappear { sending?.cancel() }
        .onAppear {
            caption = video.caption
            headline = PublishRules.youTubeTitle(from: video.caption,
                                                 fallback: video.url.deletingPathExtension().lastPathComponent)
            madeForKids = kidsByDefault
            selectedAccountID = store.defaultInstagramPublishAccount?.id
        }
        .task { await store.youTube.refresh(profile: store.activeProfile.profileName) }
        // A finished write lands in the field.
        .onChange(of: store.currentGeneratedVideo(video).caption) { _, fresh in
            if !fresh.isEmpty { caption = fresh }
        }
        .onChange(of: accounts.map(\.id)) {
            selectedAccountID = selectedAccount?.id
        }
    }

    /// The sheet stays up for the copy, which is quick, so a refusal is
    /// shown beside the time that caused it.
    private func send() {
        scheduling = true
        scheduleError = nil
        sending = Task {
            defer { scheduling = false }
            do {
                if toYouTube {
                    try await store.postToYouTube(video: video, title: headline, description: caption,
                                                  madeForKids: madeForKids, altered: altered, dueAt: later ? dueAt : nil)
                    sent.insert(.youtube)
                }
                if toInstagram {
                    try Task.checkCancellation()
                    if later, let account = selectedAccount {
                        try await store.scheduleReel(video: video, caption: caption, shareToFeed: shareToFeed,
                                                     account: account, dueAt: dueAt)
                    } else {
                        publish()
                    }
                    sent.insert(.instagram)
                }
                dismiss()
            } catch {
                scheduleError = error.userMessage
            }
        }
    }

    private func publish() {
        guard let account = selectedAccount else { return }
        let store = store
        let video = video, caption = caption, shareToFeed = shareToFeed
        store.jobs.start(.instagramPublish, title: "Publish to Instagram — \(video.filename)",
                         project: store.activeProject, profileGeneration: store.profileGeneration,
                         subjectID: "publish") { log in
            let result = try await store.publishReelToInstagram(video: video, caption: caption,
                                                                shareToFeed: shareToFeed, account: account, log: log)
            return .instagramPublished(permalink: result.permalink.flatMap { URL(string: $0) })
        }
    }
}
