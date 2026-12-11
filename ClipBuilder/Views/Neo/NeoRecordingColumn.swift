import AVKit
import SwiftUI

/// Neo's middle column: the recording as it was shot, or a still of the
/// finished look, or a finished reel. Under it, the video's questions or
/// moments to add.
struct NeoRecordingColumn: View {
    @Environment(AppStore.self) private var store
    let video: VideoRecord
    let width: CGFloat
    @State private var scrubbing: Double?

    private var watching: GeneratedVideoRecord? {
        store.neo.finished.first { $0.id == store.neo.watchingID && $0.projectID == store.activeProjectID }
    }

    var body: some View {
        if let watching {
            NeoFinishedReel(video: watching).id(watching.id)
        } else {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.spaceS) {
                        picturePicker
                        Spacer(minLength: 0)
                        chromePicker
                    }
                    VStack(alignment: .leading, spacing: Theme.spaceS) {
                        picturePicker
                        chromePicker
                    }
                }
                if store.neo.showsLook { look } else { recording }
                suggestions
            }
        }
    }

    private var picturePicker: some View {
        Picker("Picture", selection: Binding(get: { store.neo.showsLook }, set: { store.neo.showsLook = $0; if $0 { store.neo.playingClip = nil; store.neo.playback.pause() } })) {
            Text("Recording").tag(false)
            Text("Preview").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("The recording as it was shot, or a still of the finished reel")
    }

    @ViewBuilder
    private var chromePicker: some View {
        if store.neo.showsLook { PlatformChromePicker().fixedSize() }
    }

    // MARK: The recording

    private var aspect: CGFloat {
        video.width > 0 && video.height > 0 ? CGFloat(video.width) / CGFloat(video.height) : 16 / 9
    }

    @ViewBuilder
    private var recording: some View {
        let playback = store.neo.playback
        let size = fitted(aspect, maxHeight: 420)
        Color.black
            .overlay {
                if let player = playback.player {
                    InlinePlayerLayerView(player: player, gravity: .resizeAspect)
                        .accessibilityLabel("Recording")
                } else if !video.isPresent {
                    Text("This video is not on this Mac.").font(.callout).foregroundStyle(.white)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
            .contentShape(Rectangle())
            .onTapGesture { toggle() }
            .frame(maxWidth: .infinity)
        HStack(spacing: Theme.spaceS) {
            Button(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill") { toggle() }
                .labelStyle(.iconOnly).buttonStyle(.borderlessHover).fixedSize()
                .help(playback.isPlaying ? "Pause (Space)" : "Play (Space)")
            Slider(value: Binding(get: { min(video.duration, scrubbing ?? playback.time) }, set: {
                scrubbing = $0
                store.neo.playingClip = nil
                playback.scrub(to: $0)
            }), in: 0...max(0.1, video.duration)) { editing in if !editing { scrubbing = nil } }
                .controlSize(.small).accessibilityLabel("Playhead")
            Text((scrubbing ?? playback.time).timecode)
                .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.spaceS) {
                playClips
                Spacer(minLength: 0)
                PlaybackSpeedControl(playback: playback)
            }
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                playClips
                PlaybackSpeedControl(playback: playback)
            }
        }
    }

    private func toggle() {
        store.neo.playingClip = nil
        store.neo.playback.togglePlay()
    }

    @ViewBuilder
    private var playClips: some View {
        let neo = store.neo
        Button(neo.playingClip == nil ? "Play Clips" : "Stop",
               systemImage: neo.playingClip == nil ? "play.square.stack" : "stop.fill") {
            if neo.playingClip != nil {
                neo.playingClip = nil
                neo.playback.pause()
            } else if let first = neo.draft.clips.first {
                neo.playback.pause()
                neo.playingClip = 0
                neo.playback.play(from: first.start, until: first.end)
            }
        }
        .controlSize(.small).lineLimit(1).fixedSize()
        .disabled(neo.draft.clips.isEmpty)
        .help("Play the reel's clips one after another, without the look")
    }

    // MARK: The look

    /// Any of the video's scenes, set to the clip: the still reads its file and times.
    private var still: (clip: NeoClip, scene: SceneRecord)? {
        let neo = store.neo
        guard let clip = neo.selectedClip ?? neo.draft.clips.first,
              var scene = store.scenes.first(where: { $0.videoID == video.id }) else { return nil }
        scene.startTime = clip.start
        scene.endTime = clip.end
        return (clip, scene)
    }

    @ViewBuilder
    private var look: some View {
        if let (clip, scene) = still {
            let options = store.neoOptions(store.neo.settings, video: video)
            let inside = clip.range.contains(store.neo.playback.time)
            let size = fitted(options.renderSettings.aspectRatio, maxHeight: 420)
            NeoStill(video: video, clip: clip, scene: scene, options: options,
                     time: inside ? store.neo.playback.time : (clip.start + clip.end) / 2, thumbnails: store.thumbnails)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
                .frame(maxWidth: .infinity)
            FormCaption("A still of clip \(store.neo.draft.number(of: clip.id) ?? 1). Rough Cut shows it moving.")
        } else {
            FormCaption(store.neo.draft.clips.isEmpty ? "Add a clip to see the finished look."
                        : "Analyze this video in Sources to preview the look here.")
        }
    }

    /// The picture's size in this column.
    private func fitted(_ aspect: CGFloat, maxHeight: CGFloat) -> CGSize {
        let height = min(maxHeight, width / aspect)
        return CGSize(width: height * aspect, height: height)
    }

    // MARK: What to add

    @ViewBuilder
    private var suggestions: some View {
        let content = store.neo.content
        if !content.questions.isEmpty {
            list("Questions", count: content.questions.count) {
                ForEach(content.questions) { section in
                    NeoSuggestionRow(title: section.question, detail: section.asker.map { "\($0) asks" },
                                     range: section.range)
                }
            }
        } else if !content.moments.isEmpty {
            list("Moments", count: content.moments.count) {
                ForEach(content.moments) { moment in
                    NeoSuggestionRow(title: moment.title, detail: String(format: "%.1f of 10", moment.score),
                                     range: moment.range, clipTitle: moment.title)
                }
            }
        } else if video.type == .fight || video.type == .training {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                FormCaption("No moments found in this video yet.")
                Button("Find Moments", systemImage: "sparkle.magnifyingglass") { store.startFightMoments(video: video) }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .help("Look for the best moments of this fight, in the background")
            }
            Spacer(minLength: 0)
        } else {
            Spacer(minLength: 0)
        }
    }

    private func list<Rows: View>(_ title: String, count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            SectionLabel("\(title) (\(count))")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) { rows() }
            }
        }
        .padding(.top, Theme.spaceS)
    }
}

/// A question or a moment: click to see it, plus to add it.
private struct NeoSuggestionRow: View {
    @Environment(AppStore.self) private var store
    let title: String
    let detail: String?
    let range: ClosedRange<Double>
    var clipTitle: String? = nil

    var body: some View {
        let added = store.neo.draft.clips.contains { $0.range.overlaps(range) && min($0.end, range.upperBound) - max($0.start, range.lowerBound) > 0.5 * (range.upperBound - range.lowerBound) }
        HStack(alignment: .top, spacing: Theme.spaceS) {
            Button {
                let neo = store.neo
                neo.clearSelection()
                neo.anchor = range.lowerBound
                neo.jump += 1
                neo.playback.pause()
                neo.playback.seek(to: range.lowerBound)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                    Text([range.lowerBound.timecode, (range.upperBound - range.lowerBound).timecode + " long", detail]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderlessHover).foregroundStyle(.primary)
            .help("Go to it in the transcript and the recording")
            if added {
                Image(systemName: "checkmark").foregroundStyle(.secondary)
                    .help("In the reel").accessibilityLabel("In the reel")
            } else {
                Button("Add", systemImage: "plus") {
                    store.neoAdd(range, title: clipTitle)
                    store.neo.jump += 1
                }
                    .labelStyle(.iconOnly).controlSize(.small)
                    .help("Add it to the reel").accessibilityLabel("Add \(title)")
            }
        }
        .padding(.vertical, 4).padding(.horizontal, Theme.spaceXS)
    }
}

/// A finished reel: watch it, write its caption, post it.
private struct NeoFinishedReel: View {
    @Environment(AppStore.self) private var store
    let video: GeneratedVideoRecord
    @State private var player: AVPlayer?
    @State private var aspect: CGFloat = 9 / 16
    @State private var verdict = 0
    /// The user rated it here, so a late read must not undo that.
    @State private var rated = false
    @State private var posting = false

    var body: some View {
        let live = store.currentGeneratedVideo(video)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceM) {
                HStack(spacing: Theme.spaceS) {
                    Text("Your reel is ready").font(.headline).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Back to Recording") { store.neo.watchingID = nil }
                        .controlSize(.small).lineLimit(1).fixedSize()
                        .help("Your clips are still here to change")
                }
                ScrubbingPlayerView(player: player, aspect: aspect, pictureOverlay: { _ in EmptyView() })
                    .frame(maxWidth: 300, maxHeight: 560)
                    .frame(maxWidth: .infinity)
                HStack(spacing: Theme.spaceS) {
                    Button("Post…", systemImage: "paperplane") { posting = true }
                        .buttonStyle(.borderedProminent).help("Post this reel to Instagram")
                    Button("Builder", systemImage: "hammer") { store.openInBuilder(live) }
                        .help("Open this reel's timeline in the Builder")
                    Spacer(minLength: 0)
                    ThumbsToggle(value: Binding(get: { verdict }, set: {
                        verdict = $0
                        rated = true
                        store.saveReviewVerdict($0, for: live)
                    }))
                }
                .lineLimit(1)
                SectionLabel("Instagram caption")
                if store.isWritingPostText(for: live) {
                    HStack { ProgressView().controlSize(.small); Text("Writing…").foregroundStyle(.secondary) }
                } else if live.caption.isEmpty {
                    Button("Write Caption", systemImage: "text.quote") { store.writePostText(for: live) }
                        .help("Write the Instagram caption and hashtags")
                } else {
                    Text(live.caption).font(.callout).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(live.caption, forType: .string)
                        }
                        Button("Write Another") { store.writePostText(for: live) }
                    }
                    .controlSize(.small)
                }
            }
        }
        .task {
            guard await DrivePlayback.prepare(video.url), let asset = try? await DriveLocalAsset.make(video.url) else { return }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let shown = CGRect(origin: .zero, size: size).applying(transform).size
                if abs(shown.height) > 0 { aspect = abs(shown.width) / abs(shown.height) }
            }
            player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        }
        .task {
            let saved = await store.loadReview(for: video)?.review.verdict
            if let saved, !rated { verdict = saved }
        }
        .onDisappear { player?.pause() }
        .sheet(isPresented: $posting) { InstagramPublishSheet(video: live) }
    }
}
