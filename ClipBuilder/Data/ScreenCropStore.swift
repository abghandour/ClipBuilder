import CryptoKit
import Foundation
import Synchronization
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// One vertex of a screen-crop area, normalized to the 9:16 output canvas
/// (0…1 in both axes, top-left origin).
nonisolated struct ScreenCropPoint: Codable, Sendable, Hashable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = min(1, max(0, x))
        self.y = min(1, max(0, y))
    }

    /// True when the point sits on the canvas border.
    var onBorder: Bool { x <= 0 || x >= 1 || y <= 0 || y >= 1 }
}

/// A named closed polygon on the 9:16 canvas — the part of a clip that
/// stays visible when the area is applied (everything outside is masked).
nonisolated struct ScreenCropArea: Codable, Sendable, Hashable, Identifiable {
    var name: String
    var points: [ScreenCropPoint]
    var role: Role? = nil

    enum Role: String, Codable, CaseIterable, Sendable, Hashable {
        case vip, others, broll, screen, presenter

        var label: String {
            switch self {
            case .vip: "VIP"
            case .others: "Others"
            case .broll: "B-roll"
            case .screen: "Screen"
            case .presenter: "Presenter"
            }
        }
    }

    var id: String { name }

    /// Axis-aligned bounds, for the planner's description and list rows.
    var bounds: (x: Double, y: Double, w: Double, h: Double) {
        guard let first = points.first else { return (0, 0, 0, 0) }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return (minX, minY, maxX - minX, maxY - minY)
    }

    /// Fraction of the canvas the polygon covers (shoelace, canvas units).
    var coverage: Double {
        guard points.count >= 3 else { return 0 }
        var sum = 0.0
        for index in points.indices {
            let a = points[index]
            let b = points[(index + 1) % points.count]
            sum += a.x * b.y - b.x * a.y
        }
        return abs(sum) / 2
    }

    /// "top 50% · full width" style summary for lists and the AI prompt.
    var summary: String {
        let box = bounds
        func pct(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
        return "x \(pct(box.x))–\(pct(box.x + box.w)), y \(pct(box.y))–\(pct(box.y + box.h)), "
            + "\(pct(coverage)) of the frame, \(points.count) points"
    }

    /// Even-odd point-in-polygon test in canvas units.
    func contains(x: Double, y: Double) -> Bool {
        guard points.count >= 3 else { return false }
        var inside = false
        var j = points.count - 1
        for i in points.indices {
            let pi = points[i], pj = points[j]
            if (pi.y > y) != (pj.y > y),
               x < (pj.x - pi.x) * (y - pi.y) / (pj.y - pi.y) + pi.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }
}

/// A saved Screen Crop: one or more named areas laid out on the 9:16
/// canvas — e.g. "Split" with "top" and "bottom". Identity is the file
/// name, like overlay templates; areas are referenced as "Layout/Area".
nonisolated struct ScreenCropLayout: Codable, Sendable, Hashable, Identifiable {
    var name: String
    var areas: [ScreenCropArea]

    var id: String { name }

    enum CodingKeys: String, CodingKey { case areas }

    init(name: String, areas: [ScreenCropArea] = []) {
        self.name = name
        self.areas = areas
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = ""
        areas = try container.decodeIfPresent([ScreenCropArea].self, forKey: .areas) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(areas, forKey: .areas)
    }

    /// "Layout/Area" for every area — the names clips and plans carry.
    var references: [String] {
        areas.map { ScreenCropStore.reference(layout: name, area: $0.name) }
    }
}

/// Loads, saves, and enumerates screen crops at
/// `~/Documents/ClipBuilder/assets/screen_crops/<Layout>.json`, and resolves
/// the "Layout/Area" references the Builder and AI Wizard store on clips.
nonisolated enum ScreenCropStore {
    // MARK: - Built-in layouts

    private static func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [ScreenCropPoint] {
        [ScreenCropPoint(x: x0, y: y0), ScreenCropPoint(x: x1, y: y0),
         ScreenCropPoint(x: x1, y: y1), ScreenCropPoint(x: x0, y: y1)]
    }

    /// Ready-made layouts that ship with the app (not files; duplicate one
    /// in the Screen Crop section to customize it).
    static let builtIn: [ScreenCropLayout] = [
        ScreenCropLayout(name: "Split", areas: [
            ScreenCropArea(name: "Top", points: rect(0, 0, 1, 0.5), role: .vip),
            ScreenCropArea(name: "Bottom", points: rect(0, 0.5, 1, 1), role: .others),
        ]),
        ScreenCropLayout(name: "PiP", areas: [
            ScreenCropArea(name: "Full", points: rect(0, 0, 1, 1), role: .others),
            ScreenCropArea(name: "Corner", points: rect(0.62, 0.68, 0.97, 0.97), role: .vip),
        ]),
        ScreenCropLayout(name: "Three stack", areas: [
            ScreenCropArea(name: "Top", points: rect(0, 0, 1, 1.0 / 3), role: .vip),
            ScreenCropArea(name: "Middle", points: rect(0, 1.0 / 3, 1, 2.0 / 3), role: .others),
            ScreenCropArea(name: "Bottom", points: rect(0, 2.0 / 3, 1, 1), role: .broll),
        ]),
        ScreenCropLayout(name: "Screen + presenter", areas: [
            ScreenCropArea(name: "Screen", points: rect(0, 0, 1, 0.7), role: .screen),
            ScreenCropArea(name: "Presenter", points: rect(0, 0.7, 1, 1), role: .presenter),
        ]),
        ScreenCropLayout(name: "50-50 Horizontal", areas: [
            ScreenCropArea(name: "Top", points: rect(0, 0, 1, 0.5)),
            ScreenCropArea(name: "Bottom", points: rect(0, 0.5, 1, 1)),
        ]),
        ScreenCropLayout(name: "33-33-33 Horizontal", areas: [
            ScreenCropArea(name: "Top", points: rect(0, 0, 1, 1.0 / 3)),
            ScreenCropArea(name: "Middle", points: rect(0, 1.0 / 3, 1, 2.0 / 3)),
            ScreenCropArea(name: "Bottom", points: rect(0, 2.0 / 3, 1, 1)),
        ]),
        ScreenCropLayout(name: "2x2 Grid", areas: [
            ScreenCropArea(name: "Top Left", points: rect(0, 0, 0.5, 0.5)),
            ScreenCropArea(name: "Top Right", points: rect(0.5, 0, 1, 0.5)),
            ScreenCropArea(name: "Bottom Left", points: rect(0, 0.5, 0.5, 1)),
            ScreenCropArea(name: "Bottom Right", points: rect(0.5, 0.5, 1, 1)),
        ]),
        ScreenCropLayout(name: "2x3 Grid", areas: [
            ScreenCropArea(name: "Top Left", points: rect(0, 0, 0.5, 1.0 / 3)),
            ScreenCropArea(name: "Top Right", points: rect(0.5, 0, 1, 1.0 / 3)),
            ScreenCropArea(name: "Middle Left", points: rect(0, 1.0 / 3, 0.5, 2.0 / 3)),
            ScreenCropArea(name: "Middle Right", points: rect(0.5, 1.0 / 3, 1, 2.0 / 3)),
            ScreenCropArea(name: "Bottom Left", points: rect(0, 2.0 / 3, 0.5, 1)),
            ScreenCropArea(name: "Bottom Right", points: rect(0.5, 2.0 / 3, 1, 1)),
        ]),
        ScreenCropLayout(name: "Talker + 2", areas: [
            ScreenCropArea(name: "Top", points: rect(0, 0, 1, 0.5)),
            ScreenCropArea(name: "Bottom Left", points: rect(0, 0.5, 0.5, 1)),
            ScreenCropArea(name: "Bottom Right", points: rect(0.5, 0.5, 1, 1)),
        ]),
        ScreenCropLayout(name: "Talker + 3", areas: [
            ScreenCropArea(name: "Top", points: rect(0, 0, 1, 0.5)),
            ScreenCropArea(name: "Bottom Left", points: rect(0, 0.5, 1.0 / 3, 1)),
            ScreenCropArea(name: "Bottom Middle", points: rect(1.0 / 3, 0.5, 2.0 / 3, 1)),
            ScreenCropArea(name: "Bottom Right", points: rect(2.0 / 3, 0.5, 1, 1)),
        ]),
        ScreenCropLayout(name: "50-50 Diagonal", areas: [
            ScreenCropArea(name: "Upper", points: [ScreenCropPoint(x: 0, y: 0), ScreenCropPoint(x: 1, y: 0),
                                                   ScreenCropPoint(x: 1, y: 1)]),
            ScreenCropArea(name: "Lower", points: [ScreenCropPoint(x: 0, y: 0), ScreenCropPoint(x: 1, y: 1),
                                                   ScreenCropPoint(x: 0, y: 1)]),
        ]),
    ]

    static func isBuiltIn(_ name: String) -> Bool {
        builtIn.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Built-in layouts followed by the saved ones (a saved layout with a
    /// built-in's name wins, so a customized copy can shadow it).
    static func all() -> [ScreenCropLayout] {
        let custom = list()
        let shadowed = Set(custom.map { $0.name.lowercased() })
        return builtIn.filter { !shadowed.contains($0.name.lowercased()) } + custom
    }

    /// What pickers and the planner offer: only saved layouts. A built-in is
    /// added by duplicating it in Screen Layouts; one a recipe or clip still
    /// names keeps resolving through `all()`.
    static func offered() -> [ScreenCropLayout] {
        list().filter { !$0.areas.isEmpty }
    }

    static func layout(named name: String?) -> ScreenCropLayout? {
        guard let name, !name.isEmpty else { return nil }
        return (ScriptLayoutScope.layouts ?? all()).first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    static var directory: URL {
        ProfileStore.profilesDirectory.appendingPathComponent("assets/screen_crops", isDirectory: true)
    }

    static func layoutURL(name: String) -> URL {
        directory.appendingPathComponent(ProfileStore.sanitize(name) + ".json")
    }

    /// Decoded layouts keyed by the directory's (path, mtime) fingerprint.
    /// Callers hit `all()` from view bodies, layout resolution, and render
    /// loops — the Builder's cropping row resolves layouts hundreds of times
    /// per frame — so the directory is re-checked at most once per
    /// `recheckInterval`, and writes through this store invalidate it
    /// immediately.
    private struct ListingCache {
        var fingerprint: [String] = []
        var layouts: [ScreenCropLayout] = []
        var checkedAt: TimeInterval = 0
        var hasListing = false
        var revision = 0
        var refreshing = false
        var root: URL?
    }
    private static let listingCache = Mutex(ListingCache())
    private static let recheckInterval: TimeInterval = 2

    static func invalidateListing() {
        listingCache.withLock {
            $0.checkedAt = 0
            $0.revision &+= 1
        }
        AssetCatalogChanges.publish()
    }

    private static func synchronizeRoot(_ root: URL) {
        listingCache.withLock { cache in
            guard cache.root != root else { return }
            cache.root = root
            cache.layouts = []
            cache.fingerprint = []
            cache.checkedAt = 0
            cache.hasListing = false
            cache.revision &+= 1
        }
    }

    static func list() -> [ScreenCropLayout] {
        AssetCatalogChanges.observe()
        let root = directory
        synchronizeRoot(root)
        let now = Date.timeIntervalSinceReferenceDate
        if let fresh = listingCache.withLock({
            $0.hasListing && now - $0.checkedAt < recheckInterval ? $0.layouts : nil
        }) {
            return fresh
        }
        // A cold read must be complete for callers that only read once.
        // Direct edit mutations do not make an unscanned catalog complete.
        if Thread.isMainThread, listingCache.withLock({ $0.hasListing }) {
            let state = listingCache.withLock { cache in
                let launch = !cache.refreshing
                cache.refreshing = true
                return (launch, cache.revision, cache.layouts)
            }
            if state.0 {
                Task { await refreshListing(root: root, revision: state.1) }
            }
            return state.2
        }
        return scanListing(root: root, revision: listingCache.withLock { $0.revision })
    }

    @concurrent
    private static func refreshListing(root: URL, revision: Int) async {
        _ = scanListing(root: root, revision: revision)
        listingCache.withLock { $0.refreshing = false }
        AssetCatalogChanges.publish()
    }

    private static func scanListing(root: URL, revision: Int) -> [ScreenCropLayout] {
        let now = Date.timeIntervalSinceReferenceDate
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == "json" }
        let fingerprint = files.map { url in
            let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?
                .timeIntervalSinceReferenceDate ?? 0
            return "\(url.lastPathComponent)|\(stamp)"
        }.sorted()
        if let cached = listingCache.withLock({ cache -> [ScreenCropLayout]? in
            guard cache.revision == revision, cache.hasListing,
                  cache.fingerprint == fingerprint else { return nil }
            cache.checkedAt = now
            return cache.layouts
        }) {
            return cached
        }
        let layouts = decodeLayouts(files)
        listingCache.withLock { cache in
            guard cache.revision == revision else { return }
            cache.fingerprint = fingerprint
            cache.layouts = layouts
            cache.checkedAt = now
            cache.hasListing = true
        }
        return layouts
    }

    private static func decodeLayouts(_ files: [URL]) -> [ScreenCropLayout] {
        files
            .compactMap { url -> ScreenCropLayout? in
                guard let data = try? Data(contentsOf: url),
                      var layout = try? JSONDecoder().decode(ScreenCropLayout.self, from: data)
                else { return nil }
                layout.name = url.deletingPathExtension().lastPathComponent
                return layout
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func save(_ layout: ScreenCropLayout) throws {
        synchronizeRoot(directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(layout).write(to: layoutURL(name: layout.name), options: .atomic)
        listingCache.withLock { cache in
            cache.layouts.removeAll { $0.name == ProfileStore.sanitize(layout.name) }
            var saved = layout
            saved.name = ProfileStore.sanitize(layout.name)
            cache.layouts.append(saved)
            cache.layouts.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        invalidateListing()
    }

    /// Returns the final (sanitized) name.
    static func rename(_ name: String, to newName: String) throws -> String {
        synchronizeRoot(directory)
        let sanitized = ProfileStore.sanitize(newName)
        let current = ProfileStore.sanitize(name)
        guard sanitized != current else { return name }
        let source = layoutURL(name: name)
        let destination = layoutURL(name: sanitized)
        if sanitized.caseInsensitiveCompare(current) == .orderedSame {
            // Case-only rename: a direct move fails on case-insensitive
            // volumes because the destination "already exists".
            let staging = destination.deletingLastPathComponent()
                .appendingPathComponent(".\(UUID().uuidString).tmp")
            try FileManager.default.moveItem(at: source, to: staging)
            try FileManager.default.moveItem(at: staging, to: destination)
        } else {
            try FileManager.default.moveItem(at: source, to: destination)
        }
        listingCache.withLock { cache in
            if let index = cache.layouts.firstIndex(where: { $0.name == current }) {
                cache.layouts[index].name = sanitized
                cache.layouts.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
        invalidateListing()
        return sanitized
    }

    static func delete(name: String) throws {
        synchronizeRoot(directory)
        try FileManager.default.trashItem(at: layoutURL(name: name), resultingItemURL: nil)
        listingCache.withLock { cache in
            cache.layouts.removeAll { $0.name == ProfileStore.sanitize(name) }
        }
        invalidateListing()
    }

    /// "Name", "Name 2", "Name 3", … whichever is free.
    static func uniqueName(base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespaces)
        let candidate = trimmed.isEmpty ? "Screen Crop" : trimmed
        guard FileManager.default.fileExists(atPath: layoutURL(name: candidate).path) else {
            return candidate
        }
        var counter = 2
        while FileManager.default.fileExists(atPath: layoutURL(name: "\(candidate) \(counter)").path) {
            counter += 1
        }
        return "\(candidate) \(counter)"
    }

    // MARK: - References

    static func reference(layout: String, area: String) -> String {
        "\(layout)/\(area)"
    }

    /// Every "Layout/Area" reference across built-in and saved layouts.
    static func allReferences() -> [String] {
        all().flatMap(\.references)
    }

    /// Resolve "Layout/Area" (or just "Layout" for a single-area layout) to
    /// its polygon — case-insensitive on both parts, so the AI's casing
    /// never breaks a lookup. Nil when nothing matches.
    static func area(reference: String?) -> ScreenCropArea? {
        guard let reference, !reference.isEmpty else { return nil }
        let parts = reference.split(separator: "/", maxSplits: 1).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let layoutName = parts.first, let layout = layout(named: layoutName) else { return nil }
        if parts.count == 2 {
            return layout.areas.first { $0.name.caseInsensitiveCompare(parts[1]) == .orderedSame }
        }
        return layout.areas.count == 1 ? layout.areas[0] : nil
    }

    // MARK: - Mask rendering

    /// A grayscale PNG the size of the output frame: white inside the area,
    /// black outside — what ffmpeg's alphamerge turns into the clip's alpha.
    @discardableResult
    static func writeMask(for area: ScreenCropArea, to url: URL,
                          width: Int = RenderEngine.outputWidth,
                          height: Int = RenderEngine.outputHeight) throws -> URL {
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if area.points.count >= 3 {
            // CoreGraphics is bottom-up; the canvas is top-down.
            let path = CGMutablePath()
            for (index, point) in area.points.enumerated() {
                let cgPoint = CGPoint(x: point.x * Double(width), y: (1 - point.y) * Double(height))
                if index == 0 { path.move(to: cgPoint) } else { path.addLine(to: cgPoint) }
            }
            path.closeSubpath()
            context.setFillColor(gray: 1, alpha: 1)
            context.addPath(path)
            context.fillPath(using: .evenOdd)
        }
        guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        try writeMaskImage(image, to: url)
        return url
    }

    /// Resolve a clip's reference and write its mask into `directory`
    /// (named after the reference so repeated clips share one file). Nil
    /// when the reference no longer resolves — the clip then renders unmasked.
    static func maskFile(reference: String?, in directory: URL,
                         width: Int = RenderEngine.outputWidth, height: Int = RenderEngine.outputHeight) -> URL? {
        guard let reference, let area = area(reference: reference) else { return nil }
        return maskFile(area: area, name: reference, in: directory, width: width, height: height)
    }

    static func maskFile(area: ScreenCropArea, name: String, in directory: URL,
                         width: Int = RenderEngine.outputWidth, height: Int = RenderEngine.outputHeight) -> URL? {
        // The polygon is part of the name: the renderer caches masks next
        // to its output, and an edited layout must not reuse the old shape.
        let shape = area.points.map { String(format: "%.4f,%.4f", $0.x, $0.y) }.joined(separator: ";")
        let digest = SHA256.hash(data: Data(shape.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(
            "mask_" + ProfileStore.sanitize(name.replacingOccurrences(of: "/", with: "_"))
                + "_\(width)x\(height)_" + digest + ".png")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        return try? writeMask(for: area, to: file, width: width, height: height)
    }

    /// A white RGBA image whose alpha fades only toward the exposed bars.
    /// Used directly by the preview and as alphaextract → alphamerge in ffmpeg.
    static func gradientMask(spec: FitSpec) throws -> CGImage {
        let width = max(2, Int(spec.foreground.width)), height = max(2, Int(spec.foreground.height))
        let ramp = Double(spec.featherPixels)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        if ramp > 0 {
            for y in 0..<height {
                for x in 0..<width {
                    var alpha = 1.0
                    if spec.horizontalBars { alpha = min(alpha, Double(min(y, height - 1 - y)) / ramp) }
                    if spec.verticalBars { alpha = min(alpha, Double(min(x, width - 1 - x)) / ramp) }
                    let value = UInt8((min(1, max(0, alpha)) * 255).rounded())
                    let offset = (y * width + x) * 4
                    // Premultiplied white: the RGB channels equal alpha.
                    pixels[offset] = value; pixels[offset + 1] = value; pixels[offset + 2] = value
                    pixels[offset + 3] = value
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return image
    }

    static func gradientMaskFile(spec: FitSpec, in directory: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("ClipBuilderFitMasks", isDirectory: true)) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let width = Int(spec.foreground.width), height = Int(spec.foreground.height)
        let identity = "\(spec.destination.width),\(spec.destination.height),\(spec.featherFraction),\(spec.horizontalBars),\(spec.verticalBars)"
        let digest = SHA256.hash(data: Data(identity.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let feather = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), spec.featherFraction)
        let file = directory.appendingPathComponent("fit_\(Int(spec.canvasSize.width))x\(Int(spec.canvasSize.height))"
            + "_dst\(Int(spec.destination.width))x\(Int(spec.destination.height))_fg\(width)x\(height)_feather\(feather)_\(digest).png")
        if !FileManager.default.fileExists(atPath: file.path) {
            try writeMaskImage(gradientMask(spec: spec), to: file)
        }
        return file
    }

    static func cachedMaskFile(for area: ScreenCropArea, width: Int, height: Int) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ClipBuilderFitMasks", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let shape = try JSONEncoder().encode(area.points)
        let digest = SHA256.hash(data: shape).prefix(8).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent("polygon_\(width)x\(height)_\(digest).png")
        if !FileManager.default.fileExists(atPath: file.path) { try writeMask(for: area, to: file, width: width, height: height) }
        return file
    }

    private static func writeMaskImage(_ image: CGImage, to url: URL) throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        try (data as Data).write(to: url, options: .atomic)
    }

}
