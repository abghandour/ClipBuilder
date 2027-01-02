import SwiftUI

/// Permanent window chrome, outside the split views so it cannot cover editing controls.
struct AppStatusBar: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("statusBar.logExpanded") private var logExpanded = false
    @AppStorage("statusBar.logChannel") private var channelFilter = ""
    @AppStorage("log.verbose") private var verboseLog = false

    @State private var publishToStop: UUID?

    private var lines: [AppLogLine] { AppLogChannels.lines(store.unifiedLog, channel: channelFilter) }
    private var activities: [StatusBarSummary.Activity] { StatusBarSummary.activities(store: store) }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            // One always-visible toolbar: provider lights, the running
            // activity (or the latest log line), and Show Log. Double-click
            // opens the drawer with every activity, the log and its tools.
            header
            if store.wizardFailureMessage != nil {
                GenerationFailureNotice().padding(Theme.spaceS)
            }
            if let completion = store.analysisCompletion {
                AnalysisCompletionNotice(completion: completion).padding(Theme.spaceS)
            }
            if logExpanded {
                ScrollView(.horizontal) {
                    HStack { ForEach(store.jobs.recoverable) { job in jobRecovery(job) } }
                        .padding(.horizontal, Theme.spaceM)
                }
                if activities.count > 1 {
                    Divider()
                    ScrollView {
                        VStack(spacing: Theme.spaceXS) {
                            ForEach(activities) { activity in
                                activityRow(activity)
                            }
                        }
                        .padding(.horizontal, Theme.spaceM)
                        .padding(.vertical, Theme.spaceXS)
                    }
                    .frame(height: min(CGFloat(activities.count) * 32 + 8, 136))
                }
                Divider()
                logControls
                AppLogDrawer(lines: lines).frame(height: 200)
            }
        }
        .background(.bar)
        // The beta's status bar carries the channel blue on its leading
        // edge, so a screenshot cropped to the content still tells the app.
        .overlay(alignment: .leading) {
            if AppChannel.current == .beta {
                Theme.projectTint.frame(width: 6).allowsHitTesting(false)
            }
        }
        .confirmationDialog("Stop publishing this reel?", isPresented: Binding(
            get: { publishToStop != nil }, set: { if !$0 { publishToStop = nil } }
        )) {
            Button("Stop Publishing", role: .destructive) {
                if let id = publishToStop { store.jobs.cancel(id) }
                publishToStop = nil
            }
            Button("Keep Publishing", role: .cancel) { publishToStop = nil }
        } message: {
            Text("This stops the upload or processing wait. If Instagram has already accepted the post, check the account before trying again.")
        }
        .onChange(of: store.googleDrive.revision) { store.refreshAll() }
        .onChange(of: store.googleDrive.jobs.map { "\($0.id):\($0.status.rawValue)" }) { old, _ in
            for job in store.googleDrive.jobs where !old.contains("\(job.id):\(job.status.rawValue)") {
                store.recordUnifiedLog(channel: "drive", text: "\(job.title): \(job.statusLabel)")
            }
        }
        .onChange(of: store.builderWizard?.identityMatches) { _, matches in
            if matches == false, let model = store.builderWizard, !model.identityMatches { model.dismiss() }
        }
    }

    private var teamChipHelp: String {
        let team = store.teamSync
        guard team.attached && team.signedIn else { return "Join a team or sign in" }
        if team.teamChangesWaiting > 0 && !team.paused {
            return "Teammates changed \(team.teamChangesWaiting) item\(team.teamChangesWaiting == 1 ? "" : "s"). Click to bring them in."
        }
        guard let at = team.lastSyncedAt else { return "Open Team settings" }
        let summary = team.lastSyncSummary ?? TeamSyncSummary.upToDate
        return "Last sync \(at.formatted(date: .omitted, time: .shortened)): \(summary)\nOpen Team settings"
    }

    private var header: some View {
        HStack(spacing: Theme.spaceS) {
            if AppChannel.current == .beta { Spacer().frame(width: 2) }
            BuildMarkerBadge()
            ProviderStatusRow(compact: true)
            Divider().frame(height: 16)
            if let first = activities.first {
                activityRow(first)
                    .frame(maxWidth: 560, alignment: .leading)
                if activities.count > 1 {
                    Text("+\(activities.count - 1)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .help(activities.dropFirst().map { "\(AppLogChannels.title($0.channel)): \($0.detail)" }
                            .joined(separator: "\n") + "\nDouble-click to see every activity")
                        .accessibilityLabel("\(activities.count - 1) more activities")
                }
            } else {
                Text(StatusBarSummary(store: store).title)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Theme.spaceS)
            if store.quitsWhenDone {
                Button("Quits When Done", systemImage: "xmark.circle") { store.stayOpen() }
                    .lineLimit(1).fixedSize()
                    .help("Clip Builder closes once the running work ends. Click to keep it open.")
            }
            // Recovery actions appear only when something needs recovering;
            // an always-present menu that is usually empty reads as broken.
            recoveryActions
            Button {
                if !store.teamSync.attached || !store.teamSync.signedIn {
                    store.teamSync.openJoin()
                } else if store.teamSync.teamChangesWaiting > 0, !store.teamSync.paused {
                    // "N new from team": the click is the moment they arrive.
                    store.teamSync.requestSync()
                } else {
                    UserDefaults.standard.set("team", forKey: "settings.selectedTab")
                    openSettings()
                }
            } label: {
                if let job = store.jobs.running.first(where: { $0.kind == .teamSync }) {
                    // A running cycle: a ring on the chip, not a log line per table.
                    HStack(spacing: 4) {
                        ProgressView(value: job.progress ?? 0).progressViewStyle(.circular).controlSize(.mini)
                        Text("Syncing…")
                    }
                    .lineLimit(1).fixedSize()
                } else {
                    Label(store.teamSync.status, systemImage: "person.2")
                        .lineLimit(1).fixedSize()
                }
            }
            .help(teamChipHelp)
            Button(logExpanded ? "Hide Log" : "Show Log",
                   systemImage: logExpanded ? "chevron.down" : "chevron.up", action: toggleLog)
                .help("Expand or collapse the App Log and every running activity. You can also double-click this bar.")
                .accessibilityValue(logExpanded ? "Expanded" : "Collapsed")
        }
        .controlSize(.small)
        .padding(.horizontal, Theme.spaceM)
        // A fixed height: the bar sits in the window root, and a height that
        // depends on its own content can oscillate between layout passes and
        // trip AppKit's update-constraints guard.
        .frame(height: 32)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: toggleLog)
        .accessibilityElement(children: .contain)
    }

    /// The log's own tools, shown with the log they act on.
    private var logControls: some View {
        HStack(spacing: Theme.spaceS) {
            Picker("App Log section", selection: $channelFilter) {
                Text("All sections").tag("")
                ForEach(AppLogChannels.available(in: store.unifiedLog, selection: channelFilter), id: \.self) { channel in
                    Text(AppLogChannels.title(channel)).tag(channel)
                }
            }
            .labelsHidden()
            .frame(width: 150)
            .help("Filter log messages by section")
            Text("\(lines.count) lines").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer(minLength: Theme.spaceS)
            Toggle("Verbose", isOn: $verboseLog)
                .toggleStyle(.checkbox)
                .help("Include the full AI prompt in logs")
            LogActions(isEmpty: lines.isEmpty, lines: { lines.map(AppLogDrawer.render) }) { store.clearUnifiedLog(channel: channelFilter) }
        }
        .controlSize(.small)
        .padding(.horizontal, Theme.spaceM)
        .frame(height: 28)
    }

    private func toggleLog() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { logExpanded.toggle() }
    }

    @ViewBuilder
    private var recoveryActions: some View {
        ForEach(Array(store.jobs.recoverable.prefix(3))) { job in jobRecovery(job) }
        ForEach(ScheduledPost.Platform.allCases) { platform in
            let count = store.publishing.needingAttention.count { $0.platform == platform }
            if count > 0 {
                Button("\(count) \(platform.name) Post\(count == 1 ? " Needs" : "s Need") You", systemImage: "exclamationmark.triangle.fill") {
                    store.openSchedule(platform)
                }
                .lineLimit(1).fixedSize()
                .help("Open Schedule to decide what happens to \(count == 1 ? "this post" : "these posts")")
            }
        }
        if !store.isPipelineRunning, !store.pipelineStage.isEmpty {
            if store.canResumePipeline {
                Button("Resume Pipeline") { store.resumePipeline() }
                    .help("Continue the stopped pipeline from where it left off")
            }
            Button("Dismiss Pipeline") { store.dismissPipelineBar() }
                .help("Clear the finished pipeline status")
        }
        if let status = store.igStatus, !status.running {
            Button("Dismiss Instagram") { store.dismissIGStatusBar() }
                .help("Clear the finished Instagram sync status")
        }
        if store.googleDrive.jobs.contains(where: { $0.status == .stopped || $0.status == .failed || $0.status == .reconnect }) {
            Menu("Transfers") {
                ForEach(store.googleDrive.jobs.filter { $0.status == .stopped || $0.status == .failed || $0.status == .reconnect }) { job in
                    Section(job.title) {
                        if job.status == .reconnect { OpenGoogleDriveSettingsButton() }
                        if !job.isAsset { Button("Resume") { store.googleDrive.resume(job.id) } }
                        Button("Dismiss") { store.googleDrive.cancel(job.id) }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Resume or dismiss stopped Google Drive transfers")
        }
        if let model = store.builderWizard, model.hasStatus {
            Menu("Copy Wizard Details", systemImage: "doc.on.clipboard") {
                Button("Copy Tool Outcomes") { copy(model.copyText(kind: .toolOutcomes)) }
                Button("Copy Everything") { copy(model.copyText(kind: .everything)) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .labelStyle(.iconOnly)
            .help("Copy Builder Wizard outcomes or the complete run details")
        }
    }

    @ViewBuilder private func jobRecovery(_ job: AppJob) -> some View {
        if job.status == .done, case .talkingHead(let made) = job.result {
            Button("Open in Nano") {
                store.jobs.markReviewed(job.id)
                store.openTalkingHeadInNeo(made)
            }
            .help(made.title.isEmpty ? "Open the video in Nano" : "Open the video in Nano with the title “\(made.title)”")
        }
        if job.status == .done {
            Button(job.projectID == nil || job.projectID == store.activeProjectID
                   ? "Review \(job.kind.shortTitle)" : "Review in \(job.projectName)") {
                store.jobs.requestReview(job.id)
            }
        }
        Button("Dismiss") { store.jobs.dismiss(job.id) }
            .help("Dismiss \(job.title)")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func activityRow(_ activity: StatusBarSummary.Activity) -> some View {
        HStack(spacing: Theme.spaceS) {
            Text(AppLogChannels.title(activity.channel)).fontWeight(.medium)
            Text("\(activity.project) · \(activity.detail)").lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let progress = activity.progress {
                ProgressView(value: min(1, max(0, progress))).frame(width: 140)
                    .accessibilityLabel("\(activity.detail) progress")
                Text(progress, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 36, alignment: .trailing)
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(activity.detail)
            }
            stopButton(activity)
        }
        .font(.caption)
        .controlSize(.small)
        .frame(height: 28)
    }

    @ViewBuilder
    private func stopButton(_ activity: StatusBarSummary.Activity) -> some View {
        switch activity.id {
        case "builder-wizard": Button("Stop") { store.builderWizard?.cancelRun() }
        case "pipeline": Button("Stop") { store.cancelPipeline() }
        case "analysis": Button("Stop") { store.cancelAnalysis() }
        case "builder": Button("Stop") { store.cancelBuilderRender() }
        case "wizard", "prefill": Button("Stop") { store.cancelWizard() }
        case "instagram-sync": Button("Stop") { store.cancelInstagramWork() }
        case "scheduled-post": Button("Stop") { store.publishing.stopCurrent() }
            .help("Stop the upload. Once Instagram is publishing, the post finishes.")
        case "instagram-analysis": Button("Stop") {
            for id in store.igAnalyzingMediaIDs { store.cancelInstagramAnalysis(mediaID: id) }
        }
        case "transcription": Button("Stop") {
            for id in store.transcribingVideoIDs { store.cancelTranscription(videoID: id) }
        }
        default:
            if let job = store.jobs.running.first(where: { "job-\($0.id)" == activity.id }) {
                Button("Stop") {
                    if job.kind == .instagramPublish { publishToStop = job.id }
                    else { store.jobs.cancel(job.id) }
                }
            } else if let job = store.googleDrive.jobs.first(where: { "drive-\($0.id)" == activity.id }) {
                Button("Stop") { store.googleDrive.stop(job.id) }
            }
        }
    }
}

/// Stable section names remain selectable even before the first message arrives.
enum AppLogChannels {
    static let known = ["curate", "app", "analysis", "wizard", "builder", "builder-wizard", "pipeline", "instagram", "instagram-analysis", "instagram-download", "instagram-reports", "builder-prefill", "builder-preview", "script-preview", "drive", "error"]

    static func title(_ channel: String) -> String {
        switch channel {
        case "curate": "AI Favorites"
        case "app": "App"
        case "analysis": "Analysis"
        case "wizard": "Generation"
        case "builder": "Builder Render"
        case "builder-wizard": "Builder Wizard"
        case "pipeline": "Wizard Pipeline"
        case "instagram": "Instagram"
        case "instagram-analysis": "Instagram Analysis"
        case "instagram-download": "Instagram Downloads"
        case "instagram-reports": "Instagram Reports"
        case "builder-prefill": "Builder Pre-fill"
        case "builder-preview": "Builder Preview"
        case "script-preview": "Script Preview"
        case "drive": "Google Drive"
        case "error": "Errors"
        default: channel
        }
    }

    static func available(in lines: [AppLogLine], selection: String) -> [String] {
        Array(Set(known + lines.map(\.channel) + (selection.isEmpty ? [] : [selection])))
            .sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
    }

    static func lines(_ lines: [AppLogLine], channel: String) -> [AppLogLine] {
        channel.isEmpty ? lines : lines.filter { $0.channel == channel }
    }
}

struct StatusBarSummary: Equatable {
    var title: String
    var detail: String?
    var symbol: String
    var tint: Color
    var busy: Bool
    var progress: Double?

    @MainActor
    init(store: AppStore) {
        if let first = Self.activities(store: store).first {
            title = "\(first.project) · \(first.detail)"
            detail = store.unifiedLog.last(where: { $0.channel == first.channel })?.text
            symbol = "circle.fill"; tint = Theme.createTint; busy = true; progress = first.progress
        } else {
            // The log has the rest: its last line, out of place here, reads like a fault.
            title = "Ready"
            detail = nil; symbol = "circle.fill"; tint = .secondary; busy = false; progress = nil
        }
    }

    struct Activity: Identifiable, Equatable {
        var id: String
        var channel: String
        var project: String
        var detail: String
        var progress: Double?
    }

    @MainActor
    static func activities(store: AppStore) -> [Activity] {
        var rows: [Activity] = []
        @MainActor func add(_ id: String, _ channel: String, _ title: String, _ running: Bool,
                 progress: Double? = nil, project: String? = nil) {
            if running {
                rows.append(Activity(id: id, channel: channel, project: project ?? store.activeProject?.name ?? "Project",
                                     detail: title, progress: progress))
            }
        }
        for job in store.jobs.running {
            add("job-\(job.id)", job.channel,
                job.statusLine.isEmpty ? job.title : "\(job.title) — \(job.statusLine)", true,
                progress: job.progress, project: job.projectName)
        }
        add("builder-wizard", "builder-wizard", store.builderWizard?.statusText ?? "Running Wizard",
            store.builderWizard?.busy == true)
        add("pipeline", "pipeline", store.pipelineStage.isEmpty ? "Running pipeline" : store.pipelineStage,
            store.isPipelineRunning, progress: store.pipelineProgress)
        add("instagram-sync", "instagram", store.igStatus?.stage ?? "Syncing Instagram",
            store.igStatus?.running == true || store.isFetchingInstagram || store.isImportingPeaceGrappler,
            progress: store.igStatus?.fraction)
        add("builder", "builder", "Rendering timeline", store.isBuilderRendering, project: store.builderRenderProjectName)
        add("builder-preview", "builder-preview", "Rendering exact preview", store.isBuilderPreviewRendering)
        add("analysis", "analysis", store.analysisStage.isEmpty ? "Analyzing" : store.analysisStage,
            store.isAnalyzing, progress: store.analysisProgress, project: store.analysisProjectName)
        add("prefill", "builder-prefill", "Pre-filling Builder from template", store.isPlanningIntoBuilder)
        add("wizard", "wizard", store.wizardStatus?.stage ?? "Generating video",
            store.isWizardRunning && !store.isPlanningIntoBuilder, progress: store.wizardStatus?.fraction,
            project: store.wizardProjectName)
        add("manual-build-render", "wizard", "Rendering manual build", store.isManualBuildRendering)
        add("manual-build-preview", "wizard", "Rendering manual build preview", store.isManualBuildPreviewRendering)
        add("transcription", "analysis", "Transcribing \(store.transcribingVideoIDs.count) videos", !store.transcribingVideoIDs.isEmpty)
        add("people", "analysis", store.peopleDetectionStage ?? "Detecting people", store.isDetectingPeople)
        add("framing", "analysis", "Detecting framing", store.isDetectingFraming, progress: store.framingProgress)
        add("research", "analysis", "Researching fights", !store.fightResearchInFlight.isEmpty)
        add("scoring", "analysis", "Scoring fights", !store.fightScoringInFlight.isEmpty)
        add("instagram-analysis", "instagram-analysis", "Analyzing \(store.igAnalyzingMediaIDs.count) reels", !store.igAnalyzingMediaIDs.isEmpty)
        add("instagram-download", "instagram-download", "Downloading \(store.igDownloadingMediaIDs.count) reels", !store.igDownloadingMediaIDs.isEmpty)
        add("instagram-reports", "instagram-reports", "Building reports", store.isLoadingIGReport)
        add("instagram-connect", "instagram", "Connecting Instagram", store.isConnectingInstagram)
        add("taste", "instagram", "Learning from reels", store.isStudyingTaste)
        add("performance", "instagram", "Distilling performance lessons", store.isDistillingPerformanceLessons)
        add("lessons", "wizard", "Distilling lessons", store.isDistillingLessons)
        add("house-style", "wizard", "Distilling house style", store.isDistillingHouseStyle)
        add("script-preview", "script-preview", "Running JSON preview", store.isScriptPreviewRunning)
        add("project", "app", "Loading project", store.isLoadingProject)
        add("update", "app", "Downloading update", store.isDownloadingUpdate)
        add("tools", "analysis", "Installing tools", store.isInstallingTools || !store.installingProviderCLIs.isEmpty)
        if let post = store.publishing.activity {
            add("scheduled-post", "instagram", "Posting \(post.title) — \(post.line)", true, project: post.profileName)
        }
        for job in store.googleDrive.jobs where job.status == .running || job.status == .waiting {
            add("drive-\(job.id)", "drive", job.title, true,
                progress: job.totalBytes == nil ? nil : job.progress, project: job.projectName)
        }
        add("drive-connect", "drive", "Connecting Google Drive", !store.googleDrive.connecting.isEmpty)
        return rows
    }
}

private struct AppLogDrawer: View {
    @Environment(AppStore.self) private var store
    let lines: [AppLogLine]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.spaceXS) {
                    if lines.isEmpty {
                        Text("No log entries in this section.").foregroundStyle(.secondary)
                            .padding(Theme.spaceS)
                    }
                    ForEach(lines) { line in
                        HStack(alignment: .top, spacing: Theme.spaceS) {
                            Text(Self.clock.string(from: line.time)).foregroundStyle(.secondary)
                            Text(AppLogChannels.title(line.channel)).foregroundStyle(.secondary)
                                .frame(width: 140, alignment: .leading)
                            logText(line)
                        }
                        .font(.caption.monospaced())
                        .padding(.horizontal, Theme.spaceM)
                        .id(line.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Theme.spaceXS)
            }
            .onChange(of: lines.last?.id, initial: true) { _, last in
                if let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func logText(_ line: AppLogLine) -> some View {
        if line.text.hasPrefix("VIDEO:"), let name = line.text.dropFirst(6).split(separator: ":").first {
            Button(String(name), systemImage: "play.rectangle") {
                if let url = store.generatedVideoURL(named: String(name)) { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.plain)
            .help("Open this export")
        } else {
            Text(line.text)
                .foregroundStyle(line.channel == "error" || line.text.hasPrefix("DONE:error") ? Color.red : .primary)
                .textSelection(.enabled)
        }
    }

    static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static func render(_ line: AppLogLine) -> String {
        "\(clock.string(from: line.time)) [\(AppLogChannels.title(line.channel))] \(line.text)"
    }
}

/// A finished (or stopped) analysis stays visible until dismissed: the
/// Sources row of an already analyzed video looks the same before and after
/// a run, so the status bar says what happened and where to look.
private struct AnalysisCompletionNotice: View {
    @Environment(AppStore.self) private var store
    let completion: AppStore.AnalysisCompletion

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            Label(completion.stopped ? "Analysis stopped" : completion.failed > 0 ? "Analysis finished with errors" : "Analysis finished",
                  systemImage: completion.stopped ? "stop.circle.fill" : completion.failed > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(completion.stopped ? Color.secondary : completion.failed > 0 ? .orange : .green)
            VStack(alignment: .leading, spacing: 1) {
                Text(completion.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                // Why, not only that: the log is a click further than most people go.
                if let reason = completion.reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .help(reason)
                }
            }
            Spacer(minLength: Theme.spaceS)
            if let provider = completion.signInProvider {
                Button("Sign In to \(AICatalog.provider(provider)?.label ?? provider)…") {
                    let again = store.analysisRetry
                    store.analysisCompletion = nil
                    store.openProviderSignIn(provider, retry: again.map { .init(title: "Analyze Again", run: $0) })
                }
                .controlSize(.small)
                .lineLimit(1).fixedSize()
                .help("Signs in, checks that the provider answers, then offers to run this analysis again")
            } else if !completion.stopped {
                Button("Open Scenes") {
                    store.selectedSection = .scenes
                    store.analysisCompletion = nil
                }
                .controlSize(.small)
                .help("Show the scenes and people this analysis produced")
            }
            Button("Dismiss") { store.analysisCompletion = nil }
                .controlSize(.small)
                .help("Hide this notice")
        }
        .accessibilityElement(children: .combine)
    }
}
