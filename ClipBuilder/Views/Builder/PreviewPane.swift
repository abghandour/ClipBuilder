import AVFoundation
import AVKit
import SwiftUI

/// Poster-frame preview of the composited 9:16 output at the playhead: each
/// active clip's frame is laid out with the same rules as the FFmpeg
/// compositor (full frame, 9:16 crop window, or a 1080x640 wide slot), in
/// layer + stack order, with active text overlays drawn on top. Scrub the
/// ruler to move the playhead. This is a layout-accurate approximation;
/// the render is the source of truth.
struct PreviewPane: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let model = store.builder
        // Membership uses the exact playhead so a short bumper cannot be
        // skipped by thumbnail sampling. Frames still reuse the 0.5s grid.
        // While a player covers the still (a rendered slice or the live
        // preview), the still holds the frame it started from: not reading the 30 Hz playhead keeps this
        // whole tree from rebuilding (and re-requesting thumbnails) per tick.
        let time = store.builderPreview?.window.lowerBound ?? model.livePreview.heldTime ?? model.playhead
        let bumper = model.document.videoTrack.filter {
            $0.bumper && $0.startTime <= time && time < $0.startTime + $0.duration
        }.sorted { ($0.startTime, $0.track) < ($1.startTime, $1.track) }.last
        // The cropping row decides each track's area at this instant; a
        // track without one shows nothing, exactly like the render.
        let layout = model.document.cropBlock(at: time)?.layout
        let active = Self.drawOrder(model.document.videoTrack, at: time, areaCount: layout?.areaCount)

        GeometryReader { geo in
            let frame = fittedFrame(in: geo.size)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(.black)
                if let bumper {
                    if let url = model.sourceURL(for: bumper), FileManager.default.fileExists(atPath: url.path) {
                        VideoThumbnail(url: url, time: model.sourceTime(for: bumper, atTimeline: sampledTime(for: bumper, at: time)),
                                       cornerRadius: 0, contentMode: .fit)
                            .frame(width: frame.width, height: frame.height)
                    } else {
                        Label("Bumper missing", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                            .frame(width: frame.width, height: frame.height)
                    }
                } else {
                    ForEach(active) { clip in
                        // A cover-all cutaway fills the canvas unmasked,
                        // like the render; everything else keeps its area.
                        clipLayer(clip: clip, time: time, frame: frame, model: model,
                                  area: Self.coversAll(clip) ? nil : layout?.area(forTrack: clip.track))
                    }
                    // Overlay-block items count too: the still shows what the
                    // render burns in at this instant.
                    // Items expanded from a block exist only in this copy, so
                    // they draw but don't take drags: edits go through the
                    // block (Overlay Templates), not ids the model lacks.
                    let overlays = model.document.expandingOverlayBlocks()
                    let editableImages = Set(model.document.imageOverlays.map(\.uid))
                    let editableTexts = Set(model.document.textOverlays.map(\.uid))
                    ForEach(overlays.imageOverlays.filter {
                        $0.startTime <= time && time < $0.endTime
                    }) { overlay in
                        ImageOverlayLayer(overlay: overlay, time: time, frame: frame,
                                          editable: editableImages.contains(overlay.uid))
                    }
                    let boundText = overlays.textOverlays.flatMap {
                        StrikeStatSourceBinding.mapped($0, clips: overlays.videoTrack, scenes: store.scenes, videos: store.videos)
                    } + TelestrationCaptions.overlays(in: overlays) // Shown, not dragged: the text belongs to the drawing.
                    ForEach(Array(boundText.filter {
                        $0.startTime <= time && time < $0.endTime
                    }.enumerated()), id: \.offset) { _, overlay in
                        TextOverlayLayer(overlay: overlay, frame: frame,
                                         editable: editableTexts.contains(overlay.uid))
                    }
                    if case .clip(let uid) = model.selection,
                       let selected = active.first(where: { $0.uid == uid }),
                       selected.freeCrops?.isEmpty == false {
                        CropEditorLayer(clip: selected, time: time, frame: frame)
                    }
                    // A selected crop block outlines its areas over the still —
                    // the focused track's area in green — so the layout reads
                    // even where a track has no clip yet.
                    if case .crop(let uid) = model.selection,
                       let block = model.cropBlock(uid),
                       block.startTime <= time + 0.001, time < block.endTime + 0.001,
                       let layout {
                        ForEach(Array(layout.orderedAreas.enumerated()), id: \.offset) { index, area in
                            ScreenCropPolygon(points: area.points)
                                .stroke(index == model.highlightedTrack ? Color.green : Color.white.opacity(0.7),
                                        lineWidth: index == model.highlightedTrack ? 2 : 1)
                                .frame(width: frame.width, height: frame.height)
                                .allowsHitTesting(false)
                        }
                    }
                    if active.isEmpty {
                        Image(systemName: "film")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .frame(width: frame.width, height: frame.height)
                    }
                }
            }
            .frame(width: frame.width, height: frame.height)
            .overlay {
                // A rendered slice of the final video plays over the still and
                // drives the playhead while it runs.
                if let preview = store.builderPreview {
                    InPlacePreviewPlayer(preview: preview)
                        .frame(width: frame.width, height: frame.height)
                } else if let player = model.livePreview.player {
                    MonitorPlayerView(player: player)
                        .frame(width: frame.width, height: frame.height)
                }
            }
            .overlay {
                // The chosen platform's buttons and description, over still and playback alike.
                PlatformChromeLayer(size: frame, safeAreaSettings: model.document.renderSettings.platformSafeArea)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(store.builder.document.renderSettings.aspectRatio, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            if model.document.hasAnyEffect {
                LooksPreviewBadge()
                    .padding(Theme.spaceS)
            }
        }
        .overlay(alignment: .topTrailing) {
            PlatformChromePicker()
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(Theme.spaceS)
        }
    }

    /// Fraction of the frame the chrome-avoiding drag keeps overlays inside.
    static func safeArea(for document: TimelineDocument) -> PlatformSafeArea? {
        PlatformSafeArea.resolve(document.renderSettings)
    }

    /// A cutaway set to cover every area: drawn over the whole canvas with
    /// no area mask, on any track (the render's `fillCanvas`).
    nonisolated static func coversAll(_ clip: TimelineClip) -> Bool {
        clip.isCutaway && clip.coverAllAreas
    }

    /// Draw layer, matching `MultitrackRenderer.placementLayer`: a track's
    /// main clips, then that track's cutaways, then cover-all cutaways above
    /// every track.
    nonisolated static func drawLayer(_ clip: TimelineClip) -> Int {
        if coversAll(clip) { return TimelineDocument.maxTracks * 2 + 1 }
        return clip.track * 2 + (clip.isCutaway ? 1 : 0)
    }

    /// Clips active at `time`, bottom to top. With a crop layout, a track
    /// past its area count shows nothing unless the clip covers all areas.
    nonisolated static func drawOrder(_ clips: [TimelineClip], at time: Double,
                                      areaCount: Int?) -> [TimelineClip] {
        clips
            .filter { $0.startTime <= time + 0.001 && time < $0.startTime + $0.duration }
            .filter { areaCount == nil || $0.track < (areaCount ?? 1) || coversAll($0) }
            .sorted { (drawLayer($0), $0.startTime) < (drawLayer($1), $1.startTime) }
    }

    private func sampledTime(for clip: TimelineClip, at time: Double) -> Double {
        min(max(clip.startTime, clip.startTime + clip.duration - 1.0 / 30),
            max(clip.startTime, BuilderTimelineModel.snap(time)))
    }

    private func fittedFrame(in size: CGSize) -> CGSize {
        let settings = store.builder.document.renderSettings
        let width = Double(settings.width)
        let height = Double(settings.height)
        let scale = min(Double(size.width) / width, Double(size.height) / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    /// `window` of the source scaled so it fills `size`.
    private func windowCrop(url: URL, time: Double, window: FreeCropRect, size: CGSize,
                            drawing: Telestration? = nil) -> some View {
        let fullWidth = size.width / max(0.01, window.wFrac)
        let fullHeight = size.height / max(0.01, window.hFrac)
        return VideoThumbnail(url: url, time: time, cornerRadius: 0, telestration: drawing)
            .frame(width: fullWidth, height: fullHeight)
            .offset(x: -window.xFrac * fullWidth, y: -window.yFrac * fullHeight)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
    }

    @ViewBuilder
    private func clipLayer(clip: TimelineClip, time: Double, frame: CGSize,
                           model: BuilderTimelineModel, area: ScreenCropArea?) -> some View {
        if let url = model.sourceURL(for: clip) {
            let sourceTime = model.sourceTime(for: clip, atTimeline: sampledTime(for: clip, at: time))
            let settings = model.document.trackSettings[safe: clip.track] ?? TrackSettings()
            let cropped = clip.wide && (clip.cropXFrac ?? settings.defaultCropXFrac) != nil
            let hasDrawing = clip.hold == true && clip.telestration != nil
            let camera = hasDrawing ? model.cameraRect(for: clip, atTimeline: time) : nil
            let staticPlan = !clip.isCutaway && clip.framingPlan?.isStatic == true
            let areaHasWindow = clip.areaWindow != nil
                || (clip.cameraPath == nil ? clip.areaRegion != nil : camera != nil)
            let approximateDrawing = hasDrawing && (clip.framingPlan.map { !$0.isStatic } == true
                || (!staticPlan && area != nil && !areaHasWindow)
                || (!staticPlan && area == nil && clip.wide && clip.centerStage && camera == nil)
                // An off-centre crop of a wide picture is not modelled by the plain fill below.
                || (!staticPlan && area == nil && cropped && camera == nil
                    && abs((clip.cropXFrac ?? settings.defaultCropXFrac ?? 0.5) - 0.5) > 0.001))
            let drawing = hasDrawing && !approximateDrawing ? clip.telestration : nil
            Group {
                if clip.isCutaway, clip.coverAllAreas, let window = clip.cutawaySourceWindow {
                    let fullWidth = frame.width / max(0.01, window.wFrac)
                    let fullHeight = frame.height / max(0.01, window.hFrac)
                    VideoThumbnail(url: url, time: sourceTime, cornerRadius: 0, telestration: drawing)
                        .frame(width: fullWidth, height: fullHeight)
                        .offset(x: -window.xFrac * fullWidth, y: -window.yFrac * fullHeight)
                        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                        .clipped()
                } else if !clip.isCutaway, let plan = clip.framingPlan, plan.isStatic {
                    // A static focus window from the picture controls: the
                    // window fills the canvas, or sits fitted over a blurred
                    // copy of itself, as the render composes it.
                    let window = clip.freeCrops?.first?.src ?? FreeCropRect()
                    let sourceAspect = model.sourceAspect(for: clip) ?? 16.0 / 9.0
                    let windowAspect = sourceAspect * window.wFrac / max(0.001, window.hFrac)
                    let canvasAspect = frame.width / max(1, frame.height)
                    if plan.fit == .blurredFill, abs(windowAspect - canvasAspect) > 0.01 {
                        let fitted = windowAspect > canvasAspect
                            ? CGSize(width: frame.width, height: frame.width / windowAspect)
                            : CGSize(width: frame.height * windowAspect, height: frame.height)
                        ZStack {
                            windowCrop(url: url, time: sourceTime, window: window, size: frame)
                                .blur(radius: 6 + 24 * plan.blur)
                            windowCrop(url: url, time: sourceTime, window: window, size: fitted, drawing: drawing)
                        }
                        .frame(width: frame.width, height: frame.height)
                        .clipped()
                    } else {
                        windowCrop(url: url, time: sourceTime, window: window, size: frame, drawing: drawing)
                    }
                } else if let area {
                    let bounds = area.bounds
                    let box = CGRect(x: bounds.x * frame.width, y: bounds.y * frame.height,
                                     width: bounds.w * frame.width, height: bounds.h * frame.height)
                    let boxSize = box.size
                    let regionWindow: FreeCropRect? = clip.areaRegion.map { region in
                        CropRecipePlanner.crop(
                            tile: PodcastTile(index: 0, x: region.xFrac, y: region.yFrac, w: region.wFrac, h: region.hFrac),
                            aspect: model.document.renderSettings.aspectRatio * bounds.w / max(0.001, bounds.h),
                            sourceAspect: model.sourceAspect(for: clip) ?? 16.0 / 9.0)
                    }
                    if let window = clip.areaWindow ?? (clip.cameraPath == nil ? regionWindow
                        : model.cameraRect(for: clip, atTimeline: time).map {
                            FreeCropRect(xFrac: $0.x, yFrac: $0.y, wFrac: $0.w, hFrac: $0.h) }) {
                        // Hand-placed window, or the keyframe crop at this
                        // instant: show exactly that part of the source,
                        // scaled so the window fills the area's box.
                        let fullWidth = boxSize.width / max(0.01, window.wFrac)
                        let fullHeight = boxSize.height / max(0.01, window.hFrac)
                        VideoThumbnail(url: url, time: sourceTime, cornerRadius: 0, telestration: drawing)
                            .frame(width: fullWidth, height: fullHeight)
                            .offset(x: -window.xFrac * fullWidth, y: -window.yFrac * fullHeight)
                            .frame(width: boxSize.width, height: boxSize.height, alignment: .topLeading)
                            .clipped()
                            .offset(x: box.minX, y: box.minY)
                    } else {
                        // Tracking camera: approximate with a center-filled
                        // thumbnail in the area's bounding box.
                        VideoThumbnail(url: url, time: sourceTime, cornerRadius: 0, telestration: drawing)
                            .aspectRatio(contentMode: .fill)
                            .frame(width: boxSize.width, height: boxSize.height)
                            .clipped()
                            .offset(x: box.minX, y: box.minY)
                    }
                } else if clip.wide, !clip.isCutaway,
                          let rect = model.cameraRect(for: clip, atTimeline: time) {
                    // Tracking or custom camera: exactly the crop the render
                    // shows at this instant, scaled to fill the frame.
                    let fullWidth = frame.width / max(0.01, rect.w)
                    let fullHeight = frame.height / max(0.01, rect.h)
                    VideoThumbnail(url: url, time: sourceTime, cornerRadius: 0, telestration: drawing)
                        .frame(width: fullWidth, height: fullHeight)
                        .offset(x: -rect.x * fullWidth, y: -rect.y * fullHeight)
                        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                        .clipped()
                } else if clip.wide && !cropped {
                    // Slot band: 1080x640 at top/center/bottom.
                    let position = clip.position ?? settings.defaultPosition
                    let slotIndex = ["top": 0, "center": 1, "bottom": 2][position] ?? 0
                    VideoThumbnail(url: url, time: sourceTime, cornerRadius: 0, telestration: drawing)
                        .frame(width: frame.width, height: frame.height / 3)
                        .offset(y: CGFloat(slotIndex) * frame.height / 3)
                } else {
                    VideoThumbnail(url: url, time: sourceTime, cornerRadius: 0, telestration: drawing)
                        .frame(width: frame.width, height: frame.height)
                }
            }
            // Screen crop: only the named area stays visible, like the
            // render's alpha mask — lower layers show through the rest.
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .overlay(alignment: .topLeading) {
                if clip.hold == true, clip.telestration != nil, approximateDrawing {
                    Label("drawing", systemImage: "pencil.tip")
                        .font(.caption).lineLimit(1).fixedSize()
                        .padding(4)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.7), in: .capsule)
                        .padding(6)
                        .offset(x: (area?.bounds.x ?? 0) * frame.width,
                                y: (area?.bounds.y ?? 0) * frame.height)
                        .help("Use the exact preview to see the drawing with tracked framing")
                }
            }
            .mask {
                if let area {
                    ScreenCropPolygon(points: area.points)
                } else {
                    Rectangle()
                }
            }
        }
    }

}

/// Crop editor shown while the selected clip has custom crops: the source
/// frame is letterboxed (aspect fit) over a dimmed canvas so each rectangle
/// maps exactly onto source-space fractions. Drag a rectangle to move the
/// region it shows; drag a corner handle to resize it. Edits write the clip's
/// freeCrops, which the FFmpeg compositor renders.
private struct CropEditorLayer: View {
    @Environment(AppStore.self) private var store
    let clip: TimelineClip
    let time: Double
    let frame: CGSize

    @State private var image: NSImage?
    @State private var requestedFrameKey: String?
    @State private var drag: (crop: Int, corner: Corner?, start: FreeCropRect)?
    @State private var selectedCropIndex: Int?

    private var frameKey: String? {
        let model = store.builder
        guard let url = model.sourceURL(for: clip) else { return nil }
        return "\(url.path)|\(model.sourceTime(for: clip, atTimeline: time))|frame"
    }

    private enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    private static let minSize = 0.05

    var body: some View {
        let crops = clip.freeCrops ?? []
        ZStack(alignment: .topLeading) {
            Rectangle().fill(.black.opacity(0.7))
            if let image {
                let fitted = fittedRect(imageSize: image.size)
                Image(nsImage: image)
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)
                    .offset(x: fitted.minX, y: fitted.minY)
                // The crop editor covers the preview: a drawn freeze keeps its drawing here.
                TelestrationStillOverlay(drawing: clip.hold == true ? clip.telestration : nil)
                    .frame(width: fitted.width, height: fitted.height)
                    .offset(x: fitted.minX, y: fitted.minY)
                ForEach(crops.indices, id: \.self) { index in
                    cropRectangle(index: index, src: crops[index].src, fitted: fitted)
                }
            } else {
                ProgressView().controlSize(.small)
                    .frame(width: frame.width, height: frame.height)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .task(id: frameKey) {
            guard !Task.isCancelled else { return }
            requestedFrameKey = frameKey
            let model = store.builder
            guard !Task.isCancelled, let url = model.sourceURL(for: clip) else { return }
            let sourceTime = model.sourceTime(for: clip, atTimeline: time)
            let key = "\(url.path)|\(sourceTime)|frame"
            if let hit = ImageCache.cached(key: key) {
                image = hit
                return
            }
            if let data = await store.thumbnails.thumbnail(for: url, at: sourceTime),
               let loaded = await ImageCache.image(data: data, key: key, maxPixel: 480) {
                guard !Task.isCancelled, key == requestedFrameKey else { return }
                image = loaded
            }
        }
    }

    /// Aspect-fit rect of the source frame within the preview canvas.
    private func fittedRect(imageSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else {
            return CGRect(origin: .zero, size: frame)
        }
        let scale = min(frame.width / imageSize.width, frame.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (frame.width - size.width) / 2,
                      y: (frame.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    @ViewBuilder
    private func cropRectangle(index: Int, src: FreeCropRect, fitted: CGRect) -> some View {
        let rect = CGRect(x: fitted.minX + src.xFrac * fitted.width,
                          y: fitted.minY + src.yFrac * fitted.height,
                          width: src.wFrac * fitted.width,
                          height: src.hFrac * fitted.height)
        let isSelected = selectedCropIndex == index
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.accentColor.opacity(0.15))
            Rectangle().strokeBorder(Color.accentColor, lineWidth: isSelected ? 3 : 1.5)
            Text("\(index + 1)")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 3))
                .padding(3)
        }
        .frame(width: rect.width, height: rect.height)
        .offset(x: rect.minX, y: rect.minY)
        .onTapGesture { selectedCropIndex = index }
        .gesture(dragGesture(index: index, corner: nil, fitted: fitted))
        .focusable()
        .onMoveCommand { direction in
            switch direction {
            case .left: nudgeCrop(index: index, dx: -0.02, dy: 0)
            case .right: nudgeCrop(index: index, dx: 0.02, dy: 0)
            case .up: nudgeCrop(index: index, dx: 0, dy: -0.02)
            case .down: nudgeCrop(index: index, dx: 0, dy: 0.02)
            @unknown default: break
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Crop \(index + 1)")
        .accessibilityHint("Drag to move or resize. Arrow keys nudge the focused crop.")
        .accessibilityAction(named: "Move left") { nudgeCrop(index: index, dx: -0.02, dy: 0) }
        .accessibilityAction(named: "Move right") { nudgeCrop(index: index, dx: 0.02, dy: 0) }
        .accessibilityAction(named: "Move up") { nudgeCrop(index: index, dx: 0, dy: -0.02) }
        .accessibilityAction(named: "Move down") { nudgeCrop(index: index, dx: 0, dy: 0.02) }
        ForEach(Corner.allCases, id: \.self) { corner in
            Circle()
                .fill(Color.accentColor)
                .frame(width: 11, height: 11)
                .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                .position(handlePosition(corner, rect: rect))
                .gesture(dragGesture(index: index, corner: corner, fitted: fitted))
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

    private func dragGesture(index: Int, corner: Corner?, fitted: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let model = store.builder
                if drag == nil || drag?.crop != index || drag?.corner != corner {
                    guard let crops = model.clip(clip.uid)?.freeCrops,
                          crops.indices.contains(index) else { return }
                    drag = (index, corner, crops[index].src)
                }
                selectedCropIndex = index
                guard let drag else { return }
                let newRect = Self.transformed(drag.start, corner: corner,
                                               dx: value.translation.width / fitted.width,
                                               dy: value.translation.height / fitted.height)
                model.updateClip(clip.uid) {
                    guard var crops = $0.freeCrops, crops.indices.contains(index) else { return }
                    // Crops created in-app display in place (dst mirrors src);
                    // keep them coupled unless the timeline came in with a
                    // custom destination mapping.
                    let coupled = crops[index].dst == crops[index].src
                    crops[index].src = newRect
                    if coupled { crops[index].dst = newRect }
                    $0.freeCrops = crops
                }
            }
            .onEnded { _ in drag = nil }
    }

    private func nudgeCrop(index: Int, dx: Double, dy: Double) {
        let model = store.builder
        selectedCropIndex = index
        model.updateClip(clip.uid) {
            guard var crops = $0.freeCrops, crops.indices.contains(index) else { return }
            let updated = Self.transformed(crops[index].src, corner: nil, dx: dx, dy: dy)
            let coupled = crops[index].dst == crops[index].src
            crops[index].src = updated
            if coupled { crops[index].dst = updated }
            $0.freeCrops = crops
        }
    }

    /// Move (corner == nil) or corner-resize the start rect by a fractional
    /// delta, clamped to the unit square with a minimum size.
    private static func transformed(_ start: FreeCropRect, corner: Corner?,
                                    dx: Double, dy: Double) -> FreeCropRect {
        func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
            min(max(value, low), high)
        }
        let right = start.xFrac + start.wFrac
        let bottom = start.yFrac + start.hFrac
        var rect = start
        switch corner {
        case nil:
            rect.xFrac = clamp(start.xFrac + dx, 0, 1 - start.wFrac)
            rect.yFrac = clamp(start.yFrac + dy, 0, 1 - start.hFrac)
        case .topLeft:
            let x = clamp(start.xFrac + dx, 0, right - minSize)
            let y = clamp(start.yFrac + dy, 0, bottom - minSize)
            rect = FreeCropRect(xFrac: x, yFrac: y, wFrac: right - x, hFrac: bottom - y)
        case .topRight:
            let newRight = clamp(right + dx, start.xFrac + minSize, 1)
            let y = clamp(start.yFrac + dy, 0, bottom - minSize)
            rect = FreeCropRect(xFrac: start.xFrac, yFrac: y,
                                wFrac: newRight - start.xFrac, hFrac: bottom - y)
        case .bottomLeft:
            let x = clamp(start.xFrac + dx, 0, right - minSize)
            let newBottom = clamp(bottom + dy, start.yFrac + minSize, 1)
            rect = FreeCropRect(xFrac: x, yFrac: start.yFrac,
                                wFrac: right - x, hFrac: newBottom - start.yFrac)
        case .bottomRight:
            rect.wFrac = clamp(start.wFrac + dx, minSize, 1 - start.xFrac)
            rect.hFrac = clamp(start.hFrac + dy, minSize, 1 - start.yFrac)
        }
        return rect
    }
}

/// An image overlay in the preview. Drag it to reposition: the drag writes
/// the same xFrac/yFrac the inspector sliders edit, so both stay in sync.
private struct ImageOverlayLayer: View {
    @Environment(AppStore.self) private var store
    let overlay: ImageOverlayItem
    /// The moment the still shows, where a tracked image stands now.
    let time: Double
    let frame: CGSize
    /// False for items expanded from an overlay block: no id to edit.
    var editable = true

    @State private var image: NSImage?
    @State private var dragStart: CGPoint?
    @FocusState private var isFocused: Bool

    var body: some View {
        let key = ImageTrackKey.interpolate(overlay.track ?? [], at: time)
        let x = key?.xFrac ?? overlay.xFrac
        let y = key?.yFrac ?? overlay.yFrac
        // Phase 2 keeps the raster at the first key's width, matching export.
        let width = frame.width * (overlay.track?.first?.wFrac ?? overlay.wFrac)
        let height = image.map { width * $0.size.height / max(1, $0.size.width) } ?? width
        let accessibilityName = "Image overlay " + overlay.displayName
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 3).fill(.quaternary)
            }
        }
        .frame(width: width, height: height)
        .opacity(overlay.opacity)
        .position(x: frame.width * x, y: frame.height * y)
        .gesture(
            DragGesture()
                .onChanged { value in
                    let model = store.builder
                    if dragStart == nil {
                        dragStart = CGPoint(x: x, y: y)
                        model.selection = .image(overlay.uid)
                    }
                    guard let start = dragStart else { return }
                    var newX = min(max(start.x + value.translation.width / frame.width, 0), 1)
                    var newY = min(max(start.y + value.translation.height / frame.height, 0), 1)
                    if let safeArea = PreviewPane.safeArea(for: model.document) {
                        // The flag holds the image inside the safe area while dragging.
                        let center = safeArea.clampedCenter(x: newX, y: newY,
                            width: width / frame.width, height: height / frame.height)
                        newX = center.x
                        newY = center.y
                    }
                    store.stopTrackingImageOverlay(overlay.uid, builder: model)
                    model.updateImage(overlay.uid) {
                        $0.xFrac = newX
                        $0.yFrac = newY
                    }
                }
                .onEnded { _ in dragStart = nil }
        )
        .allowsHitTesting(editable)
        .focusable(editable)
        .focused($isFocused)
        .onMoveCommand { direction in
            switch direction {
            case .left: nudge(x: -0.02, y: 0)
            case .right: nudge(x: 0.02, y: 0)
            case .up: nudge(x: 0, y: -0.02)
            case .down: nudge(x: 0, y: 0.02)
            @unknown default: break
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityName)
        .accessibilityHint("Drag to reposition. Arrow keys nudge the focused overlay.")
        .accessibilityAction(named: "Move left") { nudge(x: -0.02, y: 0) }
        .accessibilityAction(named: "Move right") { nudge(x: 0.02, y: 0) }
        .accessibilityAction(named: "Move up") { nudge(x: 0, y: -0.02) }
        .accessibilityAction(named: "Move down") { nudge(x: 0, y: 0.02) }
        .task(id: overlay.path) {
            image = await ImageCache.image(for: overlay.url, maxPixel: 960)
        }
    }

    private func nudge(x: CGFloat, y: CGFloat) {
        guard editable else { return }
        store.builder.selection = .image(overlay.uid)
        store.stopTrackingImageOverlay(overlay.uid, builder: store.builder)
        store.builder.updateImage(overlay.uid) {
            $0.xFrac = min(max($0.xFrac + x, 0), 1)
            $0.yFrac = min(max($0.yFrac + y, 0), 1)
        }
    }
}

/// A text overlay in the preview. Drag it to reposition: the drag writes the
/// same xFrac/yFrac the inspector sliders edit, so both stay in sync.
private struct TextOverlayLayer: View {
    @Environment(AppStore.self) private var store
    let overlay: TextOverlayItem
    let frame: CGSize
    /// False for items expanded from an overlay block: no id to edit.
    var editable = true

    /// Fractional position at the moment the drag started; nil when idle.
    @State private var dragStart: CGPoint?
    /// Renderer box (canvas pixels) and the fractional position it was
    /// rendered at; the raster and hit target follow a drag by the delta.
    @State private var rendered: (box: CGRect?, position: CGPoint)?
    @FocusState private var isFocused: Bool

    var body: some View {
        let (r, g, b) = TextOverlayRenderer.parseColor(overlay.fontcolor)
        let x = overlay.xFrac ?? 0.5
        let y = overlay.yFrac ?? {
            switch overlay.position {
            case "top": return 0.1
            case "center", "middle": return 0.5
            default: return 0.85
            }
        }()
        // Modern styles draw the export raster; the hit target follows the
        // renderer's box so a click on the drawn text selects it. Legacy items
        // keep the SwiftUI approximation.
        let fallback = CGRect(x: frame.width * x - frame.width * (overlay.wFrac ?? 0.6) / 2,
                              y: frame.height * y - frame.height * (overlay.hFrac ?? 0.1) / 2,
                              width: frame.width * (overlay.wFrac ?? 0.6), height: frame.height * (overlay.hFrac ?? 0.1))
        let scale = frame.width / 1080
        let shift = rendered.map { CGSize(width: (x - $0.position.x) * frame.width, height: (y - $0.position.y) * frame.height) } ?? .zero
        let box = rendered?.box.map {
            CGRect(x: $0.minX * scale + shift.width, y: $0.minY * scale + shift.height,
                   width: $0.width * scale, height: $0.height * scale)
        } ?? fallback
        ZStack(alignment: .topLeading) {
            if overlay.usesTextDecor {
                TextOverlayRasterPreview(item: overlay, canvas: CGSize(width: 1080, height: 1080 * frame.height / max(1, frame.width)),
                                         onBox: { box in rendered = (box, CGPoint(x: x, y: y)) })
                    .frame(width: frame.width, height: frame.height)
                    .offset(shift)
                    .allowsHitTesting(false)
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: max(8, box.width), height: max(8, box.height))
                    .position(x: box.midX, y: box.midY)
            } else {
                Text(overlay.stat.map(StrikeStatsCopy.text) ?? overlay.text)
                    .font(.system(size: CGFloat(overlay.fontsize) * frame.height / 1920,
                                  weight: overlay.bold ? .bold : .regular))
                    .italic(overlay.italic)
                    .underline(overlay.resolvedUnderline)
                    .strikethrough(overlay.resolvedStrikethrough)
                    .foregroundStyle(Color(red: r, green: g, blue: b))
                    .padding(4)
                    .background(overlay.boxOpacity > 0
                                ? backgroundColor.opacity(overlay.boxOpacity) : .clear,
                                in: RoundedRectangle(cornerRadius: (overlay.boxRadius ?? 4) * frame.height / 1920))
                    .opacity(overlay.opacity)
                    .position(x: frame.width * x, y: frame.height * y)
            }
        }
            .frame(width: frame.width, height: frame.height)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        let model = store.builder
                        if dragStart == nil {
                            dragStart = CGPoint(x: x, y: y)
                            model.selection = .text(overlay.uid)
                        }
                        guard let start = dragStart else { return }
                        var newX = min(max(start.x + value.translation.width / frame.width, 0), 1)
                        var newY = min(max(start.y + value.translation.height / frame.height, 0), 1)
                        if let safeArea = PreviewPane.safeArea(for: model.document) {
                            // The flag holds the text inside the safe area while dragging.
                            let box = overlay.normalizedBox
                            let center = safeArea.clampedCenter(x: newX, y: newY, width: box.width, height: box.height)
                            newX = center.x
                            newY = center.y
                        }
                        model.updateText(overlay.uid) {
                            $0.xFrac = newX
                            $0.yFrac = newY
                        }
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .allowsHitTesting(editable)
            .focusable(editable)
            .focused($isFocused)
            .onMoveCommand { direction in
                switch direction {
                case .left: nudge(x: -0.02, y: 0)
                case .right: nudge(x: 0.02, y: 0)
                case .up: nudge(x: 0, y: -0.02)
                case .down: nudge(x: 0, y: 0.02)
                @unknown default: break
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Text overlay \(overlay.text.isEmpty ? "Text" : overlay.text)")
            .accessibilityHint("Drag to reposition. Arrow keys nudge the focused overlay.")
            .accessibilityAction(named: "Move left") { nudge(x: -0.02, y: 0) }
            .accessibilityAction(named: "Move right") { nudge(x: 0.02, y: 0) }
            .accessibilityAction(named: "Move up") { nudge(x: 0, y: -0.02) }
            .accessibilityAction(named: "Move down") { nudge(x: 0, y: 0.02) }
    }

    private var backgroundColor: Color {
        let (r, g, b) = TextOverlayRenderer.parseColor(overlay.bgcolor, fallback: (0, 0, 0))
        return Color(red: r, green: g, blue: b)
    }

    private func nudge(x: CGFloat, y: CGFloat) {
        guard editable else { return }
        store.builder.selection = .text(overlay.uid)
        store.builder.updateText(overlay.uid) {
            $0.xFrac = min(max(($0.xFrac ?? 0.5) + x, 0), 1)
            $0.yFrac = min(max(($0.yFrac ?? 0.5) + y, 0), 1)
        }
    }
}

/// Plays a rendered slice of the final video in the monitor. The player's
/// clock moves the timeline playhead; scrubbing the ruler (a playhead change
/// the player did not make) or reaching the end stops playback and returns
/// the monitor to its still.
struct InPlacePreviewPlayer: View {
    @Environment(AppStore.self) private var store
    let preview: AppStore.BuilderInPlacePreview

    @State private var player: AVPlayer?
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?
    /// The last playhead value this player wrote; anything else is a scrub.
    @State private var reported: Double?
    @AppStorage(PlaybackSpeed.key) private var speed = 1.0

    var body: some View {
        MonitorPlayerView(player: player)
            .onAppear(perform: start)
            .onDisappear(perform: tearDown)
            .onChange(of: preview.url) { _, _ in tearDown(); start() }
            .onChange(of: speed) { _, speed in player?.setReviewSpeed(speed) }
            .onChange(of: store.builder.playhead) { _, playhead in
                guard let reported, abs(playhead - reported) > 0.25 else { return }
                store.stopBuilderPreview()
            }
            .accessibilityLabel("Final preview \(preview.window.lowerBound.timecode) to \(preview.window.upperBound.timecode)")
    }

    private func start() {
        let item = AVPlayerItem(url: preview.url)
        let player = AVPlayer(playerItem: item)
        let window = preview.window
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { time in
            guard time.isNumeric else { return }
            let playhead = min(window.upperBound, window.lowerBound + time.seconds)
            Task { @MainActor in
                reported = playhead
                store.builder.playhead = playhead
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: item, queue: .main) { _ in
            Task { @MainActor in
                reported = window.upperBound
                store.builder.playhead = window.upperBound
                // Continue into the next cached slice, or finish.
                store.advanceBuilderPreview()
            }
        }
        reported = window.lowerBound
        self.player = player
        player.setReviewSpeed(speed)
        player.play()
    }

    private func tearDown() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil; endObserver = nil
        player?.pause()
        player = nil
    }
}

/// Bare player surface: no inline controls, so the timeline stays the transport.
struct MonitorPlayerView: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.showsFullScreenToggleButton = false
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        nsView.player = player
    }
}
