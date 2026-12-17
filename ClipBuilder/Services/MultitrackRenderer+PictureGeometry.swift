import CoreGraphics
import Foundation

/// What a render tells Avoid text and faces before it draws anything
/// (docs/Text-Avoidance-Plan.md): where each picture lands, so the text
/// can be placed around the faces in it and burned in the same pass.
nonisolated enum BurnInPlacement: Sendable {
    /// Burn these in (placed).
    case burnIns([RenderEngine.ClipOverlay])
    /// Draw the picture only, without burn-ins, look or mute: the caller
    /// finds faces on it and burns the text in a second pass.
    case clean
}

typealias BurnInPlacer = @Sendable (PictureGeometry.Plan) async -> BurnInPlacement

extension MultitrackRenderer {
    /// The pieces of a render's picture, mirroring `compositeLayeredSegment`
    /// path by path. `sizes` holds each read file's displayed size.
    nonisolated static func pictureGeometry(_ segments: [Segment], sizes: [String: CGSize]) -> PictureGeometry.Plan {
        var plan = PictureGeometry.Plan()
        let width = CGFloat(RenderEngine.outputWidth), height = CGFloat(RenderEngine.outputHeight)
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        func unsupported(_ why: String) {
            plan.complete = false
            if !plan.unsupported.contains(why) { plan.unsupported.append(why) }
        }
        func rect(_ window: FreeCropRect?) -> CGRect {
            guard let window else { return full }
            let x = min(0.99, max(0, window.xFrac)), y = min(0.99, max(0, window.yFrac))
            return CGRect(x: x, y: y, width: max(0.01, min(1 - x, window.wFrac)), height: max(0.01, min(1 - y, window.hFrac)))
        }
        for segment in segments {
            for (order, placement) in placements(for: segment).enumerated() {
                let clip = segment.clips[placement.clipIndex]
                guard !clip.missingBumper else { continue }
                guard let size = sizes[placement.sourcePath], size.width > 0, size.height > 0 else {
                    unsupported("picture size unknown")
                    continue
                }
                // A screen-crop mask shows only part of its picture: the faces
                // are found on a clean render instead.
                if placement.freeCrops?.isEmpty != false, placement.snapshotArea != nil || placement.screenCrop != nil {
                    unsupported("screen-crop mask")
                    continue
                }
                let framed = clip.originalSourcePath != nil && clip.originalSourcePath != clip.sourcePath
                let original = !framed && placement.sourcePath == (clip.originalSourcePath ?? clip.sourcePath)
                var piece = PictureGeometry.Piece(
                    start: segment.start, end: segment.end, path: placement.sourcePath,
                    videoID: original ? clip.videoID : nil, pictureStart: placement.sourceStart,
                    speed: placement.hold ? 1 : placement.speed,
                    holdAt: placement.hold ? (placement.holdFrameTime ?? placement.sourceStart) : nil,
                    map: .fixed(source: full, destination: canvas), visible: canvas, order: order * 100)
                func add(_ map: PictureGeometry.Map, visible: CGRect, z: Int = 0) {
                    var next = piece
                    next.map = map
                    next.visible = visible.intersection(canvas)
                    next.order = order * 100 + z
                    if !next.visible.isNull { plan.pieces.append(next) }
                }
                // Free crops (layout cells): each source window stretched into its cell.
                if let crops = normalizedFreeCrops(placement.freeCrops), !crops.isEmpty {
                    for crop in crops {
                        let source = CGRect(x: crop.sx, y: crop.sy, width: crop.sw, height: crop.sh)
                        let cell = CGRect(x: (width * crop.dx).rounded(), y: (height * crop.dy).rounded(),
                                          width: max(2, (width * crop.dw).rounded()), height: max(2, (height * crop.dh).rounded()))
                        if placement.framingPlan?.fit == .blurredFill {
                            let drawn = PictureGeometry.fitted(source, size: size, into: cell, cover: false)
                            add(.fixed(source: source, destination: drawn), visible: drawn, z: crop.z)
                        } else {
                            add(.fixed(source: source, destination: cell), visible: cell, z: crop.z)
                        }
                    }
                    continue
                }
                if placement.staticAreaFilter != nil {
                    if let path = clip.cameraPath, clip.areaPathSource != nil, let area = clip.areaPathArea {
                        // An area's camera path, in the graph: the rect mode only.
                        guard clip.continuityTransform != true, clip.framingPlan?.recipe?.fighterFocus != true else {
                            unsupported("area camera path with a transform or fighter focus")
                            continue
                        }
                        let offset = clip.hold ? 0 : (segment.start - clip.startTime) * clip.speed
                        let keys = CenterStageService.slice(path, from: offset,
                                                            duration: clip.hold ? 0 : segment.duration * clip.speed)
                        let box = AreaFramer.pixelBounds(of: area)
                        add(.path(keys: keys, start: placement.sourceStart, destination: box), visible: box)
                    } else if let area = CenterStageContinuity.prepassArea(clip), let window = clip.areaWindow,
                              placement.staticAreaFilter == AreaFramer.staticFilter(area: area, window: window) {
                        let box = AreaFramer.pixelBounds(of: area)
                        add(.fixed(source: rect(window), destination: box), visible: box)
                    } else {
                        unsupported("area filter")
                    }
                    continue
                }
                if let framing = placement.framingPlan, !placement.bumper {
                    let source = rect(placement.fitWindow ?? framing.sourceWindow)
                    let box = placement.fitArea.map(AreaFramer.pixelBounds) ?? canvas
                    let drawn = PictureGeometry.fitted(source, size: size, into: box, cover: framing.fit != .blurredFill)
                    add(.fixed(source: source, destination: drawn), visible: drawn.intersection(box))
                    continue
                }
                if placement.fillCanvas {
                    let drawn = PictureGeometry.fitted(full, size: size, into: canvas, cover: true)
                    add(.fixed(source: full, destination: drawn), visible: canvas)
                    continue
                }
                // Ordinary: the window, a wide clip's horizontal crop, then fit inside its band.
                var source = full
                if !placement.bumper, let window = placement.fitWindow, !isFullFrame(window) { source = rect(window) }
                if placement.isWide, let fraction = placement.cropXFrac.map({ min(1, max(0, $0)) }) {
                    let pixelsWide = source.width * size.width, pixelsHigh = source.height * size.height
                    let cropWide = min(pixelsWide, pixelsHigh * RenderContext.settings.aspectRatio)
                    source = CGRect(x: source.minX + (pixelsWide - cropWide) * fraction / size.width, y: source.minY,
                                    width: cropWide / size.width, height: source.height)
                }
                var box = canvas
                if placement.isWide, placement.cropXFrac == nil, placement.framingPlan == nil {
                    let band = CGFloat(slotY[placement.position] ?? slotY["center"] ?? 0)
                    box = CGRect(x: 0, y: band, width: width, height: CGFloat(slotHeight))
                }
                let drawn = PictureGeometry.fitted(source, size: size, into: box, cover: false)
                add(.fixed(source: source, destination: drawn), visible: drawn)
            }
        }
        return plan
    }
}
