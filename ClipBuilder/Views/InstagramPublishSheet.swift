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
    @State private var pickingCover = false

    /// The reel as the library has it now: the cover can change while this is open.
    private var reel: GeneratedVideoRecord { store.currentGeneratedVideo(video) }
    private var isDubbed: Bool { AISettingsJSON.decode(TimelineDocument.self, video.timelineJSON)?.dub?.enabled == true }
    private var language: String? { PublishLanguage.code(reel: video.language, spoken: store.projectLanguages.spoken) }
    private var youTube: YouTubeAccount { store.youTube }
    private var profileName: String { store.activeProfile.profileName }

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
                if youTube.connecting.contains(profileName) {
                    ProgressView().controlSize(.small)
                    Text("Finish in your browser").foregroundStyle(.secondary).lineLimit(1)
                    Button("Cancel") { youTube.cancelConnect(profile: profileName) }.controlSize(.small).lineLimit(1).fixedSize()
                } else {
                    Button("Connect YouTube…") { youTube.connect(profile: profileName) }
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .help("Sign in to Google in your browser, and tick the YouTube box")
                }
            }
        }
        if channel == nil, let problem = youTube.problem {
            Text(problem).font(.caption).foregroundStyle(.orange).lineLimit(3)
        }
        if toYouTube {
            TextField("YouTube title", text: $headline)
            Text("\(headline.count)/100. The caption below becomes the description. YouTube picks the cover.")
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
                VStack(alignment: .leading, spacing: 2) {
                    Label("Keep this Mac awake for Instagram", systemImage: "moon.zzz").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    Text("The post is sent from this Mac at \(dueAt.formatted(date: .omitted, time: .shortened)), with Clip Builder open. If the Mac sleeps for more than two hours past that, it is not posted and you are asked what to do.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Theme.spaceS).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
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
        accounts.first { $0.id == selectedAccountID } ?? usualAccount
    }
    /// Where reels in this language went before, else the profile's account.
    private var usualAccount: IGAccountRecord? {
        let name = PublishLanguage.account(for: language, remembered: store.activeProfile.instagramAccountByLanguage,
                                           accounts: accounts.map(\.username))
        return accounts.first { $0.username == name } ?? store.defaultInstagramPublishAccount
    }
    private var accountWarning: String? {
        toInstagram ? PublishLanguage.warning(code: language, chosen: selectedAccount?.username,
                                              remembered: store.activeProfile.instagramAccountByLanguage,
                                              accounts: accounts.map(\.username)) : nil
    }

    @ViewBuilder
    private var instagramOptions: some View {
        HStack {
            Toggle("Instagram", isOn: Binding(get: { wantsInstagram && connected }, set: { wantsInstagram = $0 }))
                .disabled(!connected)
            Spacer()
            if accounts.count > 1 {
                Picker("Account", selection: Binding(get: { selectedAccount?.id }, set: { selectedAccountID = $0 })) {
                    ForEach(accounts) { account in
                        Text("@\(account.username)").tag(Optional(account.id))
                    }
                }
                .labelsHidden().lineLimit(1).fixedSize()
                .help("The account this reel goes to. It is remembered for \(language.map(DubLanguageChoices.languageName) ?? "this language") reels.")
            } else if let account = selectedAccount {
                Text("@\(account.username)").foregroundStyle(.secondary).lineLimit(1)
            } else {
                // Connecting needs Meta's own pages: Settings walks through them.
                Button(store.settings.instagram.isGraphConnected ? "Choose Account…" : "Connect Instagram…") {
                    settingsTab = "instagram"
                    dismiss()
                    openSettings()
                }
                .controlSize(.small).lineLimit(1).fixedSize()
            }
        }
        if let accountWarning {
            Label(accountWarning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).lineLimit(2)
        }
        if toInstagram {
            Toggle("Also show in the main feed", isOn: $shareToFeed)
                .help("Off = the reel appears only in the Reels tab, not the profile feed")
                .padding(.leading, 20)
        }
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
                Text(ExportCard.title(filename: video.filename, language: video.language))
                    .foregroundStyle(.secondary).lineLimit(1).help(video.filename)
                if let label = PublishLanguage.label(code: language, dubbed: isDubbed) {
                    Text(label).font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .foregroundStyle(.white).background(Color.accentColor, in: Capsule())
                        .help("The language spoken in this reel")
                }
                Spacer()
            }
            .padding(16)
            Divider()

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    VideoThumbnail(url: video.url, time: reel.coverTime ?? 0)
                        .aspectRatio(9 / 16, contentMode: .fit)
                        .frame(width: 160)
                        .overlay(alignment: .bottomTrailing) {
                            DurationBadge(seconds: video.duration)
                        }
                    Text(reel.coverTime.map { "Cover: the frame at \($0.timecode)" } ?? "Cover: the first frame")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(width: 160, alignment: .leading)
                    Button("Pick Cover Frame…") { pickingCover = true }
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .help("Instagram shows this frame. YouTube picks its own.")
                }

                ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("Post to")
                    instagramOptions
                    youTubeOptions
                    Divider()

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
        .sheet(isPresented: $pickingCover) { CoverFrameSheet(video: reel) }
        .onAppear {
            caption = video.caption
            headline = PublishRules.youTubeTitle(from: video.caption,
                                                 fallback: video.url.deletingPathExtension().lastPathComponent)
            madeForKids = kidsByDefault
            altered = isDubbed
            selectedAccountID = usualAccount?.id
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
                    try await store.postToYouTube(video: reel, title: headline, description: caption,
                                                  madeForKids: madeForKids, altered: altered, dueAt: later ? dueAt : nil)
                    sent.insert(.youtube)
                }
                if toInstagram {
                    try Task.checkCancellation()
                    if later, let account = selectedAccount {
                        try await store.scheduleReel(video: reel, caption: caption, shareToFeed: shareToFeed,
                                                     account: account, dueAt: dueAt)
                    } else {
                        publish()
                    }
                    sent.insert(.instagram)
                    if let account = selectedAccount { store.rememberPublishAccount(account.username, language: language) }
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
        let video = reel, caption = caption, shareToFeed = shareToFeed
        store.jobs.start(.instagramPublish, title: "Publish to Instagram — \(video.filename)",
                         project: store.activeProject, profileGeneration: store.profileGeneration,
                         subjectID: "publish") { log in
            let result = try await store.publishReelToInstagram(video: video, caption: caption,
                                                                shareToFeed: shareToFeed, account: account, log: log)
            return .instagramPublished(permalink: result.permalink.flatMap { URL(string: $0) })
        }
    }
}
