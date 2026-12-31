import SwiftUI

/// Routes a finished job to its review sheet. The rich reviews own their whole
/// layout (title, close button, footer), so this adds nothing around them —
/// a second title and button row made the sheet overflow its window.
struct AppJobReviewSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let job: AppJob

    var body: some View {
        Group {
            switch job.result {
            case .report(let report):
                AIReportReview(job: job, report: report)
            case .dub(let review):
                DubReviewSheet(jobID: job.id, review: review)
            case .dubWords(let words):
                DubWordsSheet(suggested: words, job: (job.id, job.profileGeneration))
            case let .favorites(candidates, proposals, provenance):
                AIFavoritesReviewSheet(jobID: job.id, candidates: candidates, proposals: proposals, provenance: provenance)
            case let .soundbites(video, items, provenance):
                SoundbiteReviewSheet(jobID: job.id, video: video, soundbites: items, provenance: provenance)
            case let .duplicateReport(videos, groups, provenance):
                DuplicateReviewSheet(jobID: job.id, videos: videos, groups: groups, provenance: provenance)
            case .fileNames(let suggestions):
                FileNameReviewSheet(jobID: job.id, suggestions: suggestions)
            case let .gapReport(sections, provenance):
                GapReportReviewSheet(jobID: job.id, sections: sections, provenance: provenance)
            case let .profileStarter(result, provenance):
                ProfileStarterReviewSheet(jobID: job.id, result: result, provenance: provenance)
            case let .coverFrames(video, candidates, provenance):
                CoverFrameReviewSheet(jobID: job.id, video: video, candidates: candidates, provenance: provenance)
            case .fightResearch(let video):
                FightResearchReviewSheet(jobID: job.id, video: video)
            case .personResearch(let outcomes):
                PersonResearchReviewSheet(jobID: job.id, generation: job.profileGeneration, outcomes: outcomes)
            case .textLooks(let imported):
                TextLookNamesSheet(jobID: job.id, generation: job.profileGeneration, imported: imported)
            case let .hookVariants(groupID, alternatives, provenance):
                HookVariantReadout(groupID: groupID, jobID: job.id, alternatives: alternatives, provenance: provenance)
            case .fightStory(let review):
                FightStoryReviewSheet(jobID: job.id, review: review)
            case .roughCut(let review):
                RoughCutReviewSheet(jobID: job.id, review: review)
            case .techniqueAnalysis(let review):
                TechniqueReviewSheet(jobID: job.id, generation: job.profileGeneration, review: review)
            default:
                simple
            }
        }
        .onAppear { store.jobs.reviewDidAppear(job.id) }
    }

    /// Results with nothing to decide: a permalink or a list of written files.
    private var simple: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text(job.title)
                .font(.headline)
            switch job.result {
            case .instagramPublished(let permalink):
                Text("Published to Instagram.")
                    .font(.callout)
                if let permalink {
                    HStack(spacing: 10) {
                        Link("View on Instagram", destination: permalink)
                        Button("Copy Link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(permalink.absoluteString, forType: .string)
                        }
                    }
                }
            case .resourceExport(let url): files([url])
            case .socialExport(let urls): files(urls)
            case .resourceImport(let summary):
                Text(summary.message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            case .talkingHead(let made):
                Text(made.title.isEmpty ? "The reel is made, without a title." : "The reel is made with the title “\(made.title)”.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Open it in Nano to change the title or the clip and generate it again.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            default:
                Text(job.statusLine.isEmpty ? "Finished." : job.statusLine)
                    .font(.callout)
            }
            HStack {
                Spacer()
                if case .talkingHead(let made) = job.result {
                    Button("Open in Nano") {
                        store.jobs.markReviewed(job.id)
                        dismiss()
                        store.openTalkingHeadInNeo(made)
                    }
                    .help("Open the video in Nano with the same recipe and title")
                }
                Button("Done") { store.jobs.markReviewed(job.id); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .help("Close this result and clear it from the status bar")
            }
        }
        .padding(Theme.spaceL)
        .frame(minWidth: 440, idealWidth: 480)
        .modalCloseButton { dismiss() }
    }

    private func files(_ urls: [URL]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(urls, id: \.self) { url in
                    HStack {
                        Text(url.lastPathComponent)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
            }
        }
        .frame(maxHeight: 260)
    }
}

/// Setup sheets block automatic review until their dismissal has completed.
private struct AppJobSetupPresentation: ViewModifier {
    @Environment(AppStore.self) private var store
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { store.jobs.setupPresentations.insert(id) }
            .onDisappear { store.jobs.setupPresentations.remove(id) }
    }
}

extension View {
    func appJobSetupPresentation() -> some View { modifier(AppJobSetupPresentation()) }
}

private struct AIReportReview: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let job: AppJob
    let report: AIReportRecord
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text("AI Report").font(.title2.bold())
            Text(report.prompt).font(.headline)
            Text("\(report.provider) · \(report.createdAt.formatted())")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LearnedRichTextView(text: report.markdown)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Discard", role: .destructive) {
                    store.jobs.markReviewed(job.id)
                    dismiss()
                }
                Button("Keep") { keep() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
            .disabled(saving)
        }
        .padding(Theme.spaceL)
        .frame(width: 720, height: 620)
        .interactiveDismissDisabled(saving)
    }

    private func keep() {
        guard !saving, job.profileGeneration == store.profileGeneration, let database = store.database else { return }
        saving = true
        Task {
            do {
                try await database.saveIGAIReport(report)
                guard job.profileGeneration == store.profileGeneration else { return }
                if store.igSelectedAccountID != report.accountID {
                    store.selectInstagramAccount(report.accountID)
                }
                store.pendingIGAIReport = report
                store.selectedSection = .instagramReports
                store.jobs.markReviewed(job.id)
                dismiss()
            } catch {
                guard job.profileGeneration == store.profileGeneration else { return }
                saving = false
                store.presentError("Could not save AI report", error)
            }
        }
    }
}
