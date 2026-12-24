import SwiftUI

extension View {
    /// Shows `store.unreviewedTranscriptPrompt` when it came from one of
    /// `panels`: Review Transcripts… opens the transcript editor on the first
    /// video with a language not reviewed, Generate Anyway runs the held
    /// Generate, Cancel drops it; "Don't warn for this project" turns the
    /// warning off for the open project. After the editor closes with every
    /// listed language reviewed, Sources offers the Generate in an alert and
    /// the wizard pages in their generate panel (`ReviewedGenerateBar`).
    /// Put it once on each page that can start a Generate.
    func unreviewedTranscriptAlert(_ panels: Set<GeneratePanel>) -> some View {
        modifier(UnreviewedTranscriptAlert(panels: panels)).modifier(LipSyncKeyAlert(panels: panels))
    }
}

private struct UnreviewedTranscriptAlert: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(\.workspacePageVisible) private var pageVisible
    let panels: Set<GeneratePanel>
    @State private var reviewing: ReviewRequest?
    /// The prompt behind the open editor; the sheet clears `reviewing` before its onDismiss runs.
    @State private var awaitingRecheck: UnreviewedTranscriptPrompt?
    @State private var reviewed: UnreviewedTranscriptPrompt?

    private struct ReviewRequest: Identifiable {
        let id = UUID()
        var video: VideoRecord
        var languages: [String]
    }

    private var anyPrompt: UnreviewedTranscriptPrompt? {
        guard pageVisible, let prompt = store.unreviewedTranscriptPrompt, panels.contains(prompt.panel),
              prompt.isCurrent(in: store) else { return nil }
        return prompt
    }

    /// The plain warning: every run that does not dub in a wizard tab.
    private var prompt: UnreviewedTranscriptPrompt? {
        guard let prompt = anyPrompt, !prompt.isDubbing else { return nil }
        return prompt
    }

    /// A wizard run that dubs: one language at a time, no "Don't warn".
    private var dubPrompt: UnreviewedTranscriptPrompt? {
        guard let prompt = anyPrompt, prompt.isDubbing, prompt.dubPrompt != nil else { return nil }
        return prompt
    }

    private var voicesPrompt: DubVoicesPrompt? {
        guard pageVisible, let prompt = store.dubVoicesPrompt, panels.contains(prompt.panel),
              prompt.isCurrent(in: store) else { return nil }
        return prompt
    }

    func body(content: Content) -> some View {
        content
            // On a view of its own: "Don't warn for this project" configures
            // every dialog inside the view it is put on, and must not show
            // in the page's other confirmations (Delete, Start Over).
            .background {
                Color.clear
                    .alert("Transcript not reviewed",
                           isPresented: Binding(get: { prompt != nil },
                                                set: { if !$0, prompt != nil { store.unreviewedTranscriptPrompt = nil } }),
                           presenting: prompt) { prompt in
                        if let target = prompt.reviewTarget {
                            Button("Review Transcripts…") {
                                store.unreviewedTranscriptPrompt = nil
                                awaitingRecheck = prompt
                                reviewing = ReviewRequest(video: target.video, languages: target.languages)
                            }
                        }
                        Button("Generate Anyway") {
                            store.unreviewedTranscriptPrompt = nil
                            if prompt.isCurrent(in: store) { prompt.generate(prompt.skipped) }
                        }
                        Button("Cancel", role: .cancel) { store.unreviewedTranscriptPrompt = nil }
                    } message: { prompt in
                        Text("\(UnreviewedTranscriptNotice.summary(prompt.entries))\n\n\(UnreviewedTranscriptNotice.message)")
                    }
                    .dialogSuppressionToggle("Don't warn for this project", isSuppressed: Binding(
                        get: { store.skipUnreviewedTranscriptWarning == true },
                        set: { store.skipUnreviewedTranscriptWarning = $0 ? true : nil }))
            }
            // Outside the suppression toggle: a dub always asks (docs/Nano-Steps-Plan.md, point 5).
            .alert(Text(dubPrompt?.dubPrompt?.title ?? "Transcript not reviewed"),
                   isPresented: Binding(get: { dubPrompt != nil },
                                        set: { if !$0, dubPrompt != nil { store.unreviewedTranscriptPrompt = nil } }),
                   presenting: dubPrompt) { prompt in
                if let dub = prompt.dubPrompt {
                    if let target = prompt.reviewTarget {
                        Button(dub.code.isEmpty ? "Review Transcript" : "Review \(dub.languageName) Transcript") {
                            store.unreviewedTranscriptPrompt = nil
                            awaitingRecheck = prompt
                            reviewing = ReviewRequest(video: target.video, languages: target.languages)
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                    if dub.canSkip {
                        Button("Skip \(dub.languageName)") { store.skipDubLanguage(dub.code, in: prompt) }
                    }
                    Button("Generate Anyway") {
                        store.unreviewedTranscriptPrompt = nil
                        if prompt.isCurrent(in: store) { prompt.generate(prompt.skipped) }
                    }
                    Button("Cancel", role: .cancel) { store.unreviewedTranscriptPrompt = nil }
                }
            } message: { prompt in
                Text(prompt.dubPrompt?.message ?? "")
            }
            .sheet(item: Binding(get: { voicesPrompt }, set: { if $0 == nil, voicesPrompt != nil { store.dubVoicesPrompt = nil } })) { prompt in
                DubVoicesSheet(prompt: prompt).environment(store)
            }
            .sheet(item: $reviewing, onDismiss: recheck) { request in
                TranscriptSheet(video: request.video, focusLanguages: request.languages)
                    .environment(store)
            }
            .alert("Transcripts reviewed",
                   isPresented: Binding(get: { reviewed != nil }, set: { if !$0 { reviewed = nil } }),
                   presenting: reviewed) { prompt in
                Button("Generate") {
                    reviewed = nil
                    if prompt.isCurrent(in: store) { prompt.generate(prompt.skipped) }
                }
                .keyboardShortcut(.defaultAction)
                Button("Not Now", role: .cancel) { reviewed = nil }
            } message: { prompt in
                Text(prompt.videos.count == 1
                     ? "Every language of \(prompt.videos[0].filename) is reviewed. Generate now?"
                     : "Every listed transcript is reviewed. Generate now?")
            }
            // A page that goes away (the AI Wizard's tabs rebuild theirs) takes
            // its held Generate with it: the closure may belong to that page.
            .onDisappear { store.dropGeneratePrompts(panels) }
            // Workspace pages stay mounted while hidden: leaving one (Sources,
            // Recipes, Home) ends its Generate check, or it blocks the next,
            // and drops its prompts; the epoch bump stops a re-ask still
            // waiting (Skip's next language) from opening one later.
            .onChange(of: pageVisible) { _, visible in
                if !visible { store.dropGeneratePrompts(panels) }
            }
    }

    /// The editor closed: if everything is reviewed now, offer the Generate,
    /// in an alert on Sources and as a bar in a wizard page's generate panel.
    private func recheck() {
        guard let prompt = awaitingRecheck else { return }
        awaitingRecheck = nil
        let generation = store.profileGeneration
        Task {
            // Languages skipped in the dubbing alert stay out.
            let entries = prompt.skipped.reduce(await prompt.recheck()) { UnreviewedTranscriptNotice.skipping($1, in: $0) }
            guard generation == store.profileGeneration, prompt.isCurrent(in: store),
                  entries.contains(where: { !$0.lines.isEmpty }) else { return }
            var next = prompt
            next.entries = entries
            guard !UnreviewedTranscriptNotice.shouldWarn(entries, enabled: true) else {
                // A dub asks one language at a time: the next one not reviewed
                // asks now, with the languages skipped so far still out.
                if next.dubPrompt != nil, store.unreviewedTranscriptPrompt == nil { store.unreviewedTranscriptPrompt = next }
                return
            }
            if prompt.panel == .sources { reviewed = next } else { store.reviewedGenerateOffer = next }
        }
    }
}

/// "Transcripts reviewed. Generate now?" in a wizard page's generate panel,
/// after the warning's Review Transcripts… left every language reviewed.
struct ReviewedGenerateBar: View {
    @Environment(AppStore.self) private var store
    let panel: GeneratePanel
    /// The videos the panel would make the reel from now; the bar shows only
    /// for a Generate held on the same ones. Nil does not check.
    var videoIDs: Set<Int64>? = nil

    var body: some View {
        if let offer = store.reviewedGenerateOffer, offer.panel == panel, offer.isCurrent(in: store),
           videoIDs.map({ $0 == Set(offer.videos.map(\.id)) }) ?? true {
            HStack(spacing: Theme.spaceS) {
                Label("Transcripts reviewed. Generate now?", systemImage: "checkmark.seal.fill")
                    .font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Button("Generate") {
                    store.reviewedGenerateOffer = nil
                    offer.generate(offer.skipped)
                }
                .buttonStyle(.borderedProminent).controlSize(.small).fixedSize()
                .help("Make the reel the warning held, with the same languages")
                Button("Dismiss", systemImage: "xmark") { store.reviewedGenerateOffer = nil }
                    .labelStyle(.iconOnly).buttonStyle(.borderlessHover).controlSize(.small)
                    .help("Do not make it now")
            }
            .padding(.horizontal, Theme.spaceS).padding(.vertical, 6)
            .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        }
    }
}

/// Sources' one-click Talking Head reel for a Talking Head file: Transcribe
/// until there is a transcript, then Make Talking Head. In Home it asks
/// which project to make the reel in.
struct MakeTalkingHeadButton: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord

    var body: some View {
        let transcribed = store.transcriptFacts[video.id] != nil
        let transcribing = store.transcribingVideoIDs.contains(video.id)
        let making = store.isMakingTalkingHead(videoID: video.id)
        let title = transcribing ? "Transcribing…" : making ? "Making…" : transcribed ? "Make Talking Head" : "Transcribe"
        let icon = transcribed ? "person.crop.rectangle" : "waveform"
        Group {
            if transcribed, store.isHomeProject {
                Menu {
                    ForEach(store.projects.filter { !$0.isHome && !$0.archived }) { project in
                        Button(project.name) { store.makeTalkingHead(video, projectID: project.id) }
                    }
                    Divider()
                    Button("New Project “\((video.filename as NSString).deletingPathExtension)”") {
                        store.makeTalkingHeadInNewProject(video)
                    }
                } label: {
                    Label(title, systemImage: icon)
                }
                .menuIndicator(.visible)
            } else if transcribed, !transcribing, !making, case let dubs = store.talkingHeadDubLanguages(video: video), !dubs.isEmpty {
                // Dub on: the main part makes every language, the menu one.
                GenerateLanguagesButton(base: title, icon: icon, controlSize: .small, videoIDs: [video.id],
                                        dubLanguages: dubs) { languages in
                    store.makeTalkingHead(video, languages: languages)
                }
            } else {
                Button { store.makeTalkingHead(video) } label: {
                    Label(title, systemImage: icon)
                }
            }
        }
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize()
        .disabled(!video.isPresent || transcribing || making)
        .help(!video.isPresent ? VideoRecord.notPresentReason
              : !transcribed ? "Transcribe this clip; then Make Talking Head makes the reel in one click"
              : store.isHomeProject ? "Choose a project, then make the reel with the Talking Head recipe and an AI title"
              : "Make the reel with the Talking Head recipe: the whole clip, captions and an AI title")
    }
}
