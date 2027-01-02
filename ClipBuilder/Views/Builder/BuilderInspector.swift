import SwiftUI

/// Right-hand inspector: settings for the selected clip, sound block, or
/// text overlay (transitions, position, crop, mute, volume, captions, fonts).
struct BuilderInspector: View {
    @Environment(AppStore.self) private var store
    var onDrawing: (TimelineClip) -> Void
    var onRemoveDrawing: (TimelineClip) -> Void

    var body: some View {
        let model = store.builder
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DubInspector()
                SpeechPolishInspector()
                ReelSpeedInspector()
                if !model.reviewFlags.isEmpty {
                    ReviewFlagsInspector()
                }
                inspectorContent(model: model)
            }
                // With "Show scroll bars: Always" the scroller takes width;
                // content whose height follows its width (stills, wrapped
                // text) can then flip the scroller on and off forever. Keep
                // it always present so the width never changes.
                .background(PinnedVerticalScroller())
        }
    }

    @ViewBuilder
    private func inspectorContent(model: BuilderTimelineModel) -> some View {
        Group {
            switch model.selection {
            case .clip(let uid):
                if let clip = model.clip(uid) {
                    ClipInspector(clip: clip, onDrawing: onDrawing, onRemoveDrawing: onRemoveDrawing)
                } else {
                    placeholder
                }
            case .sound(let uid):
                if let index = model.soundIndex(uid) {
                    SoundInspector(item: model.document.soundTrack[index])
                } else {
                    placeholder
                }
            case .dubLine(let uid):
                if let block = model.dubLineBlock(uid) {
                    DubLineInspector(block: block)
                } else {
                    placeholder
                }
            case .text(let uid):
                if let item = model.textItem(uid) {
                    TextInspector(item: item)
                } else {
                    placeholder
                }
            case .image(let uid):
                if let item = model.imageItem(uid) {
                    ImageInspector(item: item)
                } else {
                    placeholder
                }
            case .overlay(let uid):
                if let item = model.overlayBlock(uid) {
                    OverlayBlockInspector(item: item)
                } else {
                    placeholder
                }
            case .crop(let uid):
                if let block = model.cropBlock(uid) {
                    CropBlockInspector(block: block)
                } else {
                    placeholder
                }
            case nil:
                placeholder
            }
        }
    }

    private var placeholder: some View {
        ContentUnavailableView {
            Label("Nothing Selected", systemImage: "slider.horizontal.3")
        } description: {
            Text("Select a clip, crop block, music block, or overlay to edit its settings.")
        }
        .frame(maxWidth: .infinity)
    }
}

/// Transition picker choices: hard cut, the action pack (recipe bridges +
/// flash cuts), then every xfade the engine supports.
private let transitionChoices = ["cut"] + RenderEngine.actionTransitions + RenderEngine.transitions

struct ClipInspector: View {
    @State private var cropDragAnchor: Double?
    @Environment(AppStore.self) private var store

    /// The same rows Express shows under Picture, bound to this clip's request.
    @ViewBuilder
    private func pictureRows(clip: TimelineClip, scene: SceneRecord?, model: BuilderTimelineModel) -> some View {
        let video = store.videos.first { $0.id == scene?.videoID }
            ?? store.videos.first { $0.path != nil && $0.path == clip.videoFile }
        let type: VideoType = video?.type ?? scene.map { scene in
            scene.tags.contains("fight") ? .fight : scene.tags.contains("training") ? .training
                : scene.tags.contains("podcast") ? .podcast : .other
        } ?? .other
        FramingRows(framing: Binding(
            get: { clip.framingRequest ?? Framing(subject: clip.centerStage ? .centerStage : .original) },
            set: { model.setFramingRequest(clip.uid, $0, type: type) }),
            type: type, videoIDs: video.map { [$0.id] } ?? [],
            canvasAspect: model.document.renderSettings.aspectRatio, allowsLayout: false)
        if clip.framingRequest != nil {
            InspectorRow("Picture") {
                Button("Use Analysis", systemImage: "arrow.uturn.backward") { model.clearFramingRequest(clip.uid) }
                    .controlSize(.small)
                    .help("Drop this picture request and frame the clip from the analysis again")
            }
        } else {
            Text("Change any row above to frame this clip like Express does. Until then the clip keeps the camera below.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
        }
    }
    let clip: TimelineClip
    var onDrawing: (TimelineClip) -> Void
    var onRemoveDrawing: (TimelineClip) -> Void


    /// Wide-clip framing controls (slot position, 9:16 crop, tracking
    /// reframe) only apply under a Full Screen block: under an area the
    /// renderer frames the clip into that area with its own camera and
    /// discards them.
    private var framesItself: Bool {
        store.builder.document.cropBlock(at: clip.startTime)?.layout.isFullScreen ?? true
    }

    var body: some View {
        let model = store.builder
        let scene = model.scene(for: clip)
        let area = model.area(forTrack: clip.track, at: clip.startTime)
        VStack(alignment: .leading, spacing: Theme.spaceL) {
            // Header
            HStack(spacing: Theme.spaceS) {
                if let url = model.sourceURL(for: clip) {
                    VideoThumbnail(url: url, time: clip.sourceStart ?? 0,
                                   cornerRadius: Theme.mediaRadius)
                        .frame(width: 34, height: 48)
                } else {
                    Image(systemName: "film")
                        .frame(width: 34, height: 48)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: Theme.spaceXS) {
                    Text(clip.hold == true ? "Freeze frame" : clip.bumper ? "Bumper · " + store.bumperDisplayName(for: clip)
                         : model.scene(for: clip)?.videoFilename ?? (clip.videoFile as NSString?)?.lastPathComponent ?? "Clip")
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(clip.startTime.timecode) · \(String(format: "%.1fs", clip.duration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if clip.bumper {
                InspectorSection("Bumper") {
                    InspectorRow("Behavior") {
                        Picker("Behavior", selection: Binding(
                            get: { clip.bumperMode },
                            set: { model.setBumperMode(clip.uid, mode: $0) })) {
                            ForEach(BumperMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .help("Whether the timeline waits for the bumper or keeps running underneath it")
                    }
                    Text(clip.bumperMode.summary + " Either way the bumper plays full screen and alone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if !model.document.bumperCoverage(of: clip).isEmpty {
                let hidden = model.document.bumperCoverage(of: clip).reduce(0) { $0 + $1.upperBound - $1.lowerBound }
                Label(String(format: "A bumper covers %.1f s of this clip; that stretch is not shown or heard.", hidden),
                      systemImage: "film.stack")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if clip.isCutaway {
                InspectorSection("B-roll") {
                    InspectorRow("Sound") {
                        Picker("Sound", selection: Binding(
                            get: { clip.cutawayAudio },
                            set: { model.setCutawayAudio(clip.uid, $0) })) {
                            ForEach(CutawayAudio.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .help("Muted keeps only the clip underneath; Mixed in adds this footage's own sound on top of it")
                    }
                    if clip.cutawayAudio == .mixed {
                        InspectorRow("Volume") {
                            Picker("Volume", selection: binding(\.volume)) {
                                ForEach(1...5, id: \.self) { level in
                                    Text("\(level)").tag(level)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                    }
                    InspectorRow("Area") {
                        Toggle("Cover all areas", isOn: Binding(
                            get: { clip.coverAllAreas },
                            set: { model.setCutawayCoverAll(clip.uid, $0) }))
                            .help("Fill the whole screen instead of this track's crop area")
                    }
                    InspectorRow("Dissolve in") {
                        CutawayFadeField(clip: clip, isIn: true)
                    }
                    InspectorRow("Dissolve out") {
                        CutawayFadeField(clip: clip, isIn: false)
                    }
                    Text("B-roll covers the picture and keeps its place in time. 0 seconds is a hard cut.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Trim against the raw video, right under the clip identity.
            if clip.hold == true {
                // Another picture of the same pause carries the drawing that sets its length.
                let drawnElsewhere = clip.pauseGroup.map {
                    TimelinePauseRules.owner(group: $0, in: model.document) != nil
                        && TimelinePauseRules.hasDrawing(group: $0, in: model.document)
                } ?? false
                InspectorSection("Freeze frame") {
                    InspectorRow("Duration") {
                        TextField("Seconds", value: Binding(
                            get: { clip.duration },
                            set: { model.trimClip(clip.uid, duration: $0, precision: clip.precision) }),
                            format: .number.precision(.fractionLength(2)))
                            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
                            .disabled(clip.telestration != nil || drawnElsewhere)
                            .help(clip.telestration != nil ? "Set by the drawing's timing"
                                  : drawnElsewhere ? "Set by the drawing on another picture of this pause"
                                  : "Screen time in seconds, up to 5 seconds")
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack { drawingButtons }
                        VStack(alignment: .leading) { drawingButtons }
                    }
                }
            } else {
                InspectorSection("Trim") {
                    ClipTrimEditor(clip: clip)
                }
            }

            if let group = clip.slowGroup,
               let strength = TimelineSlowRules.strength(group: group, in: model.document) {
                InspectorSection("Slow motion · \(strength.label)") {
                    Button("Remove", systemImage: "xmark") {
                        do { try model.removeImpactSlowMotion(clip.uid).get() }
                        catch {
                            ErrorLog.record("Remove Slow Motion", error.localizedDescription)
                            store.presentError("Could not remove slow motion", error)
                        }
                    }
                    .lineLimit(1).fixedSize().accessibilityLabel("Remove slow motion")
                }
            }

            if clip.flashIn != nil {
                InspectorSection("Flash") {
                    Button("Remove", systemImage: "xmark") { model.removeImpactFlash(clip.uid) }
                        .lineLimit(1).fixedSize().accessibilityLabel("Remove flash")
                }
            }

            // Accepted transcript cleanup cuts for the timeline's footage.
            if clip.hold != true, !clip.bumper, !clip.isCutaway {
                CleanupCutsInspectorSection()
            }

            // Framing — the decision that changes the picture most.
            if !clip.bumper {
                InspectorSection("Framing") {
                    // The Express picture controls, per clip. Clips in a crop
                    // area keep their window / tracking / keyframe rows.
                    if area == nil, !clip.isCutaway, !model.document.isOrphaned(clip) {
                        pictureRows(clip: clip, scene: scene, model: model)
                    }
                    if let area {
                        InspectorRow("Crop area") {
                            Text(area.name)
                                .help("Set by the cropping row: this track shows this area while the clip starts")
                        }
                        if clip.wide, !clip.isCutaway {
                            InspectorRow("Framing") {
                                let framing = Picker("Framing", selection: Binding(
                                    get: { clip.areaFraming },
                                    set: { model.setFraming(clip.uid, $0) })) {
                                    ForEach(TimelineClip.Framing.allCases, id: \.self) { Text($0.label).tag($0) }
                                }
                                .labelsHidden()
                                // Segments never compress: in a narrow pane the menu takes over.
                                ViewThatFits(in: .horizontal) {
                                    framing.pickerStyle(.segmented)
                                    framing.pickerStyle(.menu)
                                }
                                .help("Static: one window you place. Tracking: the camera follows the people in this area. Custom: keyframes you, a recipe or the Wizard set, adjustable at the playhead.")
                            }
                            switch clip.areaFraming {
                            case .fixed:
                                AreaWindowEditor(clip: clip, area: area)
                            case .tracking:
                                Text(clip.areaRegion != nil
                                     ? "The tracking camera follows the person inside this cell's feed of the recording."
                                     : "The tracking camera frames the people at this area's shape.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            case .custom:
                                CameraKeyframeEditor(clip: clip)
                            }
                        } else {
                            AreaWindowEditor(clip: clip, area: area)
                        }
                    } else if model.document.isOrphaned(clip) {
                        Label("No crop area on this track here — this stretch will not render. Move the clip or change the crop block.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                    } else if clip.wide, clip.framingRequest == nil {
                        InspectorRow("Position") {
                            Picker("Position", selection: Binding(
                                get: { clip.position ?? "layer" },
                                set: { value in
                                    model.updateClip(clip.uid) { $0.position = value == "layer" ? nil : value }
                                })) {
                                Text("Track default").tag("layer")
                                Text("Top").tag("top")
                                Text("Center").tag("center")
                                Text("Bottom").tag("bottom")
                            }
                            .labelsHidden()
                            .help("Where a wide clip sits when it is not cropped to 9:16")
                        }
                        // A whole-file clip has no scene: its file says whether
                        // the camera follows speakers or the action.
                        let podcast = scene?.tags.contains("podcast") == true
                            || (scene == nil && store.videos.first { $0.path == clip.videoFile }?.type?.usesPodcastPass == true)
                        InspectorRow("Framing") {
                            let framing = Picker("Framing", selection: Binding(
                                get: { clip.framing },
                                set: { model.setFraming(clip.uid, $0) })) {
                                ForEach(TimelineClip.Framing.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            // Segments never compress: in a narrow pane the menu takes over.
                            ViewThatFits(in: .horizontal) {
                                framing.pickerStyle(.segmented)
                                framing.pickerStyle(.menu)
                            }
                            .help("Static: one crop you place. Tracking: the analysis follows the action or the speaker. Custom: keyframes you or the Wizard set, adjustable at the playhead.")
                        }
                        switch clip.framing {
                        case .fixed:
                            InspectorRow("Crop") {
                                Toggle("Crop to 9:16", isOn: Binding(
                                    get: { clip.cropXFrac != nil },
                                    set: { value in model.updateClip(clip.uid) { $0.cropXFrac = value ? 0.5 : nil } }))
                            }
                            if let crop = clip.cropXFrac {
                                cropPreview(fraction: crop)
                                Text("Drag the frame, or click where it should sit.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        case .tracking:
                            Text(podcast
                                 ? "Cuts between speakers after the minimum hold time, from the podcast analysis."
                                 : scene == nil
                                 ? "Follows the action with the camera paths of this file's analyzed scenes."
                                 : "Follows the action with the tracking camera from the analysis.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Make Editable", systemImage: "slider.horizontal.below.rectangle") {
                                model.makeCameraPathEditable(clip.uid)
                            }
                            .controlSize(.small)
                            .help("Copy the tracked path onto this clip as keyframes you can adjust at any moment")
                        case .custom:
                            CameraKeyframeEditor(clip: clip)
                        }
                        if scene?.tags.contains("podcast:split") == true {
                            Button("Split Zoom Feeds", systemImage: "rectangle.split.2x1") {
                                let taggedPeople = (scene?.tags ?? []).compactMap { tag -> PersonRecord? in
                                    guard tag.hasPrefix("person:") else { return nil }
                                    return store.people.first { $0.key == String(tag.dropFirst("person:".count)) }
                                }
                                guard let video = store.videos.first(where: { $0.id == scene?.videoID }) else { return }
                                let aspect = Double(video.width) / Double(max(1, video.height))
                                Task {
                                    let roster = await store.videoPeople(for: video.id)
                                    let left = roster.first { person in
                                        person.portraitBox.map { $0.x + $0.w / 2 < 0.5 } == true
                                    }?.displayName ?? taggedPeople[safe: 0]?.displayName ?? "Left speaker"
                                    let right = roster.first { person in
                                        person.portraitBox.map { $0.x + $0.w / 2 >= 0.5 } == true
                                    }?.displayName ?? taggedPeople[safe: 1]?.displayName ?? "Right speaker"
                                    model.splitZoomFeeds(clip.uid, leftName: left, rightName: right,
                                                         sourceAspect: aspect)
                                }
                            }
                            .help("Pin each source half into the top and bottom of a 50/50 vertical reel")
                        }
                    } else if clip.framingRequest == nil {
                        Text("Full screen. Portrait clips fill the frame as they are.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Custom crop rectangles predate the cropping row and
                    // bypass it in the renderer; older timelines can still
                    // carry them, so they stay removable but cannot be added.
                    if let crops = clip.freeCrops, !crops.isEmpty {
                        Label("Custom crops (legacy) — these override the crop area.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                        ForEach(crops.indices, id: \.self) { index in
                            HStack {
                                Image(systemName: "crop")
                                    .foregroundStyle(.secondary)
                                Text("Crop \(index + 1)")
                                Spacer()
                                Button("Remove Crop", systemImage: "trash") { removeCrop(at: index) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                    .help("Remove Crop \(index + 1)")
                            }
                            .font(.caption)
                        }
                    }
                }

            }

            if !clip.bumper {
                InspectorSection("Effect") {
                    let inherited = model.document.trackSettings[safe: clip.track]?.effect
                    EffectControls(effect: binding(\.effect),
                                   inheritedLookName: EffectCatalog.preset(for: inherited?.preset ?? "none")?.name ?? "None")
                }
            }

            if !clip.bumper {
                InspectorSection("Fight") {
                    InspectorRow("Strikes") {
                        let model = store.builder
                        let uid = clip.uid
                        Toggle("Highlight strikes", isOn: Binding(
                            get: { model.clip(uid)?.strikeHighlights == true },
                            set: { on in model.updateClip(uid) { $0.strikeHighlights = on ? true : nil } }))
                            .lineLimit(1).fixedSize()
                            .help("Draw each scored strike in the video: the attacking limb in green, where it lands in red. Uses the highlights saved when the fight was scored.")
                    }
                    if !clip.isCutaway, clip.hold != true {
                        StrikeFreezeControls(clip: clip)
                            .id(clip.uid)
                        DrawOnPauseButton(clip: clip) { onDrawing(clip) }
                    }
                }
            }

            InspectorSection("Sound") {
                InspectorRow("Volume") {
                    let volume = Picker("Volume", selection: binding(\.volume)) {
                        ForEach(1...5, id: \.self) { level in
                            Text("\(level)").tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(clip.muted)
                    let muted = Toggle("Muted", isOn: binding(\.muted)).lineLimit(1).fixedSize()
                    // Side by side where the pane allows, stacked where it does not.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Theme.spaceS) { volume; muted }
                        VStack(alignment: .leading, spacing: Theme.spaceXS) { volume; muted }
                    }
                }
            }

            InspectorSection("Transitions") {
                InspectorRow("In") {
                    Picker("Transition in", selection: transitionBinding(\.transIn)) {
                        ForEach(transitionChoices, id: \.self) { name in
                            Text(TransitionCatalog.title(for: name)).tag(name)
                        }
                    }
                    .labelsHidden()
                    .help("Effects are previewed in Resources → Effects")
                }
                if TelestrationTransition.notice(document: model.document, scenes: model.scenes, clipID: clip.uid, entering: true) {
                    Text("Plays as a cut: a figure stays across this join")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                InspectorRow("Out") {
                    Picker("Transition out", selection: transitionBinding(\.transOut)) {
                        ForEach(transitionChoices, id: \.self) { name in
                            Text(TransitionCatalog.title(for: name)).tag(name)
                        }
                    }
                    .labelsHidden()
                }
                if TelestrationTransition.notice(document: model.document, scenes: model.scenes, clipID: clip.uid, entering: false) {
                    Text("Plays as a cut: a figure stays across this join")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if clip.hold != true {
                InspectorSection("Playback") {
                    InspectorRow("Speed") {
                        Picker("Speed", selection: Binding(
                            get: { clip.speed ?? 1 },
                            set: { value in
                                model.updateClip(clip.uid, repack: true) { updated in
                                    let span = updated.duration * (updated.speed ?? 1)
                                    updated.speed = value == 1 ? nil : value
                                    updated.duration = ((span / value) * 10).rounded() / 10
                                }
                            })) {
                            Text("0.5× slow").tag(0.5)
                            Text("0.75×").tag(0.75)
                            Text("1× normal").tag(1.0)
                            Text("1.5×").tag(1.5)
                            Text("2×").tag(2.0)
                        }
                        .labelsHidden()
                        .help("Change playback speed; timeline length adjusts to preserve the source span")
                    }
                    InspectorRow("Captions") {
                        Picker("Captions", selection: binding(\.captions)) {
                            ForEach(TimelineClip.captionChoices, id: \.self) { choice in
                                Text(choice.capitalized).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .help("Inherit uses the track's caption setting")
                        .disabled(clip.bumper)
                    }
                }
            }

            Divider()

            HStack {
                Button("Duplicate") { model.duplicateClip(clip.uid) }
                Spacer()
                Button("Delete", role: .destructive) { model.removeClip(clip.uid) }
            }
            .controlSize(.small)
        }
        .padding(Theme.spaceM)
    }

    private func removeCrop(at index: Int) {
        store.builder.updateClip(clip.uid) {
            guard var crops = $0.freeCrops, crops.indices.contains(index) else { return }
            crops.remove(at: index)
            $0.freeCrops = crops.isEmpty ? nil : crops
        }
    }

    /// The crop position after a drag: the window's start fraction at the
    /// drag's start plus the pointer travel as a share of the room the window
    /// has to move, clamped to the frame.
    nonisolated static func cropFraction(anchor: Double, translation: CGFloat,
                                         previewWidth: CGFloat, windowWidth: CGFloat) -> Double {
        let room = previewWidth - windowWidth
        guard room > 0 else { return 0.5 }
        return min(1, max(0, anchor + Double(translation / room)))
    }
    /// The crop position that centres the window on a click at `x`.
    nonisolated static func cropFraction(centeredAt x: CGFloat, previewWidth: CGFloat,
                                         windowWidth: CGFloat) -> Double {
        let room = previewWidth - windowWidth
        guard room > 0 else { return 0.5 }
        return min(1, max(0, Double((x - windowWidth / 2) / room)))
    }

    private func cropPreview(fraction: Double) -> some View {
        let model = store.builder
        let uid = clip.uid
        return Group {
            if let url = model.sourceURL(for: clip) {
                VideoThumbnail(url: url, time: clip.sourceStart ?? 0, cornerRadius: 4)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 150)
                    .frame(height: 150)
                    .overlay {
                        GeometryReader { geo in
                            let windowWidth = geo.size.height * 9 / 16
                            ZStack(alignment: .topLeading) {
                                // Click anywhere: the window jumps there.
                                Color.clear
                                    .contentShape(Rectangle())
                                    .onTapGesture { location in
                                        let value = Self.cropFraction(centeredAt: location.x,
                                                                      previewWidth: geo.size.width,
                                                                      windowWidth: windowWidth)
                                        model.updateClip(uid) { $0.cropXFrac = value }
                                    }
                                RoundedRectangle(cornerRadius: 2)
                                    .strokeBorder(Color.accentColor, lineWidth: 2)
                                    .background(Color.accentColor.opacity(0.001))
                                    .contentShape(Rectangle())
                                    .frame(width: windowWidth, height: geo.size.height)
                                    .offset(x: (geo.size.width - windowWidth) * fraction)
                                    .gesture(DragGesture(minimumDistance: 1)
                                        .onChanged { value in
                                            let anchor = cropDragAnchor ?? fraction
                                            cropDragAnchor = anchor
                                            let next = Self.cropFraction(anchor: anchor,
                                                                         translation: value.translation.width,
                                                                         previewWidth: geo.size.width,
                                                                         windowWidth: windowWidth)
                                            model.updateClip(uid) { $0.cropXFrac = next }
                                        }
                                        .onEnded { _ in cropDragAnchor = nil })
                                    .help("Drag to choose which part of the wide frame fills 9:16")
                                    .accessibilityLabel("Wide clip crop position")
                                    .accessibilityValue(String(format: "%.0f%%", fraction * 100))
                                    .accessibilityAdjustableAction { direction in
                                        let step = direction == .increment ? 0.05 : -0.05
                                        model.updateClip(uid) { $0.cropXFrac = min(1, max(0, fraction + step)) }
                                    }
                            }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private var drawingButtons: some View {
        Button { onDrawing(clip) } label: {
            Label(clip.telestration == nil ? "Add drawing" : "Edit drawing", systemImage: "pencil.tip")
                .lineLimit(1).fixedSize()
        }
        .disabled(store.builder.sourceURL(for: clip) == nil)
        .help(store.builder.sourceURL(for: clip) == nil ? "The clip's source file is unavailable." : "Draw on this held frame")
        if clip.telestration != nil {
            Button(role: .destructive) { onRemoveDrawing(clip) } label: {
                Text("Remove drawing").lineLimit(1).fixedSize()
            }
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<TimelineClip, T>) -> Binding<T> {
        let model = store.builder
        let uid = clip.uid
        let fallback = clip[keyPath: keyPath]
        return Binding(
            get: { model.clip(uid)?[keyPath: keyPath] ?? fallback },
            set: { value in model.updateClip(uid) { $0[keyPath: keyPath] = value } })
    }

    private func transitionBinding(_ keyPath: WritableKeyPath<TimelineClip, String?>) -> Binding<String> {
        let model = store.builder
        let uid = clip.uid
        return Binding(
            get: { model.clip(uid)?[keyPath: keyPath] ?? "cut" },
            set: { value in model.updateClip(uid) { $0[keyPath: keyPath] = value == "cut" ? nil : value } })
    }
}

struct SoundInspector: View {
    @Environment(AppStore.self) private var store
    let item: SoundItem

    var body: some View {
        let model = store.builder
        VStack(alignment: .leading, spacing: 12) {
            Label(item.name, systemImage: "music.note")
                .font(.headline)
                .lineLimit(1)
            Picker("Volume", selection: Binding(
                get: { item.volume },
                set: { value in model.updateSound(item.uid) { $0.volume = value } })) {
                ForEach(1...5, id: \.self) { level in
                    Text("\(level)").tag(level)
                }
            }
            .pickerStyle(.segmented)
            LabeledContent("Start") {
                Text(item.startTime.timecode).monospacedDigit()
            }
            Stepper(String(format: "Duration: %.1fs", item.duration),
                    value: Binding(
                        get: { item.duration },
                        set: { value in model.updateSound(item.uid) { $0.duration = value } }),
                    in: 0.5...600, step: 0.5)
            Divider()
            Button("Delete", role: .destructive) { model.removeSound(item.uid) }
                .controlSize(.small)
        }
        .padding(12)
    }
}

struct ImageInspector: View {
    @Environment(AppStore.self) private var store
    let item: ImageOverlayItem

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Image Overlay")
                .font(.headline)

            ImageOverlayControls(item: itemBinding, name: item.displayName)

            if let track = item.track {
                Button("Stop Following", systemImage: "stop.circle") {
                    store.stopTrackingImageOverlay(item.uid, builder: store.builder)
                }
                .lineLimit(1).fixedSize()
                Text("Tracked, \(track.count) keys").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Follow Face", systemImage: "sparkles.rectangle.stack") {
                    store.trackImageOverlay(item.uid, builder: store.builder)
                }
                .lineLimit(1).fixedSize()
                .disabled(store.jobs.active.contains { $0.kind == .trackImage && $0.subjectID == item.uid.uuidString })
            }

            Picker("Enter", selection: itemBinding.transIn) {
                ForEach(TextOverlayItem.transitionChoices, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            Picker("Exit", selection: itemBinding.transOut) {
                ForEach(TextOverlayItem.transitionChoices, id: \.self) { name in
                    Text(name).tag(name)
                }
            }

            LabeledContent("Timing") {
                Text("\(item.startTime.timecode)–\(item.endTime.timecode)").monospacedDigit()
            }

            Divider()
            Button("Delete", role: .destructive) { store.builder.removeImage(item.uid) }
                .controlSize(.small)
        }
        .padding(12)
    }

    /// Edits route through updateImage so undo registration and time clamping
    /// stay in one place.
    private var itemBinding: Binding<ImageOverlayItem> {
        let model = store.builder
        let uid = item.uid
        let fallback = item
        return Binding(
            get: { model.imageItem(uid) ?? fallback },
            set: { value in model.updateImage(uid) { $0 = value } })
    }
}

struct TextInspector: View {
    @Environment(AppStore.self) private var store
    let item: TextOverlayItem

    @State private var savingTemplate = false
    @State private var templateName = ""
    @State private var saveError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Text Overlay")
                .font(.headline)

            if item.stat != nil { StrikeStatsInspector(item: item) }
            TextOverlayForm(item: itemBinding)

            Picker("Enter", selection: itemBinding.transIn) {
                ForEach(TextOverlayItem.transitionChoices, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            Picker("Exit", selection: itemBinding.transOut) {
                ForEach(TextOverlayItem.transitionChoices, id: \.self) { name in
                    Text(name).tag(name)
                }
            }

            LabeledContent("Timing") {
                Text("\(item.startTime.timecode)–\(item.endTime.timecode)").monospacedDigit()
            }

            Divider()
            HStack {
                Button("Save as Template…", action: promptForTemplateName)
                    .controlSize(.small)
                    .help("Save this overlay's look to the Overlays library for reuse in the Builder and AI Wizard")
                Spacer()
                Button("Delete", role: .destructive) { store.builder.removeText(item.uid) }
                    .controlSize(.small)
            }
        }
        .padding(12)
        .alert("Save as Template", isPresented: $savingTemplate) {
            TextField("Template name", text: $templateName)
            Button("Save", action: saveTemplate)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Templates appear in the Overlays section and in the AI Wizard's style palette.")
        }
        .alert("Error", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    /// Edits route through updateText so undo registration and time clamping
    /// stay in one place.
    private var itemBinding: Binding<TextOverlayItem> {
        let model = store.builder
        let uid = item.uid
        let fallback = item
        return Binding(
            get: { model.textItem(uid) ?? fallback },
            set: { value in model.updateText(uid) { $0 = value } })
    }

    private func promptForTemplateName() {
        let firstLine = item.text.components(separatedBy: .newlines).first ?? ""
        templateName = OverlayTemplateStore.uniqueName(base: firstLine.isEmpty ? "Template" : firstLine)
        savingTemplate = true
    }

    private func saveTemplate() {
        let name = OverlayTemplateStore.uniqueName(base: templateName)
        // Template timing is relative to the composition start, and a text
        // saved from the Builder is the headline the AI Wizard may rewrite.
        var text = item
        text.startTime = 0
        text.endTime = max(0.5, item.duration)
        text.isDynamic = true
        do {
            try OverlayTemplateStore.save(OverlayTemplate(name: name,
                                                          composition: OverlayComposition(texts: [text])))
        } catch {
            saveError = error.logged()
        }
    }
}

/// A placed overlay-template block: timing controls plus a summary of the
/// snapshot it renders. The design itself is edited in the Overlays section
/// (and re-added, since placed blocks are snapshots).
struct OverlayBlockInspector: View {
    @Environment(AppStore.self) private var store
    let item: OverlayBlockItem

    var body: some View {
        let model = store.builder
        VStack(alignment: .leading, spacing: 12) {
            Label(item.name, systemImage: "square.on.square")
                .font(.headline)
                .lineLimit(1)

            Text("\(item.composition.texts.count) text(s) · \(item.composition.images.count) image(s)")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            LabeledContent("Start") {
                Text(item.startTime.timecode).monospacedDigit()
            }
            Stepper(value: Binding(
                get: { item.duration },
                set: { value in model.updateOverlayBlock(item.uid) { $0.duration = max(0.5, value) } }),
                in: 0.5...600, step: 0.5) {
                LabeledContent("Duration") {
                    Text(String(format: "%.1fs", item.duration)).monospacedDigit()
                }
            }

            Divider()

            Text("This block is a snapshot of the template as it was when added. Edit the design in the Overlays section and re-add it to pick up changes.")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Button("Delete Overlay", role: .destructive) {
                model.removeOverlayBlock(item.uid)
            }
        }
        .padding(12)
    }
}

/// Settings for one block of the cropping row: its Screen Crop layout,
/// timing, and the track ↔ area mapping.
struct CropBlockInspector: View {
    @Environment(AppStore.self) private var store
    let block: CropBlockItem

    var body: some View {
        let model = store.builder
        let areas = block.layout.orderedAreas
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text("Crop Block")
                .font(.headline)

            Picker("Layout", selection: Binding(
                get: { block.layout },
                set: { model.setCropLayout($0, for: block.uid) })) {
                ForEach(BuilderTimelineModel.availableCropLayouts(including: block.layout), id: \.self) { layout in
                    Text(layout.displayName).tag(layout)
                }
                if block.layout.isMissing {
                    Text("\(block.layout.name) (missing)").tag(block.layout)
                }
            }
            .help("Layouts come from Resources > Screen Layouts")

            LabeledContent("From", value: block.startTime.timecode)
            LabeledContent("To", value: block.endTime.timecode)
            Stepper("Length: \(String(format: "%.1fs", block.duration))",
                    value: Binding(
                        get: { block.duration },
                        set: { model.resizeCropBlock(block.uid, duration: $0) }),
                    in: 0.5...600, step: 0.5)
                .help("Growing eats into the following blocks; shrinking leaves Full Screen behind")

            if block.layout.isFullScreen {
                Text("One area covering the whole frame. Track I fills the screen; other tracks have no area here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if block.layout.isMissing {
                Label("This layout no longer exists in Resources. It renders full screen until you pick another.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
            } else {
                VStack(alignment: .leading, spacing: Theme.spaceXS) {
                    Text("Tracks")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(Array(areas.enumerated()), id: \.offset) { index, area in
                        let clips = model.clips(inTrack: index, within: block)
                        HStack(alignment: .top, spacing: Theme.spaceS) {
                            CropLayoutDiagram(areas: areas, highlightedIndex: index)
                                .frame(width: 18, height: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: Theme.spaceXS) {
                                    Text("Track \(index + 1)")
                                        .font(.caption.weight(.semibold))
                                    Text(area.name)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                // The videos that fill this area during the block.
                                if clips.isEmpty {
                                    Text("No clip here — drop one on Track \(index + 1)")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                } else {
                                    ForEach(clips) { clip in
                                        HStack(spacing: Theme.spaceXS) {
                                            if let url = model.sourceURL(for: clip) {
                                                VideoThumbnail(url: url, time: clip.sourceStart ?? 0,
                                                               cornerRadius: 3)
                                                    .frame(width: 28, height: 16)
                                            }
                                            Text(model.scene(for: clip)?.videoFilename
                                                 ?? clip.videoFile.map { ($0 as NSString).lastPathComponent }
                                                 ?? "Clip")
                                                .font(.caption2)
                                                .lineLimit(1)
                                            Text(clip.startTime.timecode)
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            model.selection = .clip(clip.uid)
                                            model.focusedTrack = clip.track
                                            model.playhead = BuilderTimelineModel.snap(
                                                max(clip.startTime, block.startTime))
                                        }
                                        .help("Select this clip and preview it")
                                    }
                                }
                            }
                            Spacer()
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .onTapGesture { model.focusTrack(index) }
                        .background(model.highlightedTrack == index ? Color.green.opacity(0.15) : .clear,
                                    in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }

            SplitCropBlockButton(block: block)
            Button("Delete Crop Block", role: .destructive) { model.removeCropBlock(block.uid) }
                .controlSize(.small)
                .disabled(block.layout.isFullScreen)
        }
        .padding(Theme.spaceM)
    }
}

// The three views below read the playhead on their own, like
// `SplitClipButton`: playback moves it 30 times a second, and read in the
// inspector itself it would redraw every row each time.

private struct DrawOnPauseButton: View {
    @Environment(AppStore.self) private var store
    let clip: TimelineClip
    let action: () -> Void

    private var unavailableReason: String? {
        let model = store.builder
        guard model.sourceURL(for: clip) != nil else { return "The clip's source file is unavailable." }
        return TelestrationHoldRules.insertionReason(in: model.drawingSource(clip), at: model.playhead)
    }

    var body: some View {
        let reason = unavailableReason
        Button(action: action) {
            Label("Draw on pause", systemImage: "pencil.tip")
                .lineLimit(1).fixedSize()
        }
        .disabled(reason != nil)
        .help(reason ?? "Pause at the playhead and draw on the held frame. Save inserts the pause; Cancel leaves the clip unchanged.")
    }
}

private struct SplitCropBlockButton: View {
    @Environment(AppStore.self) private var store
    let block: CropBlockItem

    var body: some View {
        let model = store.builder
        Button("Split at Playhead") { model.splitCropBlock() }
            .controlSize(.small)
            .disabled(!(model.playhead > block.startTime + 0.499 && model.playhead < block.endTime - 0.499))
    }
}

/// The clip's frame under the area shape: the one at the playhead while it
/// is inside the clip, else its first.
private struct AreaWindowStill: View {
    @Environment(AppStore.self) private var store
    let clip: TimelineClip
    let url: URL

    var body: some View {
        let model = store.builder
        let time = model.playhead >= clip.startTime && model.playhead < clip.startTime + clip.duration
            ? model.sourceTime(for: clip, atTimeline: model.playhead) : (clip.sourceStart ?? 0)
        VideoThumbnail(url: url, time: time, cornerRadius: 4)
    }
}

/// The part of the source that fills the clip's crop area: a still of the
/// clip with the area's shape drawn over it at the area's aspect ratio.
/// Drag the shape to choose what the area shows; drag a corner to resize it
/// (the aspect is locked to the area). Until the shape is moved, the
/// tracking camera frames the area automatically.
struct AreaWindowEditor: View {
    @Environment(AppStore.self) private var store
    let clip: TimelineClip
    let area: ScreenCropArea

    private enum Corner: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }
    @State private var drag: (corner: Corner?, start: FreeCropRect)?

    private static let minWidth = 0.1
    static let stillHeight: CGFloat = 170

    /// Source frame size in pixels (falls back to 16:9).
    private var sourceSize: CGSize {
        let model = store.builder
        let video = model.scene(for: clip).flatMap { scene in store.videos.first { $0.id == scene.videoID } }
            ?? store.videos.first { $0.path == clip.videoFile }
        guard let video, video.width > 0, video.height > 0 else { return CGSize(width: 16, height: 9) }
        return CGSize(width: video.width, height: video.height)
    }

    private var window: FreeCropRect {
        clip.areaWindow ?? AreaFramer.defaultWindow(for: area, sourceSize: sourceSize)
    }

    var body: some View {
        let model = store.builder
        let size = sourceSize
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            if let url = model.sourceURL(for: clip) {
                GeometryReader { geo in
                    let fitted = geo.size
                    ZStack(alignment: .topLeading) {
                        AreaWindowStill(clip: clip, url: url)
                            .frame(width: fitted.width, height: fitted.height)
                        // Dim everything the area will not show: the frame
                        // minus the window shape, filled even-odd.
                        Path { path in
                            path.addRect(CGRect(origin: .zero, size: fitted))
                            path.addPath(windowShape(fitted: fitted)
                                .path(in: CGRect(origin: .zero, size: fitted)))
                        }
                        .fill(.black.opacity(0.45), style: FillStyle(eoFill: true))
                        .frame(width: fitted.width, height: fitted.height)
                        .allowsHitTesting(false)
                        windowOverlay(fitted: fitted)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                }
                .aspectRatio(size.width / max(1, size.height), contentMode: .fit)
                // A fixed-height box: the still's height must not follow the
                // pane width, or the scroller toggling would re-layout it.
                .frame(maxWidth: .infinity, maxHeight: Self.stillHeight)
                .frame(height: Self.stillHeight)
            }
            HStack {
                Text(clip.areaWindow == nil
                     ? "Tracking camera. Drag the shape to place the area by hand."
                     : "Hand-placed: this part of the video fills the \"\(area.name)\" area.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if clip.areaWindow != nil {
                    Button("Use Tracking Camera") {
                        model.updateClip(clip.uid) { $0.areaWindow = nil }
                    }
                    .controlSize(.small)
                    .help("Let the tracking camera frame the area again")
                }
            }
        }
    }

    /// The area's polygon, normalized to its bounding box and fitted into
    /// the window rect — the shape the area really cuts out.
    private func windowShape(fitted: CGSize) -> ScreenCropPolygon {
        let box = area.bounds
        let rect = windowRect(fitted: fitted)
        let points = area.points.map { point in
            ScreenCropPoint(x: (rect.minX + (point.x - box.x) / max(0.001, box.w) * rect.width) / fitted.width,
                            y: (rect.minY + (point.y - box.y) / max(0.001, box.h) * rect.height) / fitted.height)
        }
        return ScreenCropPolygon(points: points)
    }

    private func windowRect(fitted: CGSize) -> CGRect {
        let w = window
        return CGRect(x: w.xFrac * fitted.width, y: w.yFrac * fitted.height,
                      width: w.wFrac * fitted.width, height: w.hFrac * fitted.height)
    }

    @ViewBuilder
    private func windowOverlay(fitted: CGSize) -> some View {
        let rect = windowRect(fitted: fitted)
        let placed = clip.areaWindow != nil
        windowShape(fitted: fitted)
            .stroke(placed ? Color.accentColor : Color.white.opacity(0.85),
                    style: StrokeStyle(lineWidth: 2, dash: placed ? [] : [5, 3]))
            .frame(width: fitted.width, height: fitted.height)
            .allowsHitTesting(false)
        Rectangle()
            .fill(Color.clear)
            .contentShape(Rectangle())
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .gesture(dragGesture(corner: nil, fitted: fitted))
            .help("Drag to choose what the area shows")
        ForEach(Corner.allCases, id: \.self) { corner in
            Circle()
                .fill(placed ? Color.accentColor : Color.white)
                .frame(width: 11, height: 11)
                .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                .position(handlePosition(corner, rect: rect))
                .gesture(dragGesture(corner: corner, fitted: fitted))
                .help("Drag to resize (keeps the area's proportions)")
        }
    }

    private func handlePosition(_ corner: Corner, rect: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }

    private func dragGesture(corner: Corner?, fitted: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if drag == nil || drag?.corner != corner {
                    drag = (corner, window)
                }
                guard let drag else { return }
                let updated = Self.transformed(drag.start, corner: corner,
                                               dx: value.translation.width / fitted.width,
                                               dy: value.translation.height / fitted.height,
                                               heightPerWidth: drag.start.hFrac / max(0.001, drag.start.wFrac))
                store.builder.updateClip(clip.uid) { $0.areaWindow = updated }
            }
            .onEnded { _ in drag = nil }
    }

    /// Move (corner == nil) or corner-resize keeping the aspect ratio
    /// (`heightPerWidth` in fraction space), clamped inside the frame.
    private static func transformed(_ start: FreeCropRect, corner: Corner?,
                                    dx: Double, dy: Double, heightPerWidth: Double) -> FreeCropRect {
        func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double { min(max(value, low), high) }
        if corner == nil {
            var rect = start
            rect.xFrac = clamp(start.xFrac + dx, 0, 1 - start.wFrac)
            rect.yFrac = clamp(start.yFrac + dy, 0, 1 - start.hFrac)
            return rect
        }
        // The dragged corner moves; the opposite corner stays put. Width
        // follows the pointer, height follows width.
        let right = start.xFrac + start.wFrac
        let bottom = start.yFrac + start.hFrac
        let growsRight = corner == .topRight || corner == .bottomRight
        let growsDown = corner == .bottomLeft || corner == .bottomRight
        let widthDelta = growsRight ? dx : -dx
        // Let a mostly vertical drag resize too.
        let heightDelta = growsDown ? dy : -dy
        let delta = abs(widthDelta) >= abs(heightDelta / heightPerWidth) ? widthDelta : heightDelta / heightPerWidth
        var width = max(minWidth, start.wFrac + delta)
        // Keep the anchored edges inside the frame.
        let maxWidthX = growsRight ? 1 - start.xFrac : right
        let maxWidthY = (growsDown ? 1 - start.yFrac : bottom) / heightPerWidth
        width = min(width, maxWidthX, maxWidthY)
        let height = width * heightPerWidth
        return FreeCropRect(xFrac: growsRight ? start.xFrac : right - width,
                            yFrac: growsDown ? start.yFrac : bottom - height,
                            wFrac: width, hFrac: height)
    }
}

/// A flat inspector section: a small uppercase title over its controls.
/// No disclosure — everything is visible, in order of importance.
/// Seconds of dissolve on a cutaway, committed as they change (0 = a cut).
private struct CutawayFadeField: View {
    @Environment(AppStore.self) private var store
    let clip: TimelineClip
    let isIn: Bool

    var body: some View {
        TextField("Seconds", value: Binding(
            get: { isIn ? clip.fadeIn : clip.fadeOut },
            set: { seconds in
                store.builder.updateClip(clip.uid) { edited in
                    if isIn { edited.fadeIn = max(0, seconds) } else { edited.fadeOut = max(0, seconds) }
                }
            }), format: .number.precision(.fractionLength(1)))
            .textFieldStyle(.roundedBorder)
            .frame(width: 70)
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceS) {
            SectionLabel(title)
            content
        }
    }
}

/// One labeled control row with labels right-aligned in a shared column so
/// the controls line up down the inspector.
struct InspectorRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    static var labelWidth: CGFloat { 72 }

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.spaceS) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: Self.labelWidth, alignment: .trailing)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Finds the enclosing NSScrollView and keeps its vertical scroller from
/// auto-hiding. Harmless with overlay scrollers; with legacy ("Always")
/// scrollers it stops the show/hide layout feedback loop.
private struct PinnedVerticalScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { pin(from: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { pin(from: nsView) }
    }

    private func pin(from view: NSView) {
        var current = view.superview
        while let candidate = current {
            if let scrollView = candidate as? NSScrollView {
                if scrollView.autohidesScrollers || !scrollView.hasVerticalScroller {
                    scrollView.hasVerticalScroller = true
                    scrollView.autohidesScrollers = false
                }
                return
            }
            current = candidate.superview
        }
    }
}

/// A full-width row avoids squeezing the action beside an inspector label.
private struct StrikeFreezeControls: View {
    @Environment(AppStore.self) private var store
    let clip: TimelineClip
    @State private var contacts: [Double]?
    @State private var loadFailed = false
    @State private var isFreezing = false
    @State private var slowStrength: StrikeImpactRules.Strength = .medium

    private var loadKey: [String] {
        [clip.uid.uuidString, String(store.profileGeneration), String(describing: store.activeProjectID),
         String(describing: store.openTimelineID), String(describing: ObjectIdentifier(store.builder)),
         String(describing: clip.sceneID), clip.videoFile ?? "", String(describing: clip.sourceStart),
         String(clip.sourceSpan), String(clip.hold == true), String(describing: clip.strikeImpactsFrozen),
         store.builder.sourceURL(for: clip)?.path ?? "", String(describing: store.builder.scene(for: clip)?.videoID),
         String(describing: store.builder.scene(for: clip)?.startTime),
         String(store.strikeHighlightRevision)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceXS) {
            ViewThatFits(in: .horizontal) {
                HStack { freezeButton; slowControls; flashButton }
                VStack(alignment: .leading) { freezeButton; slowControls; flashButton }
            }
            if contacts?.isEmpty == true {
                Text("Mark strikes in Sources first")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
            } else if loadFailed {
                Text("Could not read saved strikes")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
            }
        }
        .task(id: loadKey) { await loadContacts() }
    }

    private var freezeButton: some View {
        Button {
            isFreezing = true
            Task {
                defer { isFreezing = false }
                await store.freezeOnImpacts(clip)
            }
        } label: {
            Label("Freeze on impacts", systemImage: "snowflake")
                .lineLimit(1).fixedSize()
        }
        .disabled(contacts?.isEmpty != false || isFreezing)
        .help("Split at saved impacts and insert a short, silent freeze frame. Undo restores the original clip.")
    }

    private var slowControls: some View {
        HStack {
            Button {
                isFreezing = true
                Task {
                    defer { isFreezing = false }
                    await store.slowIntoImpacts(clip, strength: slowStrength)
                }
            } label: {
                Label("Slow into impacts", systemImage: "tortoise.fill").lineLimit(1).fixedSize()
            }
            .disabled(contacts?.isEmpty != false || isFreezing)
            .help("Slow every picture into saved impacts. Music keeps playing at normal speed.")
            Picker("Strength", selection: $slowStrength) {
                ForEach(StrikeImpactRules.Strength.allCases, id: \.self) { strength in
                    Text(strength.label).tag(strength)
                }
            }
            .labelsHidden().pickerStyle(.menu).lineLimit(1).fixedSize()
            .accessibilityLabel("Slow motion strength")
        }
    }

    private var flashButton: some View {
        Button {
            isFreezing = true
            Task {
                defer { isFreezing = false }
                await store.flashOnImpacts(clip)
            }
        } label: {
            Label("Flash on impacts", systemImage: "bolt.fill").lineLimit(1).fixedSize()
        }
        .disabled(contacts?.isEmpty != false || isFreezing)
        .help("Add a short white flash at saved impacts. Undo restores the original clip.")
    }

    private func loadContacts() async {
        let requested = loadKey
        contacts = nil
        loadFailed = false
        do {
            let loaded = try await store.savedStrikeContacts(for: clip)
            guard !Task.isCancelled, requested == loadKey, let loaded else { return }
            contacts = loaded
        } catch {
            guard !Task.isCancelled, requested == loadKey else { return }
            loadFailed = true
            ErrorLog.record("Read saved strikes", error.localizedDescription)
        }
    }
}
