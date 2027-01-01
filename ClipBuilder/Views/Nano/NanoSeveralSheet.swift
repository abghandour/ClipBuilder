import SwiftUI

/// Several Reels: what the AI found in the video as a list of ready reels,
/// one total price and one Generate.
struct NanoSeveralSheet: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    @State private var left: Set<String> = []
    @State private var playing: String?

    var body: some View {
        let reels = store.nanoSeveralReels()
        let picked = reels.filter { !left.contains($0.id) }
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(reels.isEmpty ? "Several reels from this video" : "\(reels.count) reel\(reels.count == 1 ? "" : "s") from this video")
                        .font(.title3.bold()).lineLimit(1)
                    Text("\((video.filename as NSString).deletingPathExtension) · \(video.duration.timecode)")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: Theme.spaceM)
                if !reels.isEmpty { find("Find Others") }
            }
            if reels.isEmpty {
                ContentUnavailableView {
                    Label(store.nanoIsFindingAllMoods ? "Looking for reels…" : "No reels found yet", systemImage: "square.stack")
                } description: {
                    Text(store.nanoIsFindingAllMoods ? "It takes about a minute. You can close this and keep working."
                         : "The AI reads the transcript once and finds the best passages of every mood.")
                } actions: { find("Find Reels") }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("Each is about \(Int(NanoPickRules.target(store.nano.targetSeconds).rounded())) seconds and uses different moments. Open one to change it.")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                ScrollView {
                    LazyVStack(spacing: Theme.spaceS) { ForEach(reels) { row($0) } }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            Divider()
            footer(picked)
        }
        .padding(Theme.spaceL)
        .frame(width: 820, height: 620)
        .modalCloseButton { store.nano.severalShown = false }
        .onDisappear { store.nanoStopReelPlay() }
        .onChange(of: store.nano.playback.isPlaying || store.nano.playsParts) { _, isPlaying in
            if !isPlaying { playing = nil }
        }
        .onChange(of: store.topicNamingJob(videoID: video.id)?.status == .running) { _, naming in
            if !naming { store.nanoReadSeveralTopics(video) }
        }
    }

    @ViewBuilder private func find(_ title: String) -> some View {
        if store.nanoIsFindingAllMoods {
            HStack(spacing: Theme.spaceS) {
                ProgressView().controlSize(.small)
                Text("Looking…").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
        } else {
            Button(title, systemImage: "sparkles") { store.nanoFindAllMoods() }
                .lineLimit(1).fixedSize()
                .help("Ask the AI for the best passages of every mood. Reels already listed stay.")
        }
    }

    private func row(_ reel: NanoSeveral.Candidate) -> some View {
        let isPlaying = playing == reel.id
        return HStack(spacing: Theme.spaceM) {
            Toggle(reel.title, isOn: Binding(get: { !left.contains(reel.id) }, set: { if $0 { left.remove(reel.id) } else { left.insert(reel.id) } }))
                .toggleStyle(.checkbox).labelsHidden()
            VideoThumbnail(url: video.url, time: (reel.ranges.first?.lowerBound ?? 0) + 0.5)
                .frame(width: 104, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
            VStack(alignment: .leading, spacing: 2) {
                Text(reel.title).fontWeight(.semibold).lineLimit(1)
                Text("“\(reel.quote)”").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Label(reel.mood.label, systemImage: reel.mood.symbol)
                .font(.caption).lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
            Text(reel.seconds.timecode).font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            Button(isPlaying ? "Stop" : "Play", systemImage: isPlaying ? "stop.fill" : "play.fill") {
                if isPlaying {
                    store.nanoStopReelPlay()
                    playing = nil
                } else {
                    store.nanoPlay(reel.ranges)
                    playing = reel.id
                }
            }
            .labelStyle(.iconOnly).fixedSize()
            .help(isPlaying ? "Stop" : "Hear this reel")
            Button("Edit…") { store.nanoEditSeveral(reel) }
                .lineLimit(1).fixedSize()
                .help("Open it in step 3. It takes the place of the passages there; Undo brings them back.")
        }
        .padding(Theme.spaceS)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .accessibilityElement(children: .contain)
    }

    private func footer(_ picked: [NanoSeveral.Candidate]) -> some View {
        let total = store.nanoSeveralTotal(picked, video: video)
        let languages = store.nanoSeveralLanguages(video).map { store.nanoLanguageName($0.dubLanguage, video: video) }
        return HStack(spacing: Theme.spaceM) {
            Text(["Recipe: \(store.nanoRecipe?.name ?? "None")", languages.formatted(.list(type: .and))].filter { !$0.isEmpty }.joined(separator: " · "))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Button("Change…") {
                store.nano.severalShown = false
                store.nanoGo(.recipe)
            }
            .lineLimit(1).fixedSize()
            .help("Choose another recipe in step 2. Languages are in step 3.")
            Spacer(minLength: Theme.spaceS)
            Text(total.line).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                .help("An estimate. Voices and lip sync already paid for are used again at no cost.")
            Button(total.button) { store.nanoGenerateSeveral(picked) }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .lineLimit(1).fixedSize()
                .disabled(total.reels == 0)
        }
    }
}
