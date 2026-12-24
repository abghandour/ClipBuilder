import SwiftUI

/// The last step: the Generate, Preview and Edit buttons, pinned under the
/// preview, never collapsed, enabled while the reel has items, whatever
/// section is open. What Generate will make is `MiniGenerateSummary`, the
/// preview column's Summary tab.
struct MiniGeneratePanel: View {
    @Environment(AppStore.self) private var store
    @Binding var settings: MiniWizardSettings
    let flow: MiniWizardFlow
    let projectID: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // One row, or Generate over the other two when the pane is narrow.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.spaceS) {
                    generateButton
                    roughCutButton
                    openInEditorButton
                }
                VStack(alignment: .leading, spacing: Theme.spaceS) {
                    generateButton
                    HStack(spacing: Theme.spaceS) {
                        roughCutButton
                        openInEditorButton
                    }
                }
            }
            .padding(Theme.spaceM)
            .frame(maxWidth: .infinity, alignment: .leading)
            if noProjectDubs {
                NoProjectDubLanguagesNotice().padding([.horizontal, .bottom], Theme.spaceM)
            }
            ReviewedGenerateBar(panel: .express, videoIDs: flow.video.map { [$0.id] } ?? [])
                .padding([.horizontal, .bottom], Theme.spaceM)
        }
        .disabled(store.isWizardRunning)
    }

    /// The settings a run uses now: a dub that follows the project reads its languages.
    private var runSettings: MiniWizardSettings {
        store.resolvingProjectDubs(settings, flow: flow)
    }

    /// The dub languages Generate makes; empty with dub off.
    private var dubLanguages: [String] {
        let run = runSettings
        return run.dub ? run.effectiveDubLanguages : []
    }

    /// Dub on, following the project, with no language to dub into. A
    /// muted source (no speech to dub) is not the project's lack.
    private var noProjectDubs: Bool {
        settings.dub && LanguageTarget.followsProject(settings.dubLanguagesFrom) && !settings.mutesSource(for: flow)
            && !runSettings.dub
    }

    /// Plain with dub off; split with dub on (every language, or one).
    @ViewBuilder private var generateButton: some View {
        let dubs = dubLanguages
        if dubs.isEmpty {
            Button {
                generate(languages: nil)
            } label: {
                Text(flow.generateButtonTitle(keptCount: store.miniReelItems.count)).lineLimit(1).fixedSize()
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.miniReelItems.isEmpty || store.isWizardBatchJobRunning(projectID: projectID))
        } else {
            GenerateLanguagesButton(videoIDs: flow.video.map { [$0.id] } ?? [], dubLanguages: dubs) { languages in
                generate(languages: languages)
            }
            .disabled(store.miniReelItems.isEmpty || store.isWizardBatchJobRunning(projectID: projectID))
        }
    }

    /// Checks the transcript reviews of the source first.
    private func generate(languages: [LanguageTarget]?) {
        let settings = runSettings
        let flow = flow
        let all = dubLanguages
        let dubs = languages.map { $0.compactMap(\.dubLanguage) } ?? all
        // A dub checks voices first; the dubbing alert's Skip drops a language.
        store.generateCheckingTranscripts(panel: .express, videos: flow.video.map { [$0] } ?? [],
                                          captions: settings.captions, dubLanguages: dubs,
                                          lipSync: settings.dub && settings.lipSync) { [store] skipped in
            store.generateMiniReel(settings: settings, flow: flow,
                                   languages: UnreviewedTranscriptNotice.targets(requested: languages, allDubs: all, skipping: skipped))
        }
    }

    /// The same reel as an editable Builder timeline, every setting applied.
    private var openInEditorButton: some View {
        Button {
            store.generateMiniReel(settings: runSettings, flow: flow, mode: .openInEditor)
        } label: {
            Label("Edit", systemImage: "hammer").lineLimit(1).fixedSize()
        }
        .disabled(store.miniReelItems.isEmpty || store.isWizardBatchJobRunning(projectID: projectID))
        .help("Edit: open this reel as a Builder timeline with every setting applied, without rendering it")
    }

    /// Preview, next to Generate: a small plain render of the same reel so
    /// framing and focus can be checked in motion before the final render.
    private var roughCutButton: some View {
        Button {
            store.generateMiniReel(settings: runSettings, flow: flow, mode: .roughCut)
        } label: {
            Text("Render Preview").lineLimit(1).fixedSize()
        }
        .disabled(store.miniReelItems.isEmpty || store.isWizardBatchJobRunning(projectID: projectID))
        .help("Render Preview: a quick small render of this reel to check framing and focus in motion, without \(WizardRoughCut.leftOut); nothing is saved")
    }

}

/// What Generate will make: the run summary card with the effective settings.
struct MiniGenerateSummary: View {
    @Environment(AppStore.self) private var store
    let settings: MiniWizardSettings
    let flow: MiniWizardFlow
    let run: MiniWizardRun

    /// What Generate makes: a dub that follows the project reads its languages.
    private var effectiveSettings: MiniWizardSettings {
        store.resolvingProjectDubs(settings, flow: flow).effective(for: flow,
            introAvailable: store.bumpers.contains { $0.placements.contains(.intro) },
            outroAvailable: store.bumpers.contains { $0.placements.contains(.outro) })
    }

    var body: some View {
        RunSummaryCard(
            summary: flow.runSummaryCard(candidates: run.candidates, exchangeCount: run.keptCount, settings: effectiveSettings,
                profilePlatforms: store.activeProfile.defaultRenderSettings.platformSafeArea.platforms,
                brollCount: MiniBRollRules.pieces(run).reduce(0) { $0 + $1.cuts.count },
                reelCount: store.miniReelItems.count),
            accessibilityText: flow.runSummary(candidates: run.candidates, exchangeCount: run.keptCount,
                                               settings: effectiveSettings, reelCount: store.miniReelItems.count))
    }
}

/// New, at the right end of the step tabs: back to an empty Express page.
/// Asks first when there is anything to lose.
struct MiniStartOverButton: View {
    @Environment(AppStore.self) private var store
    /// True when the page holds anything a fresh Express start would lose.
    let hasChanges: Bool
    /// Forget the source, footage and every setting and return to Source.
    let startOver: () -> Void
    @State private var confirmStartOver = false

    var body: some View {
        Button {
            if hasChanges { confirmStartOver = true } else { startOver() }
        } label: {
            Label("New", systemImage: "plus").lineLimit(1).fixedSize()
        }
        .disabled(store.isWizardRunning)
        .help("New: clear the source, footage and every setting and start again from Source")
        .confirmationDialog("Start a new one from Source?", isPresented: $confirmStartOver, titleVisibility: .visible) {
            Button("Start New", role: .destructive) { startOver() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The source, kept footage and every setting on this page go back to their defaults. Rendered videos and the highlight history are kept.")
        }
    }
}
