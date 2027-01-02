import SwiftUI
import AVKit
import Vision

/// Shared by the analysis re-run controls. With no edits to lose and one
/// model to use it proceeds immediately; otherwise it asks, with one
/// button per model in `options` (the default from Settings first).
struct ConfirmTranscriptLoss: ViewModifier {
    @Binding var isRequested: Bool
    let count: Int
    var options: [TranscriptionEngine] = [.apple(.recognizer)]
    let action: (TranscriptionEngine?) -> Void

    static func message(count: Int) -> String {
        "This transcript has \(count) edited lines. Re-transcribing makes a new transcript set; the edited set stays in the sets list but stops being active."
    }

    private var asks: Bool { count > 0 || options.count > 1 }

    func body(content: Content) -> some View {
        content
            .onChange(of: isRequested) { _, requested in
                if requested && !asks {
                    isRequested = false
                    action(nil)
                }
            }
            .confirmationDialog("Re-transcribe this video?", isPresented: Binding(
                get: { isRequested && asks }, set: { isRequested = $0 }
            )) {
                RetranscribeButtons(options: options, destructive: count > 0, action: action)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text([count > 0 ? Self.message(count: count) : nil,
                      options.count > 1 ? TranscriptionModelChoiceDialog.message(for: options) : nil]
                    .compactMap { $0 }.joined(separator: " "))
            }
    }
}

/// The confirming buttons of a re-transcribe dialog: one per model
/// when there is a choice (the default from Settings first), otherwise the
/// single discard button. `destructive` marks the per-model buttons when
/// confirming also throws something away.
struct RetranscribeButtons: View {
    let options: [TranscriptionEngine]
    let destructive: Bool
    let action: (TranscriptionEngine?) -> Void

    var body: some View {
        if options.count > 1 {
            ForEach(options) { engine in
                Button("Re-transcribe with \(engine.label)", role: destructive ? .destructive : nil) { action(engine) }
            }
        } else {
            Button("Discard Transcript and Re-transcribe", role: .destructive) { action(nil) }
        }
    }
}

/// Copy and clear the messages shown by App Log.
struct LogActions: View {
    let isEmpty: Bool
    /// Read when copied, not each time the log grows.
    let lines: () -> [String]
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button("Copy Log", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(lines().joined(separator: "\n"), forType: .string)
            }
            .help("Copy the whole log to the clipboard")
            Button("Clear Log", systemImage: "trash", role: .destructive) {
                clear()
            }
            .help("Clear the log")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderlessHover)
        .controlSize(.small)
        .disabled(isEmpty)
    }
}

/// Icon + text label for toolbar bubble buttons. Toolbars render plain Label
/// buttons icon-only regardless of labelStyle, so this spells the content
/// out — with breathing room so the text doesn't touch the bubble edges.
struct ToolbarBubbleLabel: View {
    let text: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
            Text(text)
        }
        .padding(.horizontal, 6)
    }
}

/// Async, disk-cached video frame thumbnail.
struct VideoThumbnail: View {
    @Environment(AppStore.self) private var store
    let url: URL
    let time: Double
    var cornerRadius: CGFloat = 6
    var contentMode: ContentMode = .fill
    /// Only this part of the frame (fractions, top-left origin), scaled to
    /// fill the view: a speaker's cell of a call, a tracked crop.
    var window: FreeCropRect? = nil
    /// Builder holds paint on the source image, before the thumbnail's crop.
    var telestration: Telestration? = nil

    @State private var image: NSImage?
    @State private var loadedKey: String?
    @State private var requestedKey: String?

    private var key: String { Self.cacheKey(url: url, time: time) }

    nonisolated static func cacheKey(url: URL, time: Double) -> String { "\(url.path)|\(time)|frame" }

    /// The frame this thumbnail would paint, if it is already in memory —
    /// drag previews are snapshotted at once and cannot wait for a load.
    nonisolated static func cachedFrame(url: URL, time: Double) -> NSImage? {
        ImageCache.cached(key: cacheKey(url: url, time: time))
    }

    var body: some View {
        ZStack {
            // A memory-cache hit paints immediately — a card scrolled back
            // into view doesn't flash its placeholder or re-read the JPEG.
            if !FootageAvailability.isPresent(path: url.path) {
                Rectangle().fill(.quaternary)
                    .overlay {
                        Label("Not on this Mac", systemImage: "video.slash")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    }
            } else if let image = image ?? ImageCache.cached(key: key) {
                // Color.clear adopts exactly the proposed size; the overlay
                // draws the aspect-fill image within it without inflating the
                // view's own layout size the way a bare .fill image does.
                Color.clear
                    .overlay {
                        if let window {
                            GeometryReader { geo in
                                let fullWidth = geo.size.width / max(0.01, window.wFrac)
                                let fullHeight = geo.size.height / max(0.01, window.hFrac)
                                Image(nsImage: image)
                                    .resizable()
                                    .frame(width: fullWidth, height: fullHeight)
                                    .overlay { TelestrationStillOverlay(drawing: telestration) }
                                    .offset(x: -window.xFrac * fullWidth, y: -window.yFrac * fullHeight)
                            }
                        } else {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: contentMode)
                                .overlay { TelestrationStillOverlay(drawing: telestration) }
                        }
                    }
            } else {
                Rectangle()
                    .fill(.quaternary)
                ProgressView()
                    .controlSize(.small)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        // Fill scaling overflows the frame; keep hit testing inside it too.
        .contentShape(Rectangle())
        .task(id: key) {

            // Track which key is loaded rather than guarding on image ==
            // nil, which froze the thumbnail on its first frame when the
            // same view was later given a different time (preview scrub).
            let key = key
            guard !Task.isCancelled else { return }
            requestedKey = key
            guard loadedKey != key else { return }
            if let hit = ImageCache.cached(key: key) {
                image = hit
                loadedKey = key
                return
            }
            if let data = await store.thumbnails.thumbnail(for: url, at: time),
               let loaded = await ImageCache.image(data: data, key: key, maxPixel: 480) {
                guard !Task.isCancelled, key == requestedKey else { return }
                image = loaded
                loadedKey = key
            }
        }
    }
}

/// Circular avatar showing a person's face, auto-cropped (Vision face
/// detection) from the frame where they first appear — Messages-style.
/// Falls back to initials over a neutral circle when no frame or face exists.
struct PersonFaceAvatar: View {
    @Environment(AppStore.self) private var store
    let person: PersonRecord
    var size: CGFloat = 44

    @State private var image: NSImage?
    /// Whose face `image` holds — the same view instance can be handed a
    /// different person (e.g. the People detail header on selection change),
    /// and the same person can get a new hand-picked avatar.
    @State private var loadedKey: String?
    /// Bumped when a Refresh brings avatars down, so the saved file is read again.
    @State private var arrivals = 0

    /// Finished avatars shared by every instance, so the same person in the
    /// roster, a picker and the detail header is found once, not per view.
    private static let sharedImages: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 400
        return cache
    }()

    private var initials: String {
        person.name.split(separator: " ").prefix(2)
            .compactMap(\.first).map(String.init).joined()
    }

    /// Reload key: person plus their avatar override, so a fresh pick
    /// re-renders in place.
    private var avatarKey: String {
        // The profile comes first: person ids repeat across profile databases.
        "\(store.profileGeneration)|\(person.id)|\(person.avatarVideoID ?? -1)|\(person.avatarTime ?? -1)|\(person.avatarBoxJSON ?? "")|\(store.personPortraitVersions[person.id, default: 0])"
    }

    var body: some View {
        ZStack {
            if let image {
                Color.clear
                    .overlay {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
            } else {
                Circle()
                    .fill(.quaternary)
                if initials.isEmpty {
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.4))
                        .foregroundStyle(.secondary)
                } else {
                    Text(initials)
                        .font(.system(size: size * 0.36, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .onReceive(NotificationCenter.default.publisher(for: PersonAvatarStore.arrived)) { _ in
            Self.sharedImages.removeAllObjects()
            arrivals += 1
        }
        .task(id: "\(avatarKey)|\(arrivals)") {
            let loadKey = "\(avatarKey)|\(arrivals)"
            guard loadedKey != loadKey else { return }
            let generation = store.profileGeneration
            // Another person's face never stands in while this one loads.
            if loadedKey?.hasPrefix("\(generation)|\(person.id)|") != true { image = nil }
            // Person ids are per profile database.
            let cacheKey = "\(store.activeProfile.profileName)|\(avatarKey)" as NSString
            if let cached = Self.sharedImages.object(forKey: cacheKey) {
                image = cached
                loadedKey = loadKey
                return
            }
            // The picture saved on disk: it shows a face for a file that is
            // not on this Mac, and it is what Asset Sync carries to teammates.
            let profile = store.activeProfile
            let fileURL = PersonAvatarStore.url(folder: PersonAvatarStore.folder(profileID: profile.profileID, name: profile.profileName),
                                                key: person.key)
            let signature = PersonAvatarStore.signature(avatarVideoID: person.avatarVideoID, avatarTime: person.avatarTime,
                                                        avatarBoxJSON: person.avatarBoxJSON)
            var saved: PersonAvatarStore.Saved?
            if let fileURL { saved = await PersonAvatarStore.read(fileURL) }
            // A cancelled load, or one that outlived a profile switch, belongs to someone else.
            guard !Task.isCancelled, generation == store.profileGeneration else { return }
            let version = store.personPortraitVersions[person.id, default: 0]
            let keep = PersonAvatarStore.choice(onDisk: saved != nil, stored: saved?.signature, signature: signature,
                                                changedThisSession: store.portraitChangedSinceSave(person.id))
            let onDisk = saved.flatMap { NSImage(data: $0.data) }
            if keep == .disk, let onDisk {
                image = onDisk
                Self.sharedImages.setObject(onDisk, forKey: cacheKey)
                loadedKey = loadKey
                return
            }
            let cropped = await Self.crop(person: person, store: store)
            guard !Task.isCancelled, generation == store.profileGeneration else { return }
            loadedKey = loadKey
            guard let cropped, cropped.exact || onDisk == nil else {
                // No video to crop from here, or only a stand-in for the frame
                // a teammate picked: the saved picture beats both, and stays as it is.
                image = onDisk ?? cropped?.image
                return
            }
            image = cropped.image
            Self.sharedImages.setObject(cropped.image, forKey: cacheKey)
            // Cropped just now from the right video: keep it. Encoding and the write are off the main actor.
            if cropped.exact, let fileURL, let cg = cropped.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                store.personPortraitSavedVersions[person.id] = version
                Task.detached(priority: .utility) {
                    do { _ = try await PersonAvatarStore.save(cg, to: fileURL, signature: signature) }
                    catch { ErrorLog.record("Person avatar", error.localizedDescription) }
                }
            }
        }
    }

    /// A cropped face and whether it is the one the person's record asks for.
    struct Cropped {
        var image: NSImage
        /// False when a frame was hand-picked but its video cannot be read
        /// here and another video stood in. Such a face may be shown; it is
        /// never saved, or it would replace the picked one for every teammate.
        var exact: Bool
    }

    /// The person's face cropped from footage on this Mac, or nil when none
    /// of it can be read. Used by the view and by the save-all-avatars job.
    static func crop(person: PersonRecord, store: AppStore) async -> Cropped? {
        let picked = person.avatarVideoID != nil && person.avatarTime != nil
        if picked, let image = await pickedFace(person: person, store: store) {
            return Cropped(image: image, exact: true)
        }
        guard !Task.isCancelled else { return nil }
        return await automaticFace(person: person, store: store).map { Cropped(image: $0, exact: !picked) }
    }

    /// Decoding and cropping a frame takes the main thread long enough to notice in a roster.
    @concurrent nonisolated private static func croppedOffMain(from data: Data, faceBox: CGRect?) async -> NSImage? {
        avatarImage(from: data, faceBox: faceBox)
    }

    /// The user's hand-picked avatar frame wins over everything.
    private static func pickedFace(person: PersonRecord, store: AppStore) async -> NSImage? {
        if let videoID = person.avatarVideoID, let time = person.avatarTime,
           let video = store.videos.first(where: { $0.id == videoID }),
           let frame = await ThumbnailService.jpegFrame(url: video.url, at: time,
                                                        maxDimension: 720) {
            // Stored top-left normalized box → Vision's bottom-left.
            var faceBox = person.avatarBox.map { box in
                CGRect(x: box.x, y: 1 - box.y - box.h, width: box.w, height: box.h)
            }
            if faceBox == nil { faceBox = await Self.detectFace(in: frame) }
            guard !Task.isCancelled else { return nil }
            return await croppedOffMain(from: frame, faceBox: faceBox)
        }
        return nil
    }

    private static func automaticFace(person: PersonRecord, store: AppStore) async -> NSImage? {
        // A user-drawn marker is ground truth for who's in the box —
        // find the face INSIDE it. Without this, two people sharing a
        // scene both get the frame's largest face.
        if let reference = await store.personMarkerReference(for: person.id) {
            return await Self.markedAvatar(url: reference.url, marker: reference.marker)
        }
        // The people pass already cropped this person out of a frame:
        // that box is the right face even when a scene shows several
        // people (a podcast grid), where the largest face is anyone's.
        if let portrait = await store.personRosterPortrait(for: person.id) {
            let cropped = await Self.markedAvatar(url: portrait.url, marker: portrait.marker)
            guard !Task.isCancelled else { return nil }
            if let cropped { return cropped }
        }
        guard let scene = store.scenes.first(where: { $0.tags.contains(person.tag) })
        else { return nil }
        let time = (scene.startTime + scene.endTime) / 2
        guard let data = await store.thumbnails.thumbnail(for: scene.videoURL, at: time)
        else { return nil }
        let faceBox = await Self.detectFace(in: data)
        guard !Task.isCancelled else { return nil }
        return await croppedOffMain(from: data, faceBox: faceBox)
    }

    /// The marked person's head. Faces are looked for in the whole frame
    /// first — a wide fight shot leaves each face only a few dozen pixels
    /// and a crop to the body box loses context Vision needs — and the one
    /// inside the marker wins; when the chosen moment shows none (turned
    /// away), nearby frames are tried. Then inside the body crop itself.
    /// With no face at all, the head zone at the top of the body box is
    /// used; the old centred crop of the box gave a torso.
    @concurrent nonisolated static func markedAvatar(url: URL, marker: PersonMarker) async -> NSImage? {
        // The chosen moment, then nearby frames, for a face inside the box.
        if let found = await PortraitMoment.faceFrame(url: url, marker: marker,
                                                      duration: await PortraitMoment.duration(of: url)) {
            return avatarImage(from: found.frame, faceBox: found.face)
        }
        guard !Task.isCancelled,
              let frame = await ThumbnailService.jpegFrame(url: url, at: marker.atTime, maxDimension: 1280)
        else { return nil }
        if let portrait = Analyzer.markerPortrait(from: frame, marker: marker),
           let faceBox = await detectFace(in: portrait) {
            return avatarImage(from: portrait, faceBox: faceBox)
        }
        guard let source = NSImage(data: frame),
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let rect = AvatarCrop.headRect(imageSize: CGSize(width: cg.width, height: cg.height), marker: marker)
        guard !rect.isEmpty, let cropped = cg.cropping(to: rect) else { return nil }
        return NSImage(cgImage: cropped, size: rect.size)
    }

    /// Largest detected face as a normalized bounding box (bottom-left
    /// origin, Vision convention); nil when no face is found.
    nonisolated static func detectFace(in data: Data) async -> CGRect? {
        await detectFaces(in: data).first
    }

    /// Every detected face, largest first, as normalized bounding boxes
    /// (bottom-left origin, Vision convention). The avatar picker offers
    /// each one as a candidate crop.
    ///
    /// Uses Vision's async request API: the legacy `VNImageRequestHandler`
    /// call blocks its thread while waiting on Vision's own queue, and when a
    /// roster of avatars loads at once that parks every cooperative-pool
    /// thread, so no other async work in the app (video previews included)
    /// can run until Vision returns.
    nonisolated static func detectFaces(in data: Data) async -> [CGRect] {
        let request = DetectFaceRectanglesRequest()
        guard let observations = try? await request.perform(on: data) else { return [] }
        return observations
            .map { CGRect(x: $0.boundingBox.origin.x, y: $0.boundingBox.origin.y,
                          width: $0.boundingBox.width, height: $0.boundingBox.height) }
            .sorted { $0.width > $1.width }
    }

    /// Square crop around the face (see `AvatarCrop.rect`), falling back to
    /// the image centre when no face was detected.
    nonisolated static func avatarImage(from data: Data, faceBox: CGRect?) -> NSImage? {
        guard let source = NSImage(data: data),
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        let rect = AvatarCrop.rect(imageSize: CGSize(width: cg.width, height: cg.height), faceBox: faceBox)
        guard !rect.isEmpty, let cropped = cg.cropping(to: rect) else { return source }
        return NSImage(cgImage: cropped, size: rect.size)
    }
}

/// AVPlayerView wrapper used instead of SwiftUI's VideoPlayer, which crashes
/// at runtime on macOS 27 betas (the _AVKit_SwiftUI shim fails to resolve the
/// AVPlayerView superclass metadata and aborts). Referencing AVPlayerView
/// directly also guarantees AVKit is linked into the process.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer?
    /// `.none` when the caller draws its own transport (the highlight trim
    /// view), so the full-file scrubber cannot escape the reel's range.
    var controlsStyle: AVPlayerViewControlsStyle = .inline

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = controlsStyle
        view.showsFullScreenToggleButton = controlsStyle != .none
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        nsView.player = player
    }
}

/// A speaker's name as a pill in their transcript colour: the Express
/// preview list and every transcript column that names speakers share it.
struct SpeakerPill: View {
    let speaker: String
    var font: Font = .callout.weight(.semibold)

    var body: some View {
        let color = SpeakerColors.color(for: speaker)
        Text(speaker)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, Theme.spaceS)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
    }
}

/// One color per speaker name, stable across launches, so the outline on
/// the picture and the name in the transcript column read as the same
/// person. Speakers shown together never share one (see
/// `SpeakerColorAssignment`). "Unknown" stays grey.
enum SpeakerColors {
    static let palette: [Color] = [.orange, .green, .pink, .cyan, .yellow, .purple, .mint, .indigo]

    static func color(for label: String) -> Color {
        if label == TranscriptSpeakers.unknownLabel { return .gray }
        return palette[SpeakerColorBook.shared.assignment.slot(label, count: palette.count)]
    }

    /// The same hue softened for running text: lighter in dark mode, darker
    /// in light mode, so whole paragraphs of it stay easy to read.
    static func pastel(for label: String) -> Color { color(for: label).mix(with: .primary, by: 0.42) }
}

/// The remembered colour of every speaker name, one for the whole app so a
/// name reads the same in every list and transcript.
@Observable
final class SpeakerColorBook {
    static let shared = SpeakerColorBook()
    private static let slotsKey = "speakerColors.slots"
    private static let peersKey = "speakerColors.peers"
    private(set) var assignment: SpeakerColorAssignment

    private init() {
        let defaults = UserDefaults.standard
        let slots = defaults.dictionary(forKey: Self.slotsKey) as? [String: Int] ?? [:]
        let peers = (defaults.dictionary(forKey: Self.peersKey) as? [String: [String]] ?? [:]).mapValues(Set.init)
        assignment = SpeakerColorAssignment(slots: slots, peers: peers)
    }

    /// These names are on screen together and must not share a colour.
    func register(_ names: Set<String>) {
        var updated = assignment
        updated.register(names.subtracting([TranscriptSpeakers.unknownLabel]), count: SpeakerColors.palette.count)
        guard updated != assignment else { return }
        assignment = updated
        UserDefaults.standard.set(updated.slots, forKey: Self.slotsKey)
        UserDefaults.standard.set(updated.peers.mapValues { $0.sorted() }, forKey: Self.peersKey)
    }
}

extension View {
    /// The speakers this view names: each gets a colour of its own.
    func speakerColors(for names: Set<String>) -> some View {
        onChange(of: names, initial: true) { _, names in SpeakerColorBook.shared.register(names) }
    }
}

/// Modal player used by both the Library and the scene browser. With a
/// `transcriptVideoID` the transcript of the played range sits beside the
/// picture, follows playback, and seeks on click.
struct PlayerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var store
    let url: URL
    var transcriptVideoID: Int64? = nil
    let title: String
    var startTime: Double = 0
    /// Stop playback here (e.g. a scene's end) instead of running on to the
    /// end of the source file. Playing again restarts at `startTime`.
    var endTime: Double?
    /// When set, I and O mark in and out while watching and B adds that
    /// source range as B-roll — no sheet, no trimming detour. Returns a
    /// message when the range could not be added as asked.
    var onMarkAsBRoll: ((_ start: Double, _ end: Double) -> String?)?

    @State private var player: AVPlayer?
    @State private var endObserver: NSObjectProtocol?
    @State private var timeObserver: Any?
    @State private var playbackTime: Double?
    @State private var transcript: [TranscriptRow] = []
    @State private var transcriptLoaded = false
    @State private var speakerLabels: [Int64: String] = [:]
    @State private var speakerTurns: [SpeakerTurn] = []
    @State private var speakerRoster: [VideoPersonRecord] = []
    /// The played file's pixel size, so simulated platform chrome fits the picture.
    @State private var videoSize: CGSize?
    @State private var markIn: Double?
    @State private var markOut: Double?
    @State private var markProblem: String?

    private var currentTime: Double { player?.currentTime().seconds ?? startTime }

    /// The rows the played range touches, in order, original language only.
    private var sceneTranscript: [TranscriptRow] {
        transcript.filter { !$0.isTranslation && $0.endTime > startTime && $0.startTime < (endTime ?? .infinity) }
            .sorted { $0.startTime < $1.startTime }
    }

    private var currentRow: TranscriptRow? {
        let time = playbackTime ?? startTime
        return sceneTranscript.last { $0.startTime <= time + 0.05 }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                PlatformChromePicker().fixedSize()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()

            HStack(spacing: 0) {
                PlayerView(player: player)
                    .frame(minWidth: 420, minHeight: 560)
                    .overlay { speakerOutline }
                    .overlay { platformChrome }
                if transcriptVideoID != nil {
                    Divider()
                    transcriptPanel
                }
            }

            if onMarkAsBRoll != nil {
                HStack(spacing: Theme.spaceM) {
                    Text(markProblem ?? "I marks in · O marks out · B adds it as B-roll at the playhead")
                        .font(.caption)
                        .foregroundStyle(markProblem == nil ? AnyShapeStyle(.secondary)
                                         : AnyShapeStyle(Color.orange))
                    Spacer()
                    if let markIn {
                        Text("In \(markIn.timecode)")
                            .font(.caption.monospacedDigit())
                    }
                    if let markOut {
                        Text("Out \(markOut.timecode)")
                            .font(.caption.monospacedDigit())
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, Theme.spaceS)
            }
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "iIoObB"), phases: .down) { press in
            guard let onMarkAsBRoll else { return .ignored }
            switch press.characters.lowercased() {
            case "i":
                markIn = currentTime
            case "o":
                markOut = currentTime
            default:
                let start = markIn ?? startTime
                let end = markOut ?? max(start + 1, currentTime)
                guard end > start + 0.1 else { return .handled }
                if let problem = onMarkAsBRoll(start, end) {
                    markProblem = problem
                } else {
                    dismiss()
                }
            }
            return .handled
        }
        .modalCloseButton { dismiss() }
        .task(id: transcriptVideoID) {
            guard let transcriptVideoID else { return }
            transcript = await store.transcriptRows(videoID: transcriptVideoID)
            transcriptLoaded = true
            let speakers = await store.speakerTurns(videoID: transcriptVideoID)
            speakerTurns = speakers.turns
            speakerRoster = speakers.roster
            speakerLabels = TranscriptSpeakers.labels(for: sceneTranscript, turns: speakers.turns,
                                                      roster: speakers.roster, people: store.people)
            SpeakerColorBook.shared.register(Set(speakerLabels.values))
        }
        .task(id: url) {
            // Each await can outlive the view (dismissed while Drive fetches):
            // stop before building a player or registering observers nobody
            // will remove.
            guard await DrivePlayback.prepare(url), !Task.isCancelled else { return }
            guard let asset = try? await DriveLocalAsset.make(url), !Task.isCancelled else { return }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let size = natural.applying(transform)
                videoSize = CGSize(width: abs(size.width), height: abs(size.height))
            }
            guard !Task.isCancelled else { return }
            let item = AVPlayerItem(asset: asset)
            if let endTime, endTime > startTime {
                item.forwardPlaybackEndTime = CMTime(seconds: endTime, preferredTimescale: 600)
            }
            let player = AVPlayer(playerItem: item)
            if startTime > 0 {
                // Seeking before the item is ready gets dropped, leaving the
                // poster on the file's first frame — wait for readiness so
                // the still shows the scene's actual start.
                let target = CMTime(seconds: startTime, preferredTimescale: 600)
                Task { [weak player, weak item] in
                    for _ in 0..<100 where item?.status != .readyToPlay {
                        if item?.status == .failed { return }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    await player?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
            if endTime != nil {
                // Hitting the scene's end rewinds to its start (paused), so
                // pressing play replays the scene instead of running on.
                let start = startTime
                endObserver = NotificationCenter.default.addObserver(
                    forName: AVPlayerItem.didPlayToEndTimeNotification,
                    object: item, queue: .main) { [weak player] _ in
                    player?.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                                 toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
            if transcriptVideoID != nil {
                timeObserver = player.addPeriodicTimeObserver(
                    forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { time in
                    Task { @MainActor in playbackTime = time.seconds }
                }
            }
            player.play()
            self.player = player
        }
        .onDisappear {
            if let timeObserver { player?.removeTimeObserver(timeObserver) }
            timeObserver = nil
            player?.pause()
            player = nil
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
            }
            endObserver = nil
        }
    }

    /// The simulated platform's buttons over the picture (aspect-fit rect).
    @ViewBuilder
    private var platformChrome: some View {
        if let videoSize, videoSize.width > 0, videoSize.height > 0 {
            GeometryReader { geo in
                let rect = AVMakeRect(aspectRatio: videoSize, insideRect: CGRect(origin: .zero, size: geo.size))
                PlatformChromeLayer(size: rect.size,
                                    safeAreaSettings: store.activeProfile.defaultRenderSettings.platformSafeArea)
                    .offset(x: rect.minX, y: rect.minY)
            }
            .allowsHitTesting(false)
        }
    }

    /// The video the transcript belongs to, for its layout and tiles.
    private var transcriptVideo: VideoRecord? {
        guard let transcriptVideoID else { return nil }
        return store.videos.first { $0.id == transcriptVideoID }
    }

    /// Who the speaker map says is talking right now, as an outline around
    /// their cell (or side) of the picture with their name in the corner,
    /// in the same color as their name in the transcript column. Draws the
    /// stored map, so a wrong outline shows where the map is wrong.
    @ViewBuilder
    private var speakerOutline: some View {
        if let video = transcriptVideo, !speakerTurns.isEmpty {
            GeometryReader { geo in
                let videoRect = AVMakeRect(
                    aspectRatio: CGSize(width: max(1, video.width), height: max(1, video.height)),
                    insideRect: CGRect(origin: .zero, size: geo.size))
                let time = playbackTime ?? startTime
                if let spot = SpeakerSpotlight.at(time, tiles: video.podcastTiles,
                                                  layout: video.podcastLayout.flatMap(PodcastLayout.init(rawValue:)),
                                                  seamX: video.podcastSeamX,
                                                  turns: speakerTurns, roster: speakerRoster,
                                                  people: store.people, row: currentRow) {
                    let rect = CGRect(x: videoRect.minX + spot.x * videoRect.width,
                                      y: videoRect.minY + spot.y * videoRect.height,
                                      width: spot.w * videoRect.width,
                                      height: spot.h * videoRect.height).insetBy(dx: 1.5, dy: 1.5)
                    let color = SpeakerColors.color(for: spot.label)
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(color, lineWidth: 3)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                        Text(spot.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(color, in: RoundedRectangle(cornerRadius: 4))
                            .offset(x: rect.minX + 6, y: rect.minY + 6)
                    }
                    .animation(.easeInOut(duration: 0.15), value: spot)
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// The whole transcript of the played range; the line being spoken is
    /// highlighted and kept in view, and a click seeks to a line.
    private var transcriptPanel: some View {
        let rows = sceneTranscript
        let current = currentRow?.id
        return VStack(alignment: .leading, spacing: 0) {
            Text("Transcript")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.spaceM)
                .padding(.vertical, Theme.spaceS)
            Divider()
            if rows.isEmpty {
                Text(transcriptLoaded ? "No transcript for this part. Transcribe the file from the Sources screen." : "Loading the transcript…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(Theme.spaceM)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(rows) { row in
                                Button {
                                    player?.seek(to: CMTime(seconds: row.startTime, preferredTimescale: 600),
                                                 toleranceBefore: .zero, toleranceAfter: .zero)
                                    playbackTime = row.startTime
                                } label: {
                                    HStack(alignment: .top, spacing: Theme.spaceS) {
                                        Text(row.startTime.timecode)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 40, alignment: .trailing)
                                        VStack(alignment: .leading, spacing: 2) {
                                            if let speaker = speakerLabels[row.id] {
                                                SpeakerPill(speaker: speaker, font: .caption.weight(.semibold))
                                            }
                                            Text(row.text)
                                                .font(.callout)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, Theme.spaceS)
                                    .padding(.vertical, 4)
                                    .background(row.id == current ? Color.accentColor.opacity(0.18) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(row.id)
                                .help("Play from \(row.startTime.timecode)")
                            }
                        }
                        .padding(Theme.spaceS)
                    }
                    .onChange(of: current) { _, id in
                        if let id { withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
                    }
                }
            }
        }
        .frame(width: 320)
    }
}

/// Bare AVPlayerLayer host — no controls — for inline playback inside cards.
final class PlayerLayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer = CALayer()
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct InlinePlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    var gravity: AVLayerVideoGravity = .resizeAspectFill

    func makeNSView(context: Context) -> PlayerLayerHostView {
        let view = PlayerLayerHostView(frame: .zero)
        view.playerLayer.player = player
        view.playerLayer.videoGravity = gravity
        return view
    }

    func updateNSView(_ view: PlayerLayerHostView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
        if view.playerLayer.videoGravity != gravity {
            view.playerLayer.videoGravity = gravity
        }
    }
}

/// Scene playback in place of the card thumbnail: click to play exactly the
/// scene's [start, end] range, click again — or let it finish — to return
/// to the thumbnail. Wide scenes honor the analyzer's suggested 9:16 crop
/// position when one was recorded, so the preview shows the scene the way
/// it would crop in a reel.
struct SceneInlinePlayer: View {
    @Environment(\.workspacePageVisible) private var pageVisible
    @Environment(AppStore.self) private var store
    let scene: SceneRecord
    /// false: only the play glyph plays (and a stop glyph stops), leaving a
    /// click anywhere else to the card, e.g. to select it.
    var clickPlays = true
    /// The whole picture, without the reel's crop.
    var whole = false

    @State private var playbackFetchTask: Task<Void, Never>?
    @State private var player: AVPlayer?
    @State private var endObserver: NSObjectProtocol?

    var body: some View {
        ZStack {
            // Stays underneath as the poster while the player gets ready;
            // talk footage opens on whoever is speaking at the scene's start.
            let poster = scene.posterFrame(videoType: store.videos.first { $0.id == scene.videoID }?.type)
            if whole {
                Color.black
                VideoThumbnail(url: scene.videoURL, time: poster.time, contentMode: .fit)
            } else {
                VideoThumbnail(url: scene.videoURL, time: poster.time, window: poster.window)
            }
            if let player, whole {
                Color.black
                InlinePlayerLayerView(player: player, gravity: .resizeAspect)
                if !clickPlays { glyphButton("stop.circle.fill") }
            } else if let player {
                GeometryReader { proxy in
                    let size = proxy.size
                    if scene.wide, let path = scene.centerStagePath {
                        // The stored Center Stage path: animate the visible
                        // window along the recorded pan/zoom keyframes, so
                        // the preview plays the actual moving camera.
                        SwiftUI.TimelineView(.animation) { _ in
                            let t = player.currentTime().seconds - scene.startTime
                            if let crop = CenterStageService.interpolated(path.keyframes, at: t),
                               crop.w > 0, crop.h > 0 {
                                let displayWidth = size.width / crop.w
                                let displayHeight = size.height / crop.h
                                InlinePlayerLayerView(player: player)
                                    .frame(width: displayWidth, height: displayHeight)
                                    .offset(x: -crop.x * displayWidth,
                                            y: -crop.y * displayHeight)
                            } else {
                                InlinePlayerLayerView(player: player)
                            }
                        }
                    } else if scene.wide, let crop = scene.cropXFrac,
                              let aspect = sourceAspect {
                        // Pan the full-height video so the visible window
                        // sits at the suggested crop position — the same
                        // (iw - cropW) * fraction offset the renderers use.
                        let displayWidth = size.height * aspect
                        InlinePlayerLayerView(player: player)
                            .frame(width: displayWidth, height: size.height)
                            .offset(x: -max(0, displayWidth - size.width) * crop)
                    } else {
                        InlinePlayerLayerView(player: player)
                    }
                }
                if !clickPlays { glyphButton("stop.circle.fill") }
            } else if clickPlays {
                glyph("play.circle.fill")
            } else {
                glyphButton("play.circle.fill")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(TapGesture().onEnded { toggle() }, isEnabled: clickPlays)
        // The tap gesture is invisible to assistive tech — expose the same
        // toggle as a named, activatable element.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(player == nil ? "Play scene preview" : "Stop scene preview")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
        .onChange(of: pageVisible) { _, visible in if !visible { stop() } }
        .onDisappear { stop() }
    }

    private func toggle() {
        if player == nil { play() } else { stop() }
    }

    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .font(.title2)
            .foregroundStyle(.white.opacity(0.85))
            .shadow(radius: 3)
    }

    private func glyphButton(_ name: String) -> some View {
        Button(action: toggle) {
            glyph(name)
                .padding(8)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(player == nil ? "Play this scene here" : "Stop")
    }

    /// Source video aspect (width/height) for the crop pan.
    private var sourceAspect: Double? {
        guard let video = store.videos.first(where: { $0.id == scene.videoID }),
              video.width > 0, video.height > 0 else { return nil }
        return Double(video.width) / Double(video.height)
    }

    private func play() {
        playbackFetchTask = Task {
            guard scene.isPresent, await DrivePlayback.prepare(scene.videoURL) else { return }
            guard let asset = try? await DriveLocalAsset.make(scene.videoURL),
                  !Task.isCancelled, pageVisible else { return }
            let item = AVPlayerItem(asset: asset)
            item.forwardPlaybackEndTime = CMTime(seconds: scene.endTime, preferredTimescale: 600)
            let player = AVPlayer(playerItem: item)
            // Finishing the scene's range returns the card to its thumbnail.
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item, queue: .main) { _ in
                stop()
            }
            // Seeking before the item is ready gets dropped and the file would
            // play from 0:00 — wait for readiness, land on the start, then roll.
            let target = CMTime(seconds: scene.startTime, preferredTimescale: 600)
            self.player = player
            // Keep readiness polling in the cancellable playback task.
            for _ in 0..<100 where item.status != .readyToPlay {
                if Task.isCancelled || item.status == .failed { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, pageVisible else { return }
            await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            if !Task.isCancelled, pageVisible { player.play() }
        }
    }

    private func stop() {
        playbackFetchTask?.cancel()
        playbackFetchTask = nil
        player?.pause()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player = nil
    }
}

/// Small rounded tag chip.
struct TagChip: View {
    let tag: String

    /// Friendly labels for the tags the podcast pass writes.
    static let labels: [String: String] = ["reel-highlight": "Reel", "q&a": "Q&A", "chapter": "Chapter",
                                           "transcript-pick": "Pick"]

    static func label(_ tag: String) -> String { labels[tag] ?? tag }

    /// A chip that plays what it tags shows a play glyph before its name.
    var plays = false

    var body: some View {
        HStack(spacing: 3) {
            if plays {
                Image(systemName: "play.fill").font(.system(size: 7))
                    .foregroundStyle(tag == "reel-highlight" ? Color.white : Color.accentColor)
                    .accessibilityHidden(true)
            }
            Text(Self.label(tag))
        }
            .font(.caption2)
            .fontWeight(tag == "reel-highlight" ? .semibold : .regular)
            .foregroundStyle(tag == "reel-highlight" ? Color.white : .primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tag == "reel-highlight" ? Color.accentColor : Color.secondary.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: Theme.chipRadius))
    }
}

/// Single-line scene tag row: recognized people lead as small face avatars,
/// then as many whole tag chips as fit the width (never wrapped or
/// truncated), then a "+N" chip that reveals the complete tag list in a
/// popover.
struct SceneTagLine: View {
    @Environment(AppStore.self) private var store
    let tags: [String]

    @State private var showAll = false

    /// People the analyzer recognized in this scene, via their person: tags.
    private var people: [PersonRecord] {
        store.people.filter { tags.contains($0.tag) }
    }

    /// Chip row content — person: tags ride as avatars instead.
    private var chipTags: [String] {
        tags.filter { !$0.hasPrefix("person:") && $0 != "podcast-exchange" && $0 != "podcast:split" }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(people) { person in
                PersonFaceAvatar(person: person, size: 20)
                    .help(person.displayName)
            }
            // Candidates from "all chips" down to "just +N"; the first that
            // fits the remaining width wins.
            ViewThatFits(in: .horizontal) {
                ForEach(Array((0...chipTags.count).reversed()), id: \.self) { count in
                    chipRow(showing: count)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func chipRow(showing count: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(chipTags.prefix(count), id: \.self) { tag in
                TagChip(tag: tag)
                    .fixedSize()
            }
            if count < chipTags.count {
                Button {
                    showAll = true
                } label: {
                    Text("+\(chipTags.count - count)")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Show all \(chipTags.count) tags")
                .popover(isPresented: $showAll) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), alignment: .leading)],
                              alignment: .leading, spacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            TagChip(tag: tag)
                                .fixedSize()
                        }
                    }
                    .padding(12)
                    .frame(width: 300)
                }
            }
        }
        .fixedSize()
    }
}

nonisolated extension Double {
    var timecode: String {
        let total = Int(self.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Model picker

/// The one provider/model picker used everywhere an AI action can be
/// steered: options read "Provider — Model" with ★ recommended (catalog's
/// top pick, flagged even when not installed), ★ best available (best of
/// what IS installed when the top pick is missing), and "(not installed)"
/// suffixes. Selection tags are "provider|model"; "" means automatic
/// dispatch when `includeAutomatic` is on.
struct ModelPicker: View {
    let title: String
    /// AICatalog task key ("analysis", "wizard", …) driving the ★ flags.
    let task: String
    @Binding var selection: String
    var includeAutomatic = false
    var imageCapableOnly = false
    var availableProviders: Set<String>

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Self.options(for: task, available: availableProviders,
                                 includeAutomatic: includeAutomatic,
                                 imageCapableOnly: imageCapableOnly,
                                 keeping: selection), id: \.tag) { option in
                Text(option.label).tag(option.tag)
            }
        }
    }

    static func tag(provider: String, model: String) -> String {
        "\(provider)|\(model)"
    }

    /// "provider|model" → parts; ("", nil-nil) for automatic/custom tags.
    static func parse(_ tag: String) -> (provider: String?, model: String?) {
        let parts = tag.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { return (nil, nil) }
        return (String(parts[0]), String(parts[1]))
    }

    /// The catalog's true top pick for the task — flagged in the picker even
    /// when its provider isn't installed, so the ideal setup stays legible.
    static func topRecommendedTag(for task: String) -> String {
        let top = AICatalog.topRecommended(task: task)
        return tag(provider: top.provider, model: top.model)
    }

    /// First recommended chain entry whose CLI is installed — what automatic
    /// dispatch actually runs.
    static func bestAvailableTag(for task: String, available: Set<String>) -> String {
        for entry in AICatalog.recommendedChains[task] ?? []
        where available.contains(entry.provider) {
            return tag(provider: entry.provider, model: entry.model)
        }
        let key = AICatalog.taskDefaults[task] ?? "claude"
        return tag(provider: key, model: AICatalog.provider(key)?.defaultModel ?? "")
    }

    static func options(for task: String, available: Set<String>,
                        includeAutomatic: Bool, imageCapableOnly: Bool,
                        keeping current: String? = nil) -> [(tag: String, label: String)] {
        let top = topRecommendedTag(for: task)
        let bestAvailable = bestAvailableTag(for: task, available: available)
        var result: [(tag: String, label: String)] = []
        if includeAutomatic {
            result.append(("", "Automatic (best available)"))
        }
        for provider in AICatalog.providers {
            if imageCapableOnly && !provider.supportsImages { continue }
            let installed = available.contains(provider.key)
            for model in AICatalog.models(for: provider.key) {
                let optionTag = Self.tag(provider: provider.key, model: model)
                var label = "\(provider.label) — \(AICatalog.modelDisplayName(model))"
                if optionTag == top {
                    label += "  ★ recommended"
                } else if optionTag == bestAvailable, bestAvailable != top {
                    label += "  ★ best available"
                }
                if !installed { label += "  (not installed)" }
                result.append((optionTag, label))
            }
        }
        // Keep whatever is currently chosen selectable even if it's custom.
        if let current, !current.isEmpty, !result.contains(where: { $0.tag == current }) {
            let parsed = parse(current)
            result.append((current, [parsed.provider, parsed.model.map(AICatalog.modelDisplayName)]
                .compactMap(\.self).joined(separator: " — ")))
        }
        return result
    }

    /// Probe which provider CLIs are installed — seed pickers optimistically
    /// with every provider, then swap in the real set when this returns.
    static func probeAvailability(ai: AIService) async -> Set<String> {
        var available = Set<String>()
        for provider in AICatalog.providers {
            if await ai.isProviderAvailable(provider.key) {
                available.insert(provider.key)
            }
        }
        return available
    }
}

// MARK: - Shared badges

/// Entertainment-score chip — one color scale app-wide:
/// green ≥ 7.5, yellow ≥ 5, gray below.
struct ScoreBadge: View {
    let score: Double
    var compact = false

    static func color(for score: Double) -> Color {
        score >= 7.5 ? .green : score >= 5 ? .yellow : .gray
    }

    var body: some View {
        Text(String(format: "%.1f", score))
            .font(compact ? .badgeCompact : .badge)
            .padding(.horizontal, compact ? 4 : 5)
            .padding(.vertical, compact ? 1 : 2)
            .background(Self.color(for: score).opacity(0.85),
                        in: RoundedRectangle(cornerRadius: Theme.chipRadius))
            .foregroundStyle(score >= 5 ? .black : .white)
            // The colour is not the only cue: the band is spoken too.
            .accessibilityLabel("Score " + String(format: "%.1f", score) + ", " + Self.band(for: score))
    }

    static func band(for score: Double) -> String {
        score >= 7.5 ? "high" : score >= 5 ? "medium" : "low"
    }

    /// Tooltip naming the number, with the scene's story when there is one.
    static func help(_ score: Double, narrative: String? = nil) -> String {
        let title = "Entertainment score " + String(format: "%.1f", score) + " (" + band(for: score) + ")"
        return narrative.map { title + "\n" + $0 } ?? title
    }
}

/// Playback-speed marker ("0.5×") for slowed/sped clips — orange, matching
/// the ReviewSheet's slow-motion label.
struct SpeedBadge: View {
    let speed: Double
    var compact = false

    var body: some View {
        Text("\(speed.formatted(.number.precision(.fractionLength(0...2))))×")
            .font(compact ? .badgeCompact : .badge)
            .padding(.horizontal, compact ? 3 : 4)
            .padding(.vertical, 1)
            .background(.orange.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.chipRadius))
            .foregroundStyle(.white)
    }
}

extension View {
    /// Horizontal-resize cursor while hovering — the affordance for
    /// draggable trim handles and scrubbing strips.
    func resizeCursorOnHover() -> some View {
        onHover { inside in
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
    }
}

/// Fixed palette for person-marker boxes — one source of truth for every
/// view that draws them. Gray = ignored marker.
enum MarkerPalette {
    static let colors: [Color] = [.yellow, .green, .cyan, .orange,
                                  .pink, .purple, .red, .mint]

    static func color(at index: Int, ignored: Bool = false) -> Color {
        ignored ? .gray : colors[index % colors.count]
    }
}

/// Duration bubble overlaid on thumbnails — always bottom-trailing.
/// Sub-minute durations keep tenths ("3.4s"); longer ones read as m:ss.
/// `inset` is the gap to the thumbnail edge.
struct DurationBadge: View {
    let seconds: Double
    var inset: CGFloat = Theme.spaceXS

    var body: some View {
        MediaBadge(text: seconds < 60 ? String(format: "%.1fs", seconds) : seconds.timecode)
            .padding(inset)
    }
}

/// Timecode or duration text on a dark pill over media. One look for every
/// thumbnail overlay: badge font, chip radius, 65% black.
struct MediaBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.badge)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: Theme.chipRadius))
            .foregroundStyle(.white)
    }
}

/// Section label inside inspectors, sheets and cards: small uppercase
/// caption in secondary. One shape app-wide.
struct SectionLabel: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .lineLimit(1)
            .fixedSize()
    }
}

/// A text field for a comma-separated list. Edits a local draft so the
/// separator the user just typed survives; the parsed list is written to
/// `items` as it changes. (Binding the list's joined form directly to a
/// TextField snapped "en," back to "en" on every keystroke.)
struct CommaListField: View {
    let title: String
    @Binding var items: [String]
    var lowercased = false
    var prompt: Text? = nil

    @State private var draft = ""

    init(_ title: String, items: Binding<[String]>, lowercased: Bool = false, prompt: Text? = nil) {
        self.title = title
        self._items = items
        self.lowercased = lowercased
        self.prompt = prompt
    }

    private func parse(_ text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map { lowercased ? $0.lowercased() : $0 }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        TextField(title, text: $draft, prompt: prompt)
            .onAppear { draft = items.joined(separator: ", ") }
            .onChange(of: draft) { _, value in
                let parsed = parse(value)
                if parsed != items { items = parsed }
            }
            .onChange(of: items) { _, value in
                // External change (profile switch, reset): resync the draft
                // unless it already parses to the same list.
                if parse(draft) != value { draft = value.joined(separator: ", ") }
            }
    }
}
