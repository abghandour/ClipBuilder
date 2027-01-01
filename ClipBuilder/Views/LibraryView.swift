import SwiftUI

/// Generated-videos library: browse, play, copy captions, leave wizard
/// feedback, delete.
struct LibraryView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible

    private enum SortOrder: String, CaseIterable {
        case newest = "Newest"
        case longest = "Longest"
        case shortest = "Shortest"
    }

    @State private var folders: [OutputFolder] = []
    @State private var folderBuildVersion = 0
    @State private var selectedFolder: String? = "all"
    @State private var driveSelection: Set<Int64> = []
    @State private var playing: GeneratedVideoRecord?
    @State private var deleting: GeneratedVideoRecord?
    @State private var reviewTarget: GeneratedVideoRecord?
    @State private var publishTarget: GeneratedVideoRecord?
    @State private var coverTarget: GeneratedVideoRecord?
    @State private var formatExportTarget: GeneratedVideoRecord?
    @State private var hookTarget: GeneratedVideoRecord?
    /// The chip chosen on each language group's card (group id to video id).
    @State private var chosenVersion: [String: Int64] = [:]
    @State private var filter = ExportCard.Filter.all
    @State private var query = ""
    /// Where each export was posted, and the usual views of the posted ones.
    @State private var posted: [PostedReel] = []
    @State private var usualViews: Double?

    private var sorted: [GeneratedVideoRecord] {
        let membership = OutputFolders.membership(for: selectedFolder, in: folders)
        let videos = store.generatedVideos.filter { membership.contains($0.id) }
        switch SortOrder(rawValue: store.outputsSort) ?? .newest {
        case .newest: return videos
        case .longest: return videos.sorted { $0.duration > $1.duration }
        case .shortest: return videos.sorted { $0.duration < $1.duration }
        }
    }

    var body: some View {
        HSplitView {
            OutputFolderList(folders: folders, selection: $selectedFolder)
                .rememberedPaneWidth("pane.outputs.folders", min: 190, initial: 240, max: 340)
                .frame(maxHeight: .infinity)
            outputGrid
                .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: store.generatedVideos.map(\.instagramMediaID)) { await loadPosted() }
        .onChange(of: store.publishing.posts.count(where: { $0.recorded })) { Task { await loadPosted() } }
        .onChange(of: store.generatedVideos, initial: true) { usualViews = ExportCard.usualViews(store.generatedVideos.compactMap(\.instagramStats)) }
        .onChange(of: store.generatedVideos) {
            rebuildFolders()
            chosenVersion = OutputLanguageGroups.pruned(chosenVersion, cards: OutputLanguageGroups.cards(store.generatedVideos))
        }
        .onChange(of: store.scenesVersion) { rebuildFolders() }
        .onChange(of: store.timelines) { rebuildFolders() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in rebuildFolders() }
        .onChange(of: selectedFolder) {
            UserDefaults.standard.set(selectedFolder ?? "all", forKey: folderStorageKey)
            driveSelection = []
            store.outputsScrollID = nil
        }
        .screenTitle("Exports", subtitle: "\(sorted.count) of \(store.generatedVideos.count) videos")
        .askAI(ExportsAssistant(), pageState: assistantState)
        .onAssistantCommand("exports.") { runAssistantCommand($0) }
        .toolbar {
            if pageVisible {
                ToolbarItem {
                    DriveMediaMenu(media: sorted.filter { driveSelection.contains($0.id) }.map(\.driveMedia))
                        .disabled(driveSelection.isEmpty)
                        .help("Select exports using More or the context menu, then upload the selection")
                }
                ToolbarItem {
                    // A named menu instead of a bare Picker — the toolbar showed
                    // only the selected value ("Newest") with nothing saying what
                    // the control was.
                    Menu {
                        Picker("Sort", selection: Binding(
                            get: { SortOrder(rawValue: store.outputsSort) ?? .newest },
                            set: {
                                store.outputsSort = $0.rawValue
                                store.persistActiveProjectState()
                            }
                        )) {
                            ForEach(SortOrder.allCases, id: \.self) { order in
                                Text(order.rawValue).tag(order)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        ToolbarBubbleLabel(text: "Sort: \((SortOrder(rawValue: store.outputsSort) ?? .newest).rawValue)",
                                           systemImage: "arrow.up.arrow.down")
                    }
                    .help("Order the exports")
                }
            }
        }
        .onChange(of: store.activeProjectID) {
            driveSelection = []
            restoreFolder()
        }
        .onChange(of: store.profileGeneration) {
            driveSelection = []
            restoreFolder()
        }
        .sheet(item: $playing) { video in
            PlayerSheet(url: video.url, title: video.filename)
        }
        .sheet(item: $reviewTarget) { video in
            ReviewSheet(video: video)
        }
        .sheet(item: $publishTarget) { video in
            InstagramPublishSheet(video: video)
        }
        .sheet(item: $coverTarget) { video in
            CoverFrameSheet(video: video)
        }
        .sheet(item: $formatExportTarget) { video in
            SocialFormatExportSheet(video: video)
        }
        .sheet(item: $hookTarget) { video in
            HookVariantReadout(groupID: video.variantGroupID ?? "")
        }
        // Hook for scripts/capture_help_screenshots.sh: accessibility-tree
        // clicking is too flaky to reach the review sheet, so screenshot
        // captures launch the app with this argument instead.
        .onAppear {
            restoreFolder()
            if CommandLine.arguments.contains("--auto-open-review"), reviewTarget == nil {
                reviewTarget = store.generatedVideos.first
            }
        }
        .onDisappear { folderBuildVersion &+= 1 }
        .confirmationDialog(
            "Delete \(deleting?.filename ?? "video")?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            let versions = deleting.map(languageVersions) ?? []
            if let deleting, versions.count > 1 {
                // A language group: this language, or every language.
                let name = OutputLanguageGroups.languageName(deleting) ?? OutputLanguageGroups.chip(deleting)
                Button("Delete \(name) Only", role: .destructive) {
                    store.deleteGeneratedVideo(deleting, removeFile: true)
                    self.deleting = nil
                }
                Button("Delete All \(versions.count) Languages", role: .destructive) {
                    for version in versions { store.deleteGeneratedVideo(version, removeFile: true) }
                    self.deleting = nil
                }
                Button("Remove \(name) from Exports Only") {
                    store.deleteGeneratedVideo(deleting, removeFile: false)
                    self.deleting = nil
                }
            } else {
                Button("Remove from Exports and Delete File", role: .destructive) {
                    if let deleting { store.deleteGeneratedVideo(deleting, removeFile: true) }
                    deleting = nil
                }
                Button("Remove from Exports Only") {
                    if let deleting { store.deleteGeneratedVideo(deleting, removeFile: false) }
                    deleting = nil
                }
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            let versions = deleting.map(languageVersions) ?? []
            if versions.count > 1 {
                Text("This reel has \(versions.count) language versions (\(versions.map(OutputLanguageGroups.chip).joined(separator: " · "))). Delete only the one shown on the card, or all of them with their files.")
            }
        }
    }

    // MARK: - Ask AI

    private struct TallyKey: Equatable {
        var membership: Set<Int64>
        var videos: [GeneratedVideoRecord]
    }
    @State private var tallyMemo = MemoBox<TallyKey, ExportsAssistant.Tally>()

    /// The shown folder's videos, newest first, and their gaps.
    private var tally: ExportsAssistant.Tally { tally(for: selectedFolder) }

    private func tally(for folder: String?) -> ExportsAssistant.Tally {
        let membership = OutputFolders.membership(for: folder, in: folders)
        return tallyMemo(TallyKey(membership: membership, videos: store.generatedVideos)) {
            ExportsAssistant.tally(store.generatedVideos.filter { membership.contains($0.id) })
        }
    }

    /// What Ask AI reads from this page (ExportsAssistant).
    private var assistantState: AssistantPageState {
        let tally = tally
        let targets = tally.targets
        var values = ["folder": selectedFolder ?? "all",
                      "folders": ExportsAssistant.encodeFolders(folders.map { ($0.id, $0.title) })]
        let ids: [(String, Int64?)] = [("target.newest", targets.newest), ("target.cover", targets.cover),
                                       ("target.flagged", targets.flagged), ("target.noText", targets.noText),
                                       ("target.publish", targets.publish), ("target.hooks", targets.hooks),
                                       ("target.review", targets.review)]
        for (key, id) in ids { values[key] = id.map(String.init) ?? "" }
        let newest = targets.newest.flatMap { id in store.generatedVideos.first { $0.id == id } }
        values["newest"] = newest?.filename ?? ""
        let flags = ["newest.published": newest?.instagramMediaID != nil,
                     "newest.publishable": newest.map(ExportsAssistant.isPublishable) ?? true]
        return AssistantPageState(counts: tally.counts, flags: flags, values: values)
    }

    private func runAssistantCommand(_ command: AssistantCommand) {
        // Ask AI settings patch (ExportsAssistant.settings) first, so an
        // action sent with a folder change picks its video in that folder.
        // The targets come from that folder directly, not from @State read
        // back in the same pass.
        var folder = selectedFolder
        if let requested = command.settings?["selectedFolder"] {
            folder = OutputFolders.resolvedSelection(requested, in: folders)
            selectedFolder = folder
        }
        let targets = tally(for: folder).targets
        let folderName = folders.first { $0.id == (folder ?? "all") }?.title ?? "this folder"
        func video(_ id: Int64?, _ none: String) -> GeneratedVideoRecord? {
            guard let found = id.flatMap({ id in store.generatedVideos.first { $0.id == id } }) else {
                store.presentNotice("Ask AI", none)
                return nil
            }
            return found
        }
        func writePostText(_ video: GeneratedVideoRecord) {
            guard !store.isWritingPostText(for: video) else {
                store.presentNotice("Ask AI", "Already writing post text for \(video.filename).")
                return
            }
            store.writePostText(for: video)
        }
        let empty = "\(folderName) has no videos."
        switch command.actionID {
        case "exports.publish":
            publishTarget = video(targets.publish, "No video in \(folderName) is ready to publish.") ?? publishTarget
        case "exports.cover":
            coverTarget = video(targets.cover, "Every video in \(folderName) has a cover frame.") ?? coverTarget
        case "exports.review": reviewTarget = video(targets.review, empty) ?? reviewTarget
        case "exports.flags": if let video = video(targets.flagged, "No video in \(folderName) has review flags.") { store.openInBuilder(video) }
        case "exports.builder": if let video = video(targets.newest, empty) { store.openInBuilder(video) }
        case "exports.hooks.compare":
            hookTarget = video(targets.hooks, "No video in \(folderName) has a hook comparison.") ?? hookTarget
        case "exports.text":
            if let video = video(targets.noText, "Every video in \(folderName) has post text.") { writePostText(video) }
        case "exports.publish.newest":
            guard let video = video(targets.newest, empty) else { return }
            if let problem = ExportsAssistant.newestProblem(command.actionID, name: video.filename,
                                                           published: video.instagramMediaID != nil,
                                                           publishable: ExportsAssistant.isPublishable(video)) {
                store.presentNotice("Ask AI", problem)
            } else {
                publishTarget = video
            }
        case "exports.cover.newest": coverTarget = video(targets.newest, empty) ?? coverTarget
        case "exports.text.newest": if let video = video(targets.newest, empty) { writePostText(video) }
        default: break
        }
    }

    private var folderStorageKey: String { "outputs.folder.\(store.activeProfile.profileName)" }

    private func restoreFolder() {
        selectedFolder = UserDefaults.standard.string(forKey: folderStorageKey) ?? "all"
        rebuildFolders()
    }

    private func rebuildFolders() {
        folderBuildVersion &+= 1
        let version = folderBuildVersion
        let generation = store.profileGeneration
        let projectID = store.activeProjectID
        let records = store.generatedVideos
        let scenes = store.historyScenes
        let timelines = store.timelines
        Task {
            let refreshed = await Task.detached(priority: .userInitiated) {
                OutputFolders.build(records: records, scenes: scenes, timelines: timelines)
            }.value
            guard !Task.isCancelled, version == folderBuildVersion,
                  generation == store.profileGeneration, projectID == store.activeProjectID else { return }
            folders = refreshed
            selectedFolder = OutputFolders.resolvedSelection(selectedFolder, in: refreshed)
        }
    }

    private func loadPosted() async {
        let generation = store.profileGeneration
        guard let database = store.database, let found = try? await database.fetchPostedReels(),
              generation == store.profileGeneration else { return }
        posted = found
    }

    private func shows(_ card: OutputLanguageGroups.Card) -> Bool {
        filter.shows(card.members.map(status)) && ExportCard.matches(query, in: card.members.flatMap {
            [ExportCard.title(filename: $0.filename, language: $0.language), $0.filename, $0.caption]
        })
    }

    /// All, To post and Posted beside the find field; a menu where the
    /// segments do not fit.
    private func filterBar(_ cards: [OutputLanguageGroups.Card]) -> some View {
        let statuses = cards.map { $0.members.map(status) }
        let picker = Picker("Show", selection: $filter) {
            ForEach(ExportCard.Filter.allCases, id: \.self) { choice in
                Text("\(choice.rawValue) \(statuses.count(where: choice.shows))").tag(choice)
            }
        }
        .labelsHidden()
        return HStack(spacing: Theme.spaceM) {
            ViewThatFits(in: .horizontal) {
                picker.pickerStyle(.segmented).fixedSize()
                picker.pickerStyle(.menu).fixedSize()
            }
            Spacer(minLength: 0)
            FindField(prompt: "Find a reel", text: $query)
        }
        .padding(.horizontal, Theme.spaceM).padding(.top, Theme.spaceM)
    }

    @ViewBuilder private var outputGrid: some View {
        if store.generatedVideos.isEmpty {
            ContentUnavailableView("No Exports Yet", systemImage: "film.stack",
                description: Text("Finished videos from the AI Wizard and Builder will appear here."))
        } else if sorted.isEmpty {
            ContentUnavailableView("No videos in this folder", systemImage: "folder",
                description: Text(selectedFolder == "favorites" ? "Use the heart on a video to add it to Favorites." : "Choose another folder to browse your exports."))
        } else {
            // Language versions of one reel share a card.
            let cards = OutputLanguageGroups.cards(sorted)
            let shown = cards.filter(shows)
            VStack(spacing: 0) {
                filterBar(cards)
                if shown.isEmpty {
                    ContentUnavailableView {
                        Label("No Reels Found", systemImage: "magnifyingglass")
                    } description: {
                        Text("Nothing in this folder matches.")
                    } actions: {
                        Button("Show All") { query = ""; filter = .all }
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: Theme.spaceM, alignment: .top)], spacing: Theme.spaceM) {
                            ForEach(shown) { card in
                                self.card(for: OutputLanguageGroups.selected(in: card, chosen: card.groupID.flatMap { chosenVersion[$0] }),
                                          versions: card.isGroup ? card.members : [])
                                    .id(card.id)
                            }
                        }
                        .padding(Theme.spaceM)
                        .scrollTargetLayout()
                    }
                    .scrollPosition(id: Binding(get: { store.outputsScrollID }, set: { store.outputsScrollID = $0 }))
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// Opening in the Builder replaces whatever is on its timeline — confirm
    /// first unless the timeline is empty.
    /// Share the rendered file through the system share sheet; the caption
    /// rides along as the message body where the target shows one.
    @ViewBuilder
    private func shareLink(_ video: GeneratedVideoRecord) -> some View {
        if video.caption.isEmpty {
            ShareLink(item: video.url) { Label("Share", systemImage: "square.and.arrow.up") }
        } else {
            ShareLink(item: video.url, message: Text(video.caption)) { Label("Share", systemImage: "square.and.arrow.up") }
        }
    }

    /// "N to review": opens the video in the Builder, whose inspector lists
    /// the flagged moments with Jump buttons.
    private func reviewBadge(_ video: GeneratedVideoRecord, count: Int) -> some View {
        Button {
            store.openInBuilder(video)
        } label: {
            Label("\(count) to review", systemImage: "flag.fill")
                .font(.caption)
                .lineLimit(1)
                .fixedSize()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.orange)
        .help("Open in the Builder to check the \(count) flagged moment\(count == 1 ? "" : "s")")
    }

    /// "Compare hooks": this render is one opening of a hook comparison.
    private func hookBadge(_ video: GeneratedVideoRecord) -> some View {
        HStack(spacing: Theme.spaceXS) {
            if let label = video.hookLabel {
                Text("Hook: \(label)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Button {
                hookTarget = video
            } label: {
                Label("Compare hooks", systemImage: "rectangle.split.3x1")
                    .font(.caption)
                    .lineLimit(1)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .help("Compare this reel's openings: Instagram numbers side by side and your pick")
        }
    }

    /// Every version in `video`'s language group in the library (itself
    /// alone outside a group), for Delete's "all languages".
    private func languageVersions(_ video: GeneratedVideoRecord) -> [GeneratedVideoRecord] {
        guard let group = video.languageGroupID else { return [video] }
        return OutputLanguageGroups.ordered(store.generatedVideos.filter { $0.languageGroupID == group })
    }

    /// EN · ES · AR: a chip per language version; the chosen one is what
    /// Play, Share, Publish, Review and the More menu act on.
    private func languageChips(_ versions: [GeneratedVideoRecord], selected: GeneratedVideoRecord) -> some View {
        HStack(spacing: Theme.spaceXS) {
            ForEach(versions) { version in
                let isSelected = version.id == selected.id
                let name = OutputLanguageGroups.languageName(version)
                Button {
                    if let group = version.languageGroupID { chosenVersion[group] = version.id }
                } label: {
                    Text(OutputLanguageGroups.chip(version))
                        .font(.caption.weight(.semibold)).monospaced()
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background(isSelected ? Color.accentColor : Color.primary.opacity(0.1), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(name.map { "Show the \($0) version; the card's buttons act on it" } ?? "Show this version")
                .accessibilityLabel(name ?? OutputLanguageGroups.chip(version))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func card(for video: GeneratedVideoRecord, versions: [GeneratedVideoRecord] = []) -> some View {
        let status = status(video)
        let isHere = FootageAvailability.isPresent(path: video.path)
        VStack(alignment: .leading, spacing: 8) {
            Button {
                playing = video
            } label: {
                VideoThumbnail(url: video.url,
                               time: video.coverTime ?? min(0.5, video.duration / 2))
                    .accessibilityLabel("Play \(video.filename)")
                    .aspectRatio(9 / 16, contentMode: .fit)
                    .overlay {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(.white.opacity(0.85))
                            .shadow(radius: 4)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        DurationBadge(seconds: video.duration)
                    }
            }
            .buttonStyle(.plain)

            // Title on the left, the AI details button at the far right of
            // the same line.
            HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
                Text(ExportCard.title(filename: video.filename, language: video.language))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .help(video.filename)
                Spacer(minLength: 0)
                Button(video.favorite ? "Remove from Favorites" : "Add to Favorites",
                       systemImage: video.favorite ? "heart.fill" : "heart") {
                    store.setGeneratedVideoFavorite(video, favorite: !video.favorite)
                }
                .labelStyle(.iconOnly).buttonStyle(.plain)
                .foregroundStyle(video.favorite ? Color.accentColor : Color.secondary)
                .help(video.favorite ? "Remove from Favorites" : "Add to Favorites")
                AIInfoButton(output: video)
            }

            HStack(spacing: Theme.spaceS) {
                if versions.count > 1 { languageChips(versions, selected: video) }
                if let day = ExportCard.day(video.generatedAt) {
                    Text(day).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                Spacer(minLength: 0)
            }
            if let takeID = video.selectionTakeID {
                WizardSelectionOutputLink(takeID: takeID)
            }
            statusLine(video, status: status, isHere: isHere)
            let reviewCount = video.reviewFlags.count { !ReelQualityReport.isOpeningRule($0.message) }
            if reviewCount > 0 { reviewBadge(video, count: reviewCount) }
            if let lipSync = video.qualityReport?.lipSync, let warning = lipSync.warning {
                Label(warning, systemImage: "mouth")
                    .font(.caption).foregroundStyle(.orange).lineLimit(1)
                    .help(lipSync.detail ?? warning)
            }

            if video.variantGroupID != nil {
                hookBadge(video)
            }
            ForEach(store.publishing.waitingPosts(for: video.id, profile: store.activeProfile.profileName)) { post in
                Button { store.openSchedule(post.platform) } label: {
                    ScheduledPostStatus(post: post).font(.caption)
                }
                .buttonStyle(.plain)
                .help("Open Schedule")
            }

            if !video.caption.isEmpty {
                Text(video.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            HStack(spacing: Theme.spaceS) {
                switch status {
                case .posted:
                    Button("See Results") { store.requestedSection = resultsSection(status) }
                        .help("The numbers of your posts, in Reports")
                case .scheduled(let platform, _):
                    Button("Change…") { store.openSchedule(platform) }
                        .help("Change the time or cancel it, in Schedule")
                case .notPosted:
                    Button("Publish…") { publishTarget = video }
                        .buttonStyle(.borderedProminent)
                        .disabled(!isHere)
                        .help(isHere ? "Post this reel now or pick a time" : Self.fileMissing)
                    shareLink(video)
                        .labelStyle(.titleOnly)
                        .disabled(!isHere)
                        .help(isHere ? "Send the rendered video with Messages, AirDrop, Mail or another app" : Self.fileMissing)
                }
                Spacer(minLength: 0)
                Menu("More", systemImage: "ellipsis") {
                    driveSelectionAction(video)
                    Button("Open in Builder", systemImage: "hammer") {
                        store.openInBuilder(video)
                    }
                    Button("Pick Cover Frame…", systemImage: "rectangle.on.rectangle") {
                        coverTarget = video
                    }
                    Button("Review", systemImage: "hand.thumbsup") {
                        reviewTarget = video
                    }
                    Button("Publish…", systemImage: "paperplane") {
                        publishTarget = video
                    }
                    .disabled(!isHere)
                    Button("Export Other Formats or Subtitles…", systemImage: "rectangle.stack") {
                        formatExportTarget = video
                    }
                    Menu("Change Speed", systemImage: "gauge.with.dots.needle.67percent") {
                        Section("Makes a faster copy, music included") {
                            ForEach(ReelSpeed.choices, id: \.self) { speed in
                                Button(ReelSpeed.label(speed)) { store.changeSpeed(of: video, to: speed) }
                            }
                        }
                    }
                    if !video.caption.isEmpty {
                        Button("Copy Caption", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(video.caption, forType: .string)
                        }
                    }
                    Button(video.caption.isEmpty ? "Write Post Text" : "Rewrite Post Text", systemImage: "text.bubble") {
                        store.writePostText(for: video)
                    }
                    .disabled(store.isWritingPostText(for: video))
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([video.url])
                    }
                    shareLink(video)
                    Divider()
                    Button("Delete…", systemImage: "trash", role: .destructive) {
                        deleting = video
                    }
                }
                .labelStyle(.iconOnly)
                .menuIndicator(.hidden)
                .help("Everything else you can do with this reel")
            }
            .controlSize(.small)
            .lineLimit(1)
            .fixedSize(horizontal: false, vertical: true)
        }
        .safeAreaInset(edge: .bottom) {
            if video.driveFileID != nil {
                DriveMediaMenu(media: [video.driveMedia])
                    .padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
        .padding(Theme.cardPadding)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay {
            if driveSelection.contains(video.id) {
                RoundedRectangle(cornerRadius: Theme.cardRadius)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityAddTraits(driveSelection.contains(video.id) ? .isSelected : [])
        .contextMenu {
            driveSelectionAction(video)
            if video.driveFileID != nil { DriveMediaMenu(media: [video.driveMedia]) }
            Button("Open in Builder") {
                store.openInBuilder(video)
            }
            Button("Pick Cover Frame…") {
                coverTarget = video
            }
            Button("Publish…") {
                publishTarget = video
            }
            .disabled(!FootageAvailability.isPresent(path: video.path))
            Button("Export Other Formats or Subtitles…") {
                formatExportTarget = video
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([video.url])
            }
        }
    }

    private static let fileMissing = "The file is not on this Mac. Download it from its Drive menu, or make the reel again."

    private func status(_ video: GeneratedVideoRecord) -> ExportCard.Status {
        ExportCard.status(videoID: video.id, instagramMediaID: video.instagramMediaID, posted: posted,
                        waiting: store.publishing.waitingPosts(for: video.id, profile: store.activeProfile.profileName)
                            .map { ($0.platform, $0.dueAt) })
    }

    private func resultsSection(_ status: ExportCard.Status) -> SidebarSection {
        if case .posted(.youtube, _) = status { .youTubeReports } else { .instagramReports }
    }

    /// Posted and how it did, when it goes out, or the one thing worth a look.
    @ViewBuilder
    private func statusLine(_ video: GeneratedVideoRecord, status: ExportCard.Status, isHere: Bool) -> some View {
        let note = video.qualityReport?.note
        Group {
            switch status {
            case .posted(let platform, let date):
                Label("Posted on \(platform.name)\(date.map { " \(ExportCard.day($0))" } ?? "")", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if platform == .instagram, let result = ExportCard.result(video.instagramStats, usual: usualViews) {
                    Text(result).foregroundStyle(.primary)
                }
            case .scheduled(let platform, let date):
                Label("\(platform.name) \(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))",
                      systemImage: "clock")
                    .foregroundStyle(.secondary)
            case .notPosted:
                if !isHere {
                    Label("The file is not on this Mac", systemImage: "video.slash").foregroundStyle(.orange).help(Self.fileMissing)
                } else if let note {
                    Label(note, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                        .help((video.qualityReport?.details ?? []).joined(separator: "\n"))
                } else {
                    Text("Not posted").foregroundStyle(.secondary)
                }
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    private func driveSelectionAction(_ video: GeneratedVideoRecord) -> some View {
        Button(driveSelection.contains(video.id) ? "Remove from Drive Selection" : "Select for Drive Actions") {
            if driveSelection.contains(video.id) { driveSelection.remove(video.id) }
            else { driveSelection.insert(video.id) }
        }
    }

}
