import SwiftUI

/// Step 1 (mockup 01-video): the project's interviews, podcasts and talking
/// heads, with their transcript state. A video with no type yet is listed
/// with Set Type; fights and training are listed below and open in Express.
struct NanoVideoStep: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let nano = store.nano
        let shown = NanoVideoFilter.filtered(nano.videos, search: nano.videoSearch)
        let away = NanoVideoFilter.away(nano.awayVideos, search: nano.videoSearch)
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            header
            if let error = nano.sourcesError {
                FormCaption(error, tone: .warning)
                Button("Try Again") { Task { await store.nanoLoadSources() } }
            } else if nano.videos.isEmpty, nano.awayVideos.isEmpty, nano.isLoadingSources {
                ProgressView("Loading videos…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if nano.videos.isEmpty, nano.awayVideos.isEmpty, nano.actionVideos.isEmpty {
                ContentUnavailableView {
                    Label("No interviews, podcasts or talking heads", systemImage: "person.wave.2")
                } description: {
                    Text("Nano makes reels from people talking. Add one in Sources, or make fight and training reels in Express.")
                } actions: {
                    HStack {
                        Button("Open Sources") { store.requestedSection = .sources }
                        Button("Open Express") { store.nanoOpenExpress() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.spaceM) {
                        if shown.isEmpty, away.isEmpty, !nano.videoSearch.isEmpty,
                           NanoVideoFilter.filtered(nano.actionVideos, search: nano.videoSearch).isEmpty {
                            Text("No video matches “\(nano.videoSearch)”.")
                                .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: Theme.spaceM, alignment: .top)],
                                  alignment: .leading, spacing: Theme.spaceM) {
                            ForEach(shown) { video in
                                NanoVideoCard(video: video, selected: video.id == nano.videoID)
                            }
                            ForEach(away) { NanoAwayCard(video: $0) }
                        }
                        if let line = NanoVideoFilter.whereLine(here: nano.videos.count, away: nano.awayVideos) {
                            Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        action
                    }
                    .padding(2)
                }
            }
        }
        .padding(Theme.spaceL)
    }

    private var header: some View {
        @Bindable var nano = store.nano
        return HStack(alignment: .top, spacing: Theme.spaceM) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Pick a video").font(.title3.weight(.semibold))
                Text("Interviews, podcasts and talking heads in this project. A video needs a transcript before step 3.")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: Theme.spaceS)
            Button { store.nanoOpenFull() } label: {
                Label("From an Idea or Several Videos…", systemImage: "pencil").lineLimit(1).fixedSize()
            }
            .help("Write what you want and let the app look through your footage, in the Full tab")
            TextField("Find a video", text: $nano.videoSearch)
                .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
        }
    }

    /// Fights and training: picked here, made in Express.
    @ViewBuilder
    private var action: some View {
        let videos = NanoVideoFilter.filtered(store.nano.actionVideos, search: store.nano.videoSearch)
        if !videos.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("From the action").font(.headline)
                Text("The app finds the strikes and the big moments. Opens in Express.")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.top, Theme.spaceS)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: Theme.spaceM, alignment: .top)],
                      alignment: .leading, spacing: Theme.spaceM) {
                ForEach(videos) { video in
                    Button { store.openWizard(with: [video]) } label: { NanoActionCard(video: video) }
                        .buttonStyle(.plain)
                        .help("Make reels from \(video.filename) in Express")
                }
            }
        }
    }
}

private struct NanoActionCard: View {
    let video: VideoRecord

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            VideoThumbnail(url: video.url, time: min(1, video.duration / 2), cornerRadius: Theme.mediaRadius)
                .aspectRatio(16 / 9, contentMode: .fit)
            Text(video.filename).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            HStack(spacing: Theme.spaceS) {
                Text("\(video.type?.label ?? "No type") · \(video.duration.timecode)").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Label("Express", systemImage: WizardMode.express.systemImage).foregroundStyle(Color.accentColor)
            }
            .font(.caption).lineLimit(1)
        }
        .padding(Theme.spaceS)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .contentShape(Rectangle())
    }
}

/// The transcript state a card shows: reviewed, not reviewed, transcribing, none.
enum NanoVideoStatus {
    enum State: Equatable {
        case none, transcribing, reviewed, notReviewed, changedSinceReview
    }

    @MainActor static func state(_ video: VideoRecord, store: AppStore) -> State {
        if store.transcribingVideoIDs.contains(video.id) { return .transcribing }
        guard store.transcriptFacts[video.id] != nil else { return .none }
        switch store.nano.spokenReview[video.id] {
        case .reviewed: return .reviewed
        case .changedSinceReview: return .changedSinceReview
        default: return .notReviewed
        }
    }

    @MainActor static func language(_ video: VideoRecord, store: AppStore) -> String? {
        store.transcriptFacts[video.id].flatMap { $0.language.isEmpty ? nil : DubLanguageChoices.languageName($0.language) }
    }

    /// "English, reviewed" for the footer.
    @MainActor static func summary(_ video: VideoRecord, store: AppStore) -> String {
        let language = language(video, store: store)
        switch state(video, store: store) {
        case .none: return "no transcript yet"
        case .transcribing: return "transcribing"
        case .reviewed: return [language, "reviewed"].compactMap { $0 }.joined(separator: ", ")
        case .notReviewed: return [language, "not reviewed"].compactMap { $0 }.joined(separator: ", ")
        case .changedSinceReview: return [language, "changed since review"].compactMap { $0 }.joined(separator: ", ")
        }
    }
}

/// A video whose file is not on this Mac: shown, not pickable, with its
/// Download button or the reason there is none.
private struct NanoAwayCard: View {
    let video: VideoRecord

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            RoundedRectangle(cornerRadius: Theme.mediaRadius)
                .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    Image(systemName: video.driveFileID != nil ? "cloud" : "externaldrive.badge.questionmark")
                        .font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(video.duration.timecode).font(.caption2.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(.secondary).padding(8)
                }
            Text(video.filename).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Text(NanoVideoFilter.awayText(video)).font(.caption)
                .foregroundStyle(video.driveFileID != nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)).lineLimit(2)
            MissingFootageDownloadButton(video: video).controlSize(.small)
        }
        .padding(Theme.spaceS)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(video.filename), not on this Mac")
    }
}

private struct NanoVideoCard: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let selected: Bool
    @State private var reviewing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            VideoThumbnail(url: video.url, time: min(1, video.duration / 2), cornerRadius: Theme.mediaRadius)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .topLeading) {
                    badge(video.type?.label ?? "No type")
                }
                .overlay(alignment: .bottomTrailing) {
                    badge(video.duration.timecode).monospacedDigit()
                }
            Text(video.filename).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            HStack(spacing: Theme.spaceS) {
                status
                Spacer(minLength: 0)
                if video.type == nil { setType }
            }
            .font(.caption)
            .frame(minHeight: 22)
        }
        .padding(Theme.spaceS)
        .background(Color.primary.opacity(selected ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            store.nanoOpen(video)
            store.nanoContinue()
        }
        .onTapGesture { store.nanoOpen(video) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(video.filename), \(video.type?.label ?? "no type"), \(video.duration.timecode)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { store.nanoOpen(video) }
        .help("Make the reel from \(video.filename). Double-click to go on.")
        .sheet(isPresented: $reviewing) {
            TranscriptSheet(video: video, focusLanguages: store.transcriptFacts[video.id].map { [$0.language] }?
                .filter { !$0.isEmpty } ?? [])
                .environment(store)
        }
    }

    /// The review warning is the way to the review: the transcript sheet,
    /// on the spoken language.
    private func reviewLink(_ text: String) -> some View {
        Button { reviewing = true } label: {
            HStack(spacing: 4) {
                Label(text, systemImage: "exclamationmark.triangle").symbolRenderingMode(.multicolor)
                Text("Review…").foregroundStyle(Color.accentColor)
            }
            .lineLimit(1)
        }
        .buttonStyle(.borderlessHover)
        .foregroundStyle(.secondary)
        .help("Open the transcript to review \(NanoVideoStatus.language(video, store: store) ?? "it")")
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(.white)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
            .padding(6)
    }

    @ViewBuilder
    private var status: some View {
        let language = NanoVideoStatus.language(video, store: store)
        switch NanoVideoStatus.state(video, store: store) {
        case .none:
            Text("No transcript yet").foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            Button("Transcribe") { store.runMissingAnalysisSteps([.transcript], video: video) }
                .controlSize(.small).lineLimit(1).fixedSize()
                .disabled(!video.isPresent)
                .help(video.isPresent ? "Transcribe this video in the background" : VideoRecord.notPresentReason)
        case .transcribing:
            ProgressView().controlSize(.mini)
            Text("Transcribing…").foregroundStyle(.secondary).lineLimit(1)
        case .reviewed:
            Label("\(language.map { "\($0) transcript" } ?? "Transcript") reviewed", systemImage: "checkmark")
                .foregroundStyle(.secondary).lineLimit(1)
        case .notReviewed:
            reviewLink("\(language ?? "Transcript") not reviewed")
        case .changedSinceReview:
            reviewLink("Changed since review")
        }
    }

    /// A video with no type joins Nano once it is an interview, podcast or talking head.
    private var setType: some View {
        Menu("Set Type") {
            ForEach(NanoVideoFilter.types, id: \.self) { type in
                Button(type.label) { store.setVideoType(video, type: type) }
            }
            Divider()
            Menu("Other Types") {
                ForEach(VideoType.allCases.filter { !NanoVideoFilter.types.contains($0) }, id: \.self) { type in
                    Button(type.label) { store.setVideoType(video, type: type) }
                }
            }
        }
        .controlSize(.small).fixedSize()
        .help("Say what this video is. Nano makes interviews, podcasts and talking heads; other types go to Express.")
    }
}
