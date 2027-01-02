import SwiftUI
import AVKit
import AppKit

/// Playback of one highlight candidate, held to its source range: the
/// picture stops at the end and rewinds to the start, the playhead follows,
/// and a range change retargets the item without reloading it.
@MainActor @Observable
final class PodcastHighlightTrimPlayback {
    private(set) var player: AVPlayer?
    private(set) var time: Double = 0
    private(set) var isPlaying = false
    /// Playback speed, shared by every trim surface and remembered.
    private(set) var rate: Double = PlaybackSpeed.stored()
    private var range: ClosedRange<Double> = 0...1
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var loadedURL: URL?
    /// Bumped each time playback reaches the range's end (not on a pause or
    /// scrub), so Play All advances only on a finished cut.
    private(set) var endCount = 0
    /// Bumped each time a `play(from:until:)` reaches its stop on its own
    /// (not on a pause), so the next stretch starts only after a finished one.
    private(set) var stopCount = 0
    /// Bumped by every play and pause from outside: a caller that started a
    /// stretch knows another play (or a pause) has taken over since.
    private(set) var playGeneration = 0

    func load(url: URL, range: ClosedRange<Double>, autoplay: Bool, muted: Bool = false) {
        tearDown()
        loadedURL = url
        self.range = range
        time = range.lowerBound
        loadTask = Task { [weak self] in
            guard await DrivePlayback.prepare(url), let self else { return }
            guard let asset = try? await DriveLocalAsset.make(url) else { return }
            let item = AVPlayerItem(asset: asset)
            // Speech keeps its pitch at slow and fast speeds.
            item.audioTimePitchAlgorithm = .timeDomain
            let player = AVPlayer(playerItem: item)
            player.isMuted = muted
            for _ in 0..<100 where item.status != .readyToPlay {
                if item.status == .failed || Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, item.status == .readyToPlay else { return }
            // The range may have moved while the file opened: use the current one.
            let range = self.range
            item.forwardPlaybackEndTime = CMTime(seconds: range.upperBound, preferredTimescale: 600)
            _ = await player.seek(to: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                                  toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled else { return }
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
                // On the main queue: no hop, so no tick arrives after a newer play began.
                MainActor.assumeIsolated { self?.observed(time.seconds) }
            }
            self.player = player
            if autoplay { play() }
        }
    }

    /// The item's end time is not always honoured (it was not in the Nano
    /// B-roll sheet, which then played on through the whole video): a
    /// playhead past the range's end stops as if it reached it.
    private func observed(_ seconds: Double) {
        // While an exact seek decodes, ticks still carry the old place.
        guard !seeking else { return }
        // Paused, the clock keeps ticking in place: nothing to redraw.
        if seconds != time { time = seconds }
        guard isPlaying else { return }
        if let stopTime {
            if seconds > stopTime + 0.12 { reachedStop() }
        } else if seconds > range.upperBound + 0.12 {
            player?.pause()
            reachedEnd()
        }
    }

    private func reachedEnd() {
        // A stretch ending at the file's end reached its stop too.
        let stretch = stopTime != nil
        clearStop()
        player?.pause()
        isPlaying = false
        endCount &+= 1
        if stretch { stopCount &+= 1 }
        seek(to: range.lowerBound)
    }

    /// Retarget playback to a new source range: the end time moves with it
    /// and a playhead left outside it jumps to the new start.
    /// Move to another range of the same recording without reopening the
    /// file (screening advances through highlights of one recording).
    func retarget(url: URL, range newRange: ClosedRange<Double>, autoplay: Bool) {
        guard url == loadedURL, player != nil else {
            load(url: url, range: newRange, autoplay: autoplay)
            return
        }
        pause()
        range = newRange
        player?.currentItem?.forwardPlaybackEndTime = CMTime(seconds: newRange.upperBound, preferredTimescale: 600)
        seek(to: newRange.lowerBound)
        if autoplay { play() }
    }

    func setRange(_ newRange: ClosedRange<Double>) {
        guard newRange != range else { return }
        let startChanged = abs(newRange.lowerBound - range.lowerBound) > 0.01
        range = newRange
        player?.currentItem?.forwardPlaybackEndTime = CMTime(seconds: newRange.upperBound, preferredTimescale: 600)
        if startChanged || time < newRange.lowerBound - 0.05 || time > newRange.upperBound + 0.05 {
            seek(to: newRange.lowerBound)
        }
    }

    /// A seek under way: the playhead it left is no reason to stop.
    private var seeking = false
    private var seekGeneration = 0

    func seek(to seconds: Double) {
        time = seconds
        guard let player else { return }
        seekGeneration &+= 1
        let generation = seekGeneration
        seeking = true
        holdForSeek()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in self?.finishSeek(generation: generation, finished: finished) }
        }
    }

    /// Playing when a seek begins: held still, its stop and end let go,
    /// until the seek lands and `begin` picks the play up again there.
    private func holdForSeek() {
        guard isPlaying else { return }
        player?.pause()
        clearObservers()
        pendingStart = playGeneration
    }

    private func finishSeek(generation: Int, finished: Bool) {
        guard seekGeneration == generation else { return }
        seeking = false
        // Not reached: the playhead is still where it was.
        if !finished, let current = player?.currentTime().seconds, current.isFinite { time = current }
        guard let start = pendingStart else { return }
        if finished {
            // A play asked for while this seek decoded starts now.
            begin(start)
        } else if isPlaying, playGeneration == start {
            // The seek did not land: never play on from the old place.
            pause()
        } else {
            pendingStart = nil
        }
    }

    /// The stop and end watchers of the current play; `stopTime` stays.
    private func clearObservers() {
        // A callback already on its way to the main queue is stale now.
        observerGeneration &+= 1
        if let stopObserver { player?.removeTimeObserver(stopObserver) }
        stopObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }

    /// Bumped whenever the stop and end watchers are let go.
    private var observerGeneration = 0

    /// A play waiting for its seek to land.
    private var pendingStart: Int?

    /// Start the play just asked for: once any seek under way has landed,
    /// so nothing the old playhead reaches (its stop, the file's end) counts.
    private func start() {
        if seeking { pendingStart = playGeneration } else { begin(playGeneration) }
    }

    private func begin(_ generation: Int) {
        pendingStart = nil
        guard let player, isPlaying, playGeneration == generation else { return }
        clearObservers()
        watchEnd()
        let watchers = observerGeneration
        if let stop = stopTime {
            stopObserver = player.addBoundaryTimeObserver(
                forTimes: [NSValue(time: CMTime(seconds: stop, preferredTimescale: 600))], queue: .main) { [weak self] in
                MainActor.assumeIsolated {
                    // Queued before a newer play replaced this one: not its stop.
                    guard let self, !self.seeking, self.isPlaying, self.playGeneration == generation,
                          self.observerGeneration == watchers else { return }
                    self.reachedStop()
                }
            }
        }
        player.playImmediately(atRate: Float(rate))
    }

    /// Show the frame under a dragged handle without playing.
    func scrub(to seconds: Double) {
        pause()
        time = seconds
        guard let player else { return }
        player.currentItem?.cancelPendingSeeks()
        seekGeneration &+= 1
        let generation = seekGeneration
        seeking = true
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600),
                    toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)) { [weak self] finished in
            Task { @MainActor in self?.finishSeek(generation: generation, finished: finished) }
        }
    }

    /// The stretch's own stop: not a pause from outside, so the play
    /// generation stays and its caller can go on to the next stretch.
    private func reachedStop() {
        player?.pause()
        isPlaying = false
        clearStop()
        stopCount &+= 1
    }

    func play() {
        guard player != nil else { return }
        playGeneration &+= 1
        clearStop()
        if time >= range.upperBound - 0.05 || time < range.lowerBound - 0.05 { seek(to: range.lowerBound) }
        isPlaying = true
        start()
    }

    /// Change the speed now (when playing) and for every later play, here and
    /// on the other trim surfaces.
    func setRate(_ newRate: Double) {
        rate = PlaybackSpeed.nearest(newRate)
        PlaybackSpeed.store(rate)
        if isPlaying, pendingStart == nil { player?.rate = Float(rate) }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        playGeneration &+= 1
        pendingStart = nil
        clearStop()
    }

    /// Where a `play(from:until:)` stops, while it plays.
    private(set) var stopTime: Double?
    private var stopObserver: Any?

    /// Play from `start` and stop at `stop` (both inside the range): a
    /// boundary waveform's stretch. Reaching the range's end stops on its own.
    func play(from start: Double, until stop: Double, alwaysStop: Bool = false) {
        guard player != nil, stop > start else { return }
        playGeneration &+= 1
        clearStop()
        seek(to: start)
        if alwaysStop || stop < range.upperBound - 0.01 { stopTime = stop }
        isPlaying = true
        self.start()
    }

    /// The item's end, for this play only: an end posted for an earlier play
    /// (queued while a newer one started) is not this one's.
    private func watchEnd() {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        guard let item = player?.currentItem else { return }
        let generation = playGeneration, watchers = observerGeneration
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.seeking, self.isPlaying, self.playGeneration == generation,
                      self.observerGeneration == watchers else { return }
                self.reachedEnd()
            }
        }
    }

    /// The play's watchers and its stop, all gone.
    private func clearStop() {
        clearObservers()
        stopTime = nil
    }

    /// Play the last `seconds` of the range and stop at its end: a quick
    /// check of how the section closes without sitting through it. The
    /// item's end time stops the player; reaching it rewinds as usual.
    func playEnding(seconds: Double = 3) {
        guard player != nil else { return }
        playGeneration &+= 1
        clearStop()
        seek(to: max(range.lowerBound, range.upperBound - seconds))
        isPlaying = true
        start()
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func tearDown() {
        clearStop()
        loadTask?.cancel()
        loadTask = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        player?.currentItem?.cancelPendingSeeks()
        player?.replaceCurrentItem(with: nil)
        player = nil
        loadedURL = nil
        isPlaying = false
        seeking = false
        pendingStart = nil
        seekGeneration &+= 1
        playGeneration &+= 1
    }
}

/// One highlight candidate with its ends adjustable: the picture on the
/// left over a filmstrip with start/end handles, the recording's transcript
/// on the right where the words inside the reel are highlighted and a click
/// on any word moves the nearer end to it. Every edit snaps to a word.
struct PodcastHighlightTrimView: View {
    let url: URL
    @Binding var candidate: HighlightCandidate
    let original: HighlightCandidate
    let trim: PodcastHighlightTrim
    var autoplay = false

    @Environment(\.workspacePageVisible) private var pageVisible
    @State private var playback = PodcastHighlightTrimPlayback()
    /// Handle positions while a drag is in flight; committed (snapped) on release.
    @State private var draft: (start: Double, end: Double)?
    @State private var windowStart: Double = 0
    @State private var windowSpan: Double = 60
    @State private var followsPlayback = true

    private var range: ClosedRange<Double> { candidate.sourceRange }
    private var editStart: Double { draft?.start ?? candidate.sourceStart }
    private var editEnd: Double { draft?.end ?? candidate.sourceEnd }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.spaceS) {
                PlayerView(player: playback.player, controlsStyle: .none)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black, in: RoundedRectangle(cornerRadius: Theme.mediaRadius))
                    .overlay(alignment: .center) {
                        if playback.player == nil {
                            ProgressView().controlSize(.small)
                        }
                    }
                filmstrip
                HStack(spacing: Theme.spaceM) {
                    Button(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill") {
                        playback.togglePlay()
                    }
                    .labelStyle(.iconOnly)
                    .help(playback.isPlaying ? "Pause (Space)" : "Play the reel from its start (Space)")
                    PlaybackSpeedControl(playback: playback)
                    Text("\(editStart.timecode)–\(editEnd.timecode) · \(editEnd - editStart, format: .number.precision(.fractionLength(1)))s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if candidate.isTrimmed(from: original) {
                        Text("suggested \(original.sourceStart.timecode)–\(original.sourceEnd.timecode)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button("Reset to Suggested") { commit(original.sourceRange, snap: false) }
                        .controlSize(.small)
                        .disabled(!candidate.isTrimmed(from: original))
                        .help("Return to the start and end the analysis suggested")
                }
                Text("Drag the handles, or click a word on the right to move the nearer end to it · I / O set the start / end at the playhead")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Divider().padding(.horizontal, Theme.spaceM)
            transcriptPanel
        }
        .onAppear {
            recenterWindow()
            playback.load(url: url, range: range, autoplay: autoplay)
        }
        .onChange(of: pageVisible) { _, visible in if !visible { playback.pause() } }
        .onDisappear { playback.tearDown() }
        .onChange(of: candidate.id) { _, _ in
            draft = nil
            followsPlayback = true
            recenterWindow()
            playback.retarget(url: url, range: range, autoplay: autoplay)
        }
        .onChange(of: range) { _, newRange in
            if draft == nil { playback.setRange(newRange) }
        }
        .background {
            PodcastHighlightScreeningKeys(isActive: { false }, rate: { _ in }, other: handleKey)
                .frame(width: 0, height: 0)
        }
    }

    // MARK: - Filmstrip

    private var filmstrip: some View {
        VideoTrimSlider(url: url, duration: windowSpan,
                        start: Binding(get: { editStart }, set: { draft = (start: $0, end: editEnd) }),
                        end: Binding(get: { editEnd }, set: { draft = (start: editStart, end: $0) }),
                        timeOffset: windowStart,
                        rulerInterval: windowSpan > 90 ? 10 : 5,
                        minimumSpan: PodcastHighlightTrim.minimumSpan,
                        showsTimes: false, stripHeight: 48,
                        onScrub: { playback.scrub(to: $0) },
                        onDragEnded: commitDraft)
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    let fraction = (playback.time - windowStart) / max(0.001, windowSpan)
                    if fraction >= 0, fraction <= 1 {
                        Rectangle().fill(.white)
                            .frame(width: 2, height: 48)
                            .offset(x: proxy.size.width * CGFloat(fraction) - 1)
                    }
                }
                .allowsHitTesting(false)
            }
            .help("The reel's start and end over the recording — drag past the edge and release to see more")
    }

    /// Window the filmstrip around the selection with room on both sides,
    /// so a handle can reach beyond the suggestion.
    private func recenterWindow() {
        let total = max(trim.duration, candidate.sourceEnd)
        let span = min(total, max(30, min(180, candidate.duration + 40)))
        windowSpan = span
        let center = (candidate.sourceStart + candidate.sourceEnd) / 2
        windowStart = min(max(0, center - span / 2), max(0, total - span))
    }

    private func commitDraft() {
        guard let draft else { return }
        self.draft = nil
        commit(draft.start...max(draft.start, draft.end), snap: true)
    }

    /// Apply a new range (snapped to words unless told otherwise), retarget
    /// playback, and re-window the strip if the range escaped it.
    private func commit(_ newRange: ClosedRange<Double>, snap: Bool) {
        let snapped = snap ? trim.snapped(start: newRange.lowerBound, end: newRange.upperBound) : newRange
        candidate.sourceStart = snapped.lowerBound
        candidate.sourceEnd = snapped.upperBound
        playback.setRange(snapped)
        let margin = windowSpan * 0.05
        if snapped.lowerBound < windowStart + margin || snapped.upperBound > windowStart + windowSpan - margin {
            withAnimation(.easeInOut(duration: 0.2)) { recenterWindow() }
        }
    }

    /// Space plays or pauses; I and O move the start or end to the playhead.
    private func handleKey(_ event: NSEvent) -> Bool {
        switch event.charactersIgnoringModifiers?.lowercased() {
        case " ":
            playback.togglePlay()
        case "i":
            commit(playback.time...max(playback.time + PodcastHighlightTrim.minimumSpan, candidate.sourceEnd), snap: true)
        case "o":
            commit(min(candidate.sourceStart, playback.time - PodcastHighlightTrim.minimumSpan)...playback.time, snap: true)
        default:
            return false
        }
        return true
    }

    // MARK: - Transcript

    private var transcriptPanel: some View {
        let current = trim.lineID(at: playback.time)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionLabel("Transcript")
                Spacer()
                Toggle("Follow", isOn: $followsPlayback).toggleStyle(.checkbox).controlSize(.small)
                    .help("Keep the line being spoken in view")
            }
            .padding(.horizontal, Theme.spaceS)
            .padding(.bottom, Theme.spaceS)
            Divider()
            if trim.lines.isEmpty {
                Text("No transcript for this recording. Transcribe the file from the Sources screen to trim by words.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(Theme.spaceM)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(trim.lines) { line in
                                transcriptLine(line, isCurrent: line.id == current)
                                    .id(line.id)
                            }
                        }
                        .padding(Theme.spaceS)
                    }
                    .onAppear { scrollToSelection(proxy) }
                    .onChange(of: candidate.id) { _, _ in scrollToSelection(proxy) }
                    .onChange(of: current) { _, id in
                        guard followsPlayback, playback.isPlaying, let id else { return }
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
        .frame(width: 360)
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy) {
        guard let id = trim.lineID(at: candidate.sourceStart + 0.1) else { return }
        proxy.scrollTo(id, anchor: .top)
    }

    private func transcriptLine(_ line: PodcastHighlightTrim.Line, isCurrent: Bool) -> some View {
        HStack(alignment: .top, spacing: Theme.spaceS) {
            Button(line.start.timecode) {
                playback.seek(to: line.start)
            }
            .buttonStyle(.plain)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 40, alignment: .trailing)
            .help("Move the playhead to \(line.start.timecode)")
            VStack(alignment: .leading, spacing: 2) {
                if let speaker = line.speaker {
                    SpeakerPill(speaker: speaker, font: .caption.weight(.semibold))
                }
                FlowLayout(spacing: Theme.spaceXS) {
                    ForEach(line.words) { word in
                        wordToken(word)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.spaceS)
        .padding(.vertical, 4)
        .background(isCurrent ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    }

    private func wordToken(_ word: PodcastHighlightTrim.Word) -> some View {
        let inside = trim.contains(word, in: range)
        let spoken = playback.time >= word.start && playback.time < word.end
        return Button {
            select(word)
        } label: {
            // The word being spoken is unmistakable: yellow block, dark text.
            // No weight change: a bold word is wider and rewraps the line.
            Text(word.text)
                .font(.callout)
                .foregroundStyle(spoken ? Color.black : inside ? Color.primary : Color.secondary)
                .padding(.horizontal, 2)
                .background(spoken ? Color.yellow : inside ? Color.accentColor.opacity(0.28) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 3))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(inside ? "Trim the reel's \(trim.edge(for: word, in: range) == .start ? "start" : "end") to here"
                     : "Extend the reel's \(trim.edge(for: word, in: range) == .start ? "start" : "end") to here")
        .accessibilityLabel("\(word.text), \(word.start.timecode)")
        .accessibilityAddTraits(inside ? .isSelected : [])
    }

    /// Move the nearer end and park the preview without starting playback.
    private func select(_ word: PodcastHighlightTrim.Word) {
        let edge = trim.edge(for: word, in: range)
        commit(trim.range(range, selecting: word), snap: false)
        switch edge {
        case .start:
            playback.seek(to: candidate.sourceStart)
        case .end:
            playback.seek(to: max(candidate.sourceStart, candidate.sourceEnd - 3))
        }
        playback.pause()
    }
}

/// The Play button's sheet in the list view: the same trim surface with a
/// Done button. Edits land on the bound candidate as they are made. Discard
/// unchecks the highlight in the list so it is left out of the render.
struct PodcastHighlightTrimSheet: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @Binding var candidate: HighlightCandidate
    let original: HighlightCandidate
    let trim: PodcastHighlightTrim
    var onDiscard: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            HStack {
                VStack(alignment: .leading, spacing: Theme.spaceXS) {
                    Text(candidate.title).font(.headline).lineLimit(1)
                    Text(candidate.reason).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if let onDiscard {
                    Button("Discard", role: .destructive) {
                        onDiscard()
                        dismiss()
                    }
                    .help("Leave this highlight out — it stays in the list, unchecked, in case you change your mind")
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            PodcastHighlightTrimView(url: url, candidate: $candidate, original: original, trim: trim)
        }
        .padding(Theme.spaceM)
        .frame(width: PodcastHighlightTrimView.sheetWidth, height: PodcastHighlightTrimView.sheetHeight)
        .modalCloseButton { dismiss() }
    }
}

extension PodcastHighlightTrimView {
    /// Sheet size that fits the picture, the filmstrip and the transcript column.
    static let sheetWidth: CGFloat = 1240
    static let sheetHeight: CGFloat = 780
}
