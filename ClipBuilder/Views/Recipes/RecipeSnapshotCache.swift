import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Where a shelf or gallery draws its posters from.
enum RecipeSnapshotSource: String, CaseIterable, Identifiable, Sendable {
    /// The kept or chosen footage of the run on screen.
    case run
    /// The profile's analyzed scenes in the open project.
    case profile

    var id: String { rawValue }
    var label: String { self == .run ? "This run's footage" : "Original reel" }
}

/// One poster to render: a recipe at a moment of a scene.
struct RecipeSnapshotRequest: Sendable {
    var recipe: VideoRecipe
    var moment: RecipeMoment
    var scene: SceneRecord
    var key: String
    /// The profile the scene and styles belong to; a render for another
    /// profile is dropped, never cached.
    var profileName = ""
    /// The project whose layouts the render looks up; part of the key.
    var projectID: Int64?
}

/// One poster's state. Each poster observes only its own slot, so a render
/// landing redraws that poster and not the whole gallery.
@MainActor @Observable final class RecipeSnapshotSlot {
    var image: CGImage?
    var pending = false
    var failed = false
    /// A failure is tried again after a while (a drive came back, the Mac
    /// was busy); posters ask again on every input change.
    @ObservationIgnored var failedAt: Date?
    @ObservationIgnored var lastUse = 0
}

/// Recipe snapshots: rendered one at a time in the background through the
/// rough cut preview's model (the export rasterizers), cached in memory and
/// on disk. Never synced: any Mac renders them again from the settings and
/// moments. A missing image draws the plain frame.
@MainActor final class RecipeSnapshotCache {
    static let shared = RecipeSnapshotCache()

    private var slots: [String: RecipeSnapshotSlot] = [:]
    private var queue: [RecipeSnapshotRequest] = []
    private var worker: Task<Void, Never>?
    private var recipeKeys: [String: Set<String>] = [:]
    private var profileName = ""
    private var useClock = 0
    /// Posters kept in memory; the least recently drawn go first.
    static let slotLimit = 240
    static let retryAfter: TimeInterval = 60

    nonisolated static var directory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("ClipBuilder/RecipeSnapshots", isDirectory: true)
    }

    nonisolated static func fileURL(_ key: String) -> URL { directory.appendingPathComponent(key + ".jpg") }

    func slot(_ key: String) -> RecipeSnapshotSlot {
        useClock &+= 1
        if let slot = slots[key] {
            slot.lastUse = useClock
            return slot
        }
        let slot = RecipeSnapshotSlot()
        slot.lastUse = useClock
        slots[key] = slot
        if slots.count > Self.slotLimit { evict() }
        return slot
    }

    /// Drop the least recently drawn quarter of the posters that are not
    /// rendering; the disk copy brings one back when it is drawn again.
    private func evict() {
        let idle = slots.filter { !$0.value.pending }.sorted { $0.value.lastUse < $1.value.lastUse }
        for (key, _) in idle.prefix(Self.slotLimit / 4) { slots.removeValue(forKey: key) }
    }

    func image(for key: String) -> CGImage? { slots[key]?.image }

    /// Queue renders for keys not in memory; the worker tries the disk first.
    func request(_ requests: [RecipeSnapshotRequest], store: AppStore) {
        // Another profile's posters are not wanted any more, in the queue or in memory.
        if profileName != store.activeProfile.profileName {
            profileName = store.activeProfile.profileName
            queue.removeAll()
            slots.removeAll()
            recipeKeys.removeAll()
        }
        // Another project's queued posters would look up this project's layouts.
        queue.removeAll { pending in
            guard pending.projectID != store.activeProjectID else { return false }
            slots[pending.key]?.pending = false
            return true
        }
        Self.pruneDiskOnce()
        for request in requests where request.profileName == store.activeProfile.profileName
            && request.projectID == store.activeProjectID {
            recipeKeys[request.recipe.id, default: []].insert(request.key)
            let slot = slot(request.key)
            if slot.failed, let failedAt = slot.failedAt, Date().timeIntervalSince(failedAt) > Self.retryAfter {
                slot.failed = false
                slot.failedAt = nil
            }
            guard slot.image == nil, !slot.failed, !slot.pending else { continue }
            slot.pending = true
            queue.append(request)
        }
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { [weak self, weak store] in
            while let self, let store, !self.queue.isEmpty {
                let next = self.queue.removeFirst()
                let key = next.key
                // Still wanted: the recipe not forgotten, the same profile and project open.
                let wanted: @MainActor () -> Bool = { [weak self, weak store] in
                    guard let self, let store else { return false }
                    return self.recipeKeys[next.recipe.id]?.contains(key) == true
                        && store.activeProfile.profileName == next.profileName
                        && store.activeProjectID == next.projectID
                }
                guard wanted() else { self.slots[key]?.pending = false; continue }
                var image = await Task.detached(priority: .utility) { Self.readDisk(key) }.value
                var fromDisk = image != nil
                if image == nil, wanted() {
                    image = await Self.render(next, store: store, wanted: wanted)
                    fromDisk = false
                }
                // Forgotten while rendering, or the profile or project changed
                // under it: keep nothing, and never bring a dropped slot back.
                guard let slot = self.slots[key] else { continue }
                slot.pending = false
                guard wanted() else { continue }
                if let image {
                    slot.image = image
                    if !fromDisk { Self.writeDisk(image, key: key) }
                } else {
                    slot.failed = true
                    slot.failedAt = Date()
                }
            }
            self?.worker = nil
        }
    }

    /// Drop a deleted or updated recipe's posters from memory and disk.
    func forget(recipeID: String) {
        let keys = recipeKeys.removeValue(forKey: recipeID) ?? []
        for key in keys { slots.removeValue(forKey: key) }
        queue.removeAll { $0.recipe.id == recipeID }
        guard !keys.isEmpty else { return }
        // On the same serial queue as the writes, so a delete never lands before one.
        Self.diskQueue.async {
            for key in keys { try? FileManager.default.removeItem(at: Self.fileURL(key)) }
        }
    }

    // MARK: - Rendering

    private static func render(_ request: RecipeSnapshotRequest, store: AppStore,
                               wanted: @MainActor () -> Bool) async -> CGImage? {
        let profile = store.activeProfile
        var options = RecipeOptions.options(request.recipe.settings, profile: profile)
        // Layouts look up their footage in the open project only.
        options.projectID = request.projectID
        let model = WizardPreviewModel(thumbnails: store.thumbnails)
        model.setScenes([request.scene])
        await model.loadScene(request.scene, database: store.database, people: store.people,
                              language: options.effectiveCaptionLanguage, tagStyleID: options.nameTagStyleID,
                              profile: profile, options: options, time: request.moment.time)
        guard wanted(), let scene = model.scene, model.isSceneCurrent else { return nil }
        let speakers = Set(scene.roster.keys.filter { scene.speakingPeople.contains($0) })
        let key = PreviewKey(options: options, scene: request.scene, profile: profile,
                             contentRevision: model.contentRevision, overlayTexts: options.fixedOverlayTexts ?? [],
                             time: request.moment.time, shownSpeakers: speakers)
        model.update(key: key) {
            .init(scene: scene, options: options, profile: profile, templates: model.templates,
                  frameData: Data(), shownSpeakers: speakers.isEmpty ? nil : speakers)
        }
        // The model renders off the main actor and publishes when done.
        let deadline = Date().addingTimeInterval(30)
        // Stops early when the poster is no longer wanted, so the next one is not stuck behind it.
        while model.isRendering, Date() < deadline, wanted() {
            try? await Task.sleep(for: .milliseconds(80))
        }
        if model.isRendering || !wanted() {
            model.cancel()
            return nil
        }
        guard let image = model.image else { return nil }
        return await Task.detached(priority: .utility) { downscaled(image, maxHeight: 640) }.value
    }

    nonisolated private static func downscaled(_ image: CGImage, maxHeight: Int) -> CGImage {
        guard image.height > maxHeight else { return image }
        let scale = Double(maxHeight) / Double(image.height)
        let width = max(1, Int(Double(image.width) * scale))
        guard let context = CGContext(data: nil, width: width, height: maxHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: maxHeight))
        return context.makeImage() ?? image
    }

    // MARK: - Disk

    nonisolated private static func readDisk(_ key: String) -> CGImage? {
        // Decode from Data: a lazily decoded file URL breaks if the file goes.
        guard let data = try? Data(contentsOf: fileURL(key)),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    nonisolated private static func writeDisk(_ image: CGImage, key: String) {
        let url = fileURL(key)
        diskQueue.async {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Encoded in memory and written whole, so a reader never sees half a file.
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return }
            try? (data as Data).write(to: url, options: .atomic)
        }
    }

    /// Writes, deletes and the prune, in order.
    nonisolated static let diskQueue = DispatchQueue(label: "RecipeSnapshotCache.disk", qos: .utility)
    private static var pruned = false
    static let diskLimit = 600

    /// Once per launch: snapshots of recipes edited or deleted in earlier
    /// launches are never asked for again. Keep the newest `diskLimit`.
    static func pruneDiskOnce() {
        guard !pruned else { return }
        pruned = true
        let directory = directory
        let limit = diskLimit
        diskQueue.async {
            let keys: [URLResourceKey] = [.contentModificationDateKey]
            guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys),
                  files.count > limit else { return }
            let dated = files.map { url in
                (url, (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast)
            }
            for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(limit) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

/// Picks moments and builds snapshot requests for a set of recipes.
@MainActor enum RecipeSnapshotPlanner {
    /// Scenes to draw on: the run's video when asked and present, else the open project's.
    private struct ScenesMemo {
        var key: String
        var scenes: [SceneRecord]
        var candidates: [RecipeMoments.Candidate]?
    }
    /// Every poster of a shelf or gallery asks for the same scenes; plan once per change.
    private static var scenesMemo: ScenesMemo?

    private static func memoKey(source: RecipeSnapshotSource, runVideoIDs: Set<Int64>, store: AppStore) -> String {
        "\(revision(store))|\(source.rawValue)|\(runVideoIDs.sorted())"
    }

    /// What the candidates read besides the scenes: speakers' tags and who is hidden.
    private static func revision(_ store: AppStore) -> String {
        let people = store.people.map { "\($0.tag)\($0.hidden ? "-" : "")" }.joined(separator: ",")
        return "\(store.activeProfile.profileName)|\(store.activeProjectID ?? 0)|\(store.scenesVersion)|\(store.videosVersion)|\(people)"
    }

    static func scenes(source: RecipeSnapshotSource, runVideoIDs: Set<Int64>, store: AppStore) -> [SceneRecord] {
        let key = memoKey(source: source, runVideoIDs: runVideoIDs, store: store)
        if let memo = scenesMemo, memo.key == key { return memo.scenes }
        let scenes = planScenes(source: source, runVideoIDs: runVideoIDs, store: store)
        scenesMemo = ScenesMemo(key: key, scenes: scenes)
        return scenes
    }

    private static func planScenes(source: RecipeSnapshotSource, runVideoIDs: Set<Int64>, store: AppStore) -> [SceneRecord] {
        let usable = store.scenes.filter { !$0.excluded && !$0.ignored && !$0.isBRoll && $0.endTime > $0.startTime && $0.isPresent }
        if source == .run, !runVideoIDs.isEmpty {
            let run = usable.filter { runVideoIDs.contains($0.videoID) }
            if !run.isEmpty { return run }
        }
        return usable
    }

    static func candidates(_ scenes: [SceneRecord], store: AppStore) -> [RecipeMoments.Candidate] {
        // The memoized scenes' candidates are kept with them.
        if let memo = scenesMemo, memo.key.hasPrefix(revision(store) + "|"),
           memo.scenes.count == scenes.count, memo.scenes.elementsEqual(scenes, by: { $0.id == $1.id }) {
            if let candidates = memo.candidates { return candidates }
            let candidates = planCandidates(scenes, store: store)
            scenesMemo?.candidates = candidates
            return candidates
        }
        return planCandidates(scenes, store: store)
    }

    private static func planCandidates(_ scenes: [SceneRecord], store: AppStore) -> [RecipeMoments.Candidate] {
        let hashes = Dictionary(store.videos.map { ($0.id, $0.hash) }, uniquingKeysWith: { first, _ in first })
        let named = Set(store.people.filter { !$0.hidden }.map(\.tag))
        return scenes.prefix(400).map { scene in
            RecipeMoments.Candidate(videoID: scene.videoID, videoSyncID: hashes[scene.videoID].flatMap { $0.isEmpty ? nil : $0 },
                                    start: scene.startTime, end: scene.endTime, favorite: scene.favorite,
                                    score: scene.score ?? scene.excitement ?? 0,
                                    hasWords: scene.tags.contains { $0.lowercased().contains("talk") || $0.lowercased().contains("speech") || $0.lowercased().contains("interview") } || scene.narrative?.isEmpty == false,
                                    speakers: max(1, scene.tags.filter(named.contains).count),
                                    strikeTime: scene.tags.contains { $0.lowercased().contains("strike") || $0.lowercased().contains("knockdown") } ? (scene.startTime + scene.endTime) / 2 : nil)
        }
    }

    /// The moments a recipe shows: its saved ones when they are in `scenes`
    /// (so "This run's footage" keeps to the run), else picked from
    /// `scenes`. `seed` re-rolls.
    static func moments(for recipe: VideoRecipe, scenes: [SceneRecord], store: AppStore, seed: Int = 0,
                        preferSaved: Bool = true) -> [(RecipeMoment, SceneRecord)] {
        func scene(for moment: RecipeMoment) -> SceneRecord? {
            guard let videoID = localVideoID(for: moment, videos: store.videos) else { return nil }
            return scenes.first { $0.videoID == videoID && $0.startTime <= moment.time && moment.time <= $0.endTime }
        }
        if preferSaved, let saved = recipe.moments, !saved.isEmpty {
            let resolved = saved.compactMap { moment in scene(for: moment).map { (moment, $0) } }
            if resolved.count == saved.count { return resolved }
        }
        let picked = RecipeMoments.moments(for: recipe.settings, from: candidates(scenes, store: store), seed: seed)
        return picked.compactMap { moment in
            scenes.first { $0.videoID == moment.videoID && $0.startTime <= moment.time && moment.time <= $0.endTime }
                .map { (moment, $0) }
        }
    }

    /// A moment's video on this Mac. The sync id (content hash) decides when
    /// there is one; the local row id, which differs per Mac, only otherwise.
    static func localVideoID(for moment: RecipeMoment, videos: [VideoRecord]) -> Int64? {
        if let hash = moment.videoSyncID, !hash.isEmpty { return videos.first { $0.hash == hash }?.id }
        return moment.videoID.flatMap { id in videos.first { $0.id == id }?.id }
    }

    static func requests(for recipe: VideoRecipe, moments: [(RecipeMoment, SceneRecord)], store: AppStore) -> [RecipeSnapshotRequest] {
        let stamp = profileStamp(store.activeProfile)
        return moments.map { moment, scene in
            RecipeSnapshotRequest(recipe: recipe, moment: moment, scene: scene,
                                  key: RecipeSnapshotKey.make(recipe: recipe, moment: moment, path: scene.videoPath,
                                                              profileStamp: stamp + "|p\(store.activeProjectID ?? 0)",
                                                              attributes: fileAttributes),
                                  profileName: store.activeProfile.profileName, projectID: store.activeProjectID)
        }
    }

    /// Profile choices a poster draws (caption, tag and text styles, logo,
    /// accent, default format), so changing one renders the posters again.
    /// Memoized: posters ask for it on every redraw.
    /// The profile choices a poster draws, compared before anything is encoded.
    struct Styles: Equatable {
        var logoPath: String
        var accentColor: String
        var tagline: String
        var captions: CaptionStyle
        var captionStyles: [NamedCaptionStyle]?
        var textStyles: [NamedTextStyle]?
        var personCaptionStyles: [String: String]?
        var tagStyle: TagStyle?
        var tagStyles: [NamedTagStyle]?
        var defaultRenderSettings: RenderSettings

        init(_ profile: BrandProfile) {
            logoPath = profile.logoPath
            accentColor = profile.accentColor
            tagline = profile.tagline
            captions = profile.captions
            captionStyles = profile.captionStyles
            textStyles = profile.textStyles
            personCaptionStyles = profile.personCaptionStyles
            tagStyle = profile.tagStyle
            tagStyles = profile.tagStyles
            defaultRenderSettings = profile.defaultRenderSettings
        }
    }

    static func profileStamp(_ profile: BrandProfile) -> String {
        let styles = Styles(profile)
        if let memo = stampMemo, memo.profileName == profile.profileName, memo.styles == styles { return memo.stamp }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func json<T: Encodable>(_ value: T) -> String {
            (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        let parts = [profile.profileName, profile.logoPath, profile.accentColor, profile.tagline,
                     json(profile.captions), json(profile.captionStyles), json(profile.textStyles),
                     json(profile.personCaptionStyles), json(profile.tagStyle), json(profile.tagStyles),
                     json(profile.defaultRenderSettings)]
        let stamp = RecipeSnapshotKey.stableHash(parts.joined(separator: "|"))
        stampMemo = (profile.profileName, styles, stamp)
        return stamp
    }

    private static var stampMemo: (profileName: String, styles: Styles, stamp: String)?
    private static var attributeMemo: [String: (read: Date, attributes: [FileAttributeKey: Any]?)] = [:]

    /// File size and date for the cache key, read at most every few seconds
    /// per file: every poster redraw asks.
    static func fileAttributes(_ url: URL) -> [FileAttributeKey: Any]? {
        let now = Date()
        if let memo = attributeMemo[url.path], now.timeIntervalSince(memo.read) < 5 { return memo.attributes }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        attributeMemo[url.path] = (now, attributes)
        return attributes
    }
}
