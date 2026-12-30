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
    /// A step of the recipe's preview (`RecipePreviewSteps`): `moment.time`
    /// is then the footage time of the step. Nil draws the busiest-moment still.
    var step: WizardPreviewComposite.StepDraw? = nil
    /// Options to draw with instead of the recipe's (Nano step 4: the
    /// reel's own settings and title); must be in `key`.
    var options: WizardOptions? = nil
    /// The stretch of the scene the reel plays (a Nano passage).
    var range: ClosedRange<Double>? = nil
    /// Kept in memory only, never read from or written to disk: the key
    /// holds this session's edit counters (Nano step 4), which start over
    /// at the next launch and would bring back a render of older words.
    var memoryOnly = false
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
    /// Every key made for a recipe, so `forget` can drop its memory and
    /// disk copies. Whether a key still renders is `pinned`/`ownerKeys`.
    private var recipeKeys: [String: Set<String>] = [:]
    /// The key the worker is reading or rendering now: its slot stays
    /// pending until the worker is done with it, so it is never queued twice.
    private var activeKey: String?
    /// The keys each step preview asks for now: a newer ask (an edit, a
    /// keystroke, Another Moment) or the preview closing drops the rest, so
    /// they stop rendering. Keys asked for without an owner (posters) are
    /// `pinned` and never dropped this way.
    private var ownerKeys: [String: Set<String>] = [:]
    private var pinned: Set<String> = []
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
    /// `urgent` puts these renders, in the order given, ahead of the queue
    /// (a step preview's current step, then its neighbours).
    /// `owner`: a step preview's id; its earlier keys that this batch does
    /// not hold any more are dropped (`release`).
    func request(_ requests: [RecipeSnapshotRequest], store: AppStore, urgent: Bool = false, owner: String? = nil) {
        // Another profile's posters are not wanted any more, in the queue or in memory.
        if profileName != store.activeProfile.profileName {
            profileName = store.activeProfile.profileName
            queue.removeAll()
            slots.removeAll()
            recipeKeys.removeAll()
            ownerKeys.removeAll()
            pinned.removeAll()
            // The worker's render is the old profile's; its slot is gone.
            activeKey = nil
        }
        if let owner {
            release(owner: owner, keeping: Set(requests.map(\.key)))
        } else {
            pinned.formUnion(requests.map(\.key))
        }
        // Another project's queued posters would look up this project's layouts.
        queue.removeAll { pending in
            guard pending.projectID != store.activeProjectID else { return false }
            slots[pending.key]?.pending = false
            return true
        }
        Self.pruneDiskOnce()
        var urgentBatch: [RecipeSnapshotRequest] = []
        for request in requests where request.profileName == store.activeProfile.profileName
            && request.projectID == store.activeProjectID {
            // A memory-only key (Nano step 4) is never forgotten by recipe:
            // its owner's asks govern it, and eviction drops its image.
            if !request.memoryOnly { recipeKeys[request.recipe.id, default: []].insert(request.key) }
            let slot = slot(request.key)
            if slot.failed, let failedAt = slot.failedAt, Date().timeIntervalSince(failedAt) > Self.retryAfter {
                slot.failed = false
                slot.failedAt = nil
            }
            if urgent, slot.pending, let index = queue.firstIndex(where: { $0.key == request.key }) {
                urgentBatch.append(queue.remove(at: index))
                continue
            }
            guard slot.image == nil, !slot.failed, !slot.pending else { continue }
            slot.pending = true
            if urgent { urgentBatch.append(request) } else { queue.append(request) }
        }
        queue.insert(contentsOf: urgentBatch, at: 0)
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { [weak self, weak store] in
            while let self, let store, !self.queue.isEmpty {
                let next = self.queue.removeFirst()
                let key = next.key
                // Forgotten or dropped with its profile: nothing to draw into.
                guard let activeSlot = self.slots[key] else { continue }
                // Already drawn (a copy queued before it landed): nothing to do.
                if activeSlot.image != nil {
                    activeSlot.pending = self.queue.contains { $0.key == key }
                    continue
                }
                // Failed meanwhile: it waits for `retryAfter`, as `request` does.
                if activeSlot.failed {
                    activeSlot.pending = self.queue.contains { $0.key == key }
                    continue
                }
                activeSlot.pending = true
                // Still wanted: the recipe not forgotten, a preview or poster
                // still asking, the same profile and project open.
                var lost = false
                let wanted: @MainActor () -> Bool = { [weak self, weak store] in
                    guard let self, let store else { return false }
                    let still = (next.memoryOnly || self.recipeKeys[next.recipe.id]?.contains(key) == true)
                        && self.isAsked(key)
                        && store.activeProfile.profileName == next.profileName
                        && store.activeProjectID == next.projectID
                    if !still { lost = true }
                    return still
                }
                guard wanted() else { self.slots[key]?.pending = false; continue }
                self.activeKey = key
                let memoryOnly = next.memoryOnly
                var image = memoryOnly ? nil : await Task.detached(priority: .utility) { Self.readDisk(key) }.value
                var fromDisk = image != nil
                if image == nil, wanted() {
                    image = await Self.render(next, store: store, wanted: wanted)
                    fromDisk = false
                }
                if self.activeKey == key { self.activeKey = nil }
                // Forgotten while rendering, or the profile or project changed
                // under it: keep nothing, and never bring a dropped slot back.
                // A slot made again for the key meanwhile (a re-added starter,
                // a profile switched away and back) is a new ask, queued on its
                // own; this render never marks it drawn or failed.
                guard let slot = self.slots[key], slot === activeSlot else { continue }
                guard wanted() else { slot.pending = false; continue }
                if let image {
                    slot.pending = false
                    slot.image = image
                    slot.failed = false
                    slot.failedAt = nil
                    if !fromDisk, !memoryOnly { Self.writeDisk(image, key: key) }
                } else if lost {
                    // Dropped mid-render and asked for again before it
                    // stopped: not a failure, draw it again first.
                    self.queue.insert(next, at: 0)
                } else {
                    slot.pending = false
                    slot.failed = true
                    slot.failedAt = Date()
                }
            }
            self?.worker = nil
        }
    }

    /// A poster or a step preview still asks for `key`.
    private func isAsked(_ key: String) -> Bool {
        pinned.contains(key) || ownerKeys.values.contains { $0.contains(key) }
    }

    /// A step preview's keys not in `keeping` are no longer wanted: out of
    /// the queue, and a render in flight stops (its `wanted` turns false).
    /// Keys another owner or a poster still asks for stay. Memory and disk
    /// copies already made are kept.
    func release(owner: String, keeping: Set<String> = []) {
        let previous = ownerKeys[owner] ?? []
        if keeping.isEmpty { ownerKeys.removeValue(forKey: owner) } else { ownerKeys[owner] = keeping }
        let others = ownerKeys.values.reduce(into: pinned) { $0.formUnion($1) }
        let dropped = previous.subtracting(keeping).subtracting(others)
        guard !dropped.isEmpty else { return }
        // `recipeKeys` keeps them, so `forget` still finds their copies.
        queue.removeAll { dropped.contains($0.key) }
        // The worker's own key stays pending until the worker lets it go.
        for key in dropped where key != activeKey && slots[key]?.image == nil {
            slots[key]?.pending = false
        }
    }

    /// Drop a deleted or updated recipe's posters from memory and disk.
    func forget(recipeID: String) {
        let keys = recipeKeys.removeValue(forKey: recipeID) ?? []
        for key in keys { slots.removeValue(forKey: key) }
        // The worker's render of a forgotten key lands nowhere (its slot is gone).
        if let activeKey, keys.contains(activeKey) { self.activeKey = nil }
        pinned.subtract(keys)
        for owner in Array(ownerKeys.keys) {
            ownerKeys[owner]?.subtract(keys)
            if ownerKeys[owner]?.isEmpty == true { ownerKeys.removeValue(forKey: owner) }
        }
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
        // A recipe's step reads its options as its plan did.
        var options = request.options ?? {
            let options = RecipeOptions.options(request.recipe.settings, profile: profile)
            return request.step == nil ? options : RecipePreviewSteps.recipeOptions(options, settings: request.recipe.settings)
        }()
        // Layouts look up their footage in the open project only.
        options.projectID = request.projectID
        // A preview is the original reel: its captions are in the language
        // spoken in the video, never a dub's (a dub is a version of its own).
        options.dubLanguage = nil
        options.dubLanguages = nil
        var step = request.step
        if step?.shows.contains(.bRoll) == true, let broll = bRollStillScene(store: store) {
            // A frame of the profile's own B-roll; the dimmed label otherwise.
            step?.bRollFrame = await store.thumbnails.thumbnail(for: broll.videoURL, at: (broll.startTime + broll.endTime) / 2,
                                                                 maxDimension: 640)
            guard wanted() else { return nil }
        }
        if let path = step?.bumperPath {
            let seconds = store.bumpers.first { $0.path == path }?.duration ?? 0
            // Late enough for its words to be up, before it fades out.
            step?.bumperFrame = await store.thumbnails.thumbnail(for: URL(fileURLWithPath: path), at: seconds * 0.7, maxDimension: 640)
            guard wanted() else { return nil }
        }
        let model = WizardPreviewModel(thumbnails: store.thumbnails)
        model.setScenes([request.scene])
        await model.loadScene(request.scene, database: store.database, people: store.people,
                              language: options.previewCaptionLanguage, tagStyleID: options.nameTagStyleID,
                              profile: profile, options: options, range: request.range, time: request.moment.time)
        guard wanted(), let scene = model.scene, model.isSceneCurrent else { return nil }
        // A step shows whoever is talking, as the reel does; the still shows every speaker.
        let speakers = step == nil ? Set(scene.roster.keys.filter { scene.speakingPeople.contains($0) }) : []
        var key = PreviewKey(options: options, scene: request.scene, profile: profile,
                             contentRevision: model.contentRevision, overlayTexts: options.fixedOverlayTexts ?? [],
                             time: request.moment.time, shownSpeakers: speakers)
        key.step = request.key
        model.update(key: key) {
            .init(scene: scene, options: options, profile: profile, templates: model.templates,
                  frameData: Data(), shownSpeakers: speakers.isEmpty ? nil : speakers, step: step)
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

    /// The profile's B-roll scene a B-roll step shows: a favourite first,
    /// then the best scored, in the open project's footage on this Mac.
    private static func bRollStillScene(store: AppStore) -> SceneRecord? {
        store.scenes.filter { $0.isBRoll && !$0.excluded && !$0.ignored && $0.isPresent && $0.endTime > $0.startTime }
            .min { lhs, rhs in
                if lhs.favorite != rhs.favorite { return lhs.favorite }
                if (lhs.score ?? 0) != (rhs.score ?? 0) { return (lhs.score ?? 0) > (rhs.score ?? 0) }
                return lhs.id < rhs.id
            }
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

    /// A run video with no scenes (Talking Head) stands in as one whole-video scene.
    private static func planScenes(source: RecipeSnapshotSource, runVideoIDs: Set<Int64>, store: AppStore) -> [SceneRecord] {
        RecipeSnapshotScenes.plan(scenes: store.scenes, videos: store.videos, runOnly: source == .run,
                                  runVideoIDs: runVideoIDs)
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
        if preferSaved, let saved = recipe.moments, let anchor = saved.first {
            // The first moment is the anchor (steps, cards); an older recipe's
            // other moments may be gone from this Mac without losing it.
            let resolved = saved.compactMap { moment in scene(for: moment).map { (moment, $0) } }
            if resolved.first?.0 == anchor { return resolved }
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

    /// One request per step of a recipe's preview, on footage from `anchor`
    /// on: each step draws the anchor's time plus its reel time, or the
    /// step's own `footage`, kept in its scene (one of `scenes`, else the
    /// anchor's). The key adds the step's time and elements to the poster's;
    /// the plan's template stamp renders again when a template is edited.
    static func stepRequests(for recipe: VideoRecipe, anchor: (RecipeMoment, SceneRecord), plan: RecipeStepPlan,
                             scenes: [SceneRecord] = [], store: AppStore) -> [RecipeSnapshotRequest] {
        let (moment, anchorScene) = anchor
        let stamp = profileStamp(store.activeProfile) + "|p\(store.activeProjectID ?? 0)"
        let base = RecipeSnapshotKey.make(recipe: recipe, moment: moment, path: anchorScene.videoPath,
                                          profileStamp: stamp, attributes: fileAttributes)
        return plan.steps.map { step in
            let scene = step.footage.flatMap { time in
                scenes.first { $0.videoID == anchorScene.videoID && $0.startTime <= time && time <= $0.endTime }
            } ?? anchorScene
            var at = moment
            at.time = step.footage.map { min(max($0, scene.startTime), max(scene.startTime, scene.endTime - 0.05)) }
                ?? RecipePreviewSteps.footageTime(anchor: moment.time, reelTime: max(0, step.time - plan.lead),
                                                  sceneStart: scene.startTime, sceneEnd: scene.endTime)
            // The footage time drawn and the scene's bounds: a trimmed scene clamps elsewhere.
            let suffix = RecipeSnapshotKey.stableHash([step.key, "\(plan.length)", plan.templateStamp, plan.bumper(for: step) ?? "",
                String(format: "%.2f|%.2f|%.2f", at.time, scene.startTime, scene.endTime)].joined(separator: "|"))
            return RecipeSnapshotRequest(recipe: recipe, moment: at, scene: scene, key: base + "-s" + suffix,
                                         profileName: store.activeProfile.profileName, projectID: store.activeProjectID,
                                         step: plan.draw(step))
        }
    }

    /// The step plan off the main actor: it reads the overlay templates.
    /// `length` nil is the recipe's target (else 30 s); `firstClip` nil is
    /// the pacing's first cut, else the whole reel.
    /// `hasHeadline` false: the reel's title is empty, so no headline card.
    /// `cuts` nil: the pacing's cuts when it sets a cadence (a reel's
    /// passages are given as their joins).
    /// `place` and `speech` nil: the elements' own steps (a card's still);
    /// given, the looks the footage really has (`RecipePreviewLooks`).
    nonisolated static func plannedSteps(options: WizardOptions, profile: BrandProfile, length: Double?,
                                         firstClip: Double?, hasHeadline: Bool = true, cuts: [Double]? = nil,
                                         bumpers: RecipeStepPlan.Bumpers = .init(),
                                         place: RecipePreviewLooks.Place? = nil,
                                         speech: RecipePreviewLooks.Speech = .init()) async -> RecipeStepPlan {
        await Task.detached(priority: .userInitiated) {
            let length = length ?? RecipePreviewSteps.length(options: options)
            let templates = OverlayTemplateStore.list()
            var context = RecipePreviewSteps.Context(options: options, profile: profile, templates: templates,
                                                     firstClip: firstClip ?? options.pacing.interval(at: 0),
                                                     hasHeadline: hasHeadline,
                                                     cuts: cuts ?? RecipePreviewSteps.pacingCuts(options.pacing, length: length))
            context.intro = bumpers.intro?.duration ?? 0
            context.outro = bumpers.outro?.duration ?? 0
            var steps = RecipePreviewSteps.steps(options: options, length: length, context: context)
            if let place {
                steps = RecipePreviewLooks.looks(steps: steps, lead: context.intro, place: place, speech: speech,
                                                 changes: RecipeStepPlan.changes(options: options, profile: profile))
            }
            return RecipeStepPlan(steps: steps, length: length,
                                  templateStamp: RecipeStepPlan.templateStamp(options: options, templates: templates),
                                  lead: context.intro,
                                  overlayLength: RecipePreviewSteps.overlayLength(length: length, makesEndCard: context.makesEndCard,
                                                                                  bumpers: context.intro + context.outro),
                                  bumpers: bumpers)
        }.value
    }

    /// A recipe's steps, from its settings over the profile's defaults, read
    /// as a recipe preview (`RecipePreviewSteps.recipeOptions`).
    /// `manualBRoll`: the wizard adds no automatic cutaways (Nano).
    nonisolated static func plannedSteps(settings: [String: JSONSetting], profile: BrandProfile, manualBRoll: Bool = false,
                                         library: [BumperAsset] = [], place: RecipePreviewLooks.Place? = nil,
                                         speech: RecipePreviewLooks.Speech = .init()) async -> RecipeStepPlan {
        let options = await Task.detached(priority: .userInitiated) {
            var options = RecipePreviewSteps.recipeOptions(RecipeOptions.options(settings, profile: profile), settings: settings)
            // Nano: no B-roll at all, as `NanoSettings.options` runs it.
            if manualBRoll { options.manualBRoll = true; options.useBRoll = false }
            return options
        }.value
        return await plannedSteps(options: options, profile: profile, length: nil, firstClip: nil,
                                  bumpers: .init(options: options, settings: settings, library: library),
                                  place: place, speech: speech)
    }

    /// What is said in a video, read once until its words or speakers change.
    static func speech(videoID: Int64, store: AppStore) async -> RecipePreviewLooks.Speech {
        let key = "\(store.profileGeneration)|\(videoID)|\(store.transcriptCountsVersion)|\(store.transcriptReviewsVersion)|\(store.videoPeopleVersion)|\(store.peopleVersion)"
        if let memo = speechMemo, memo.key == key { return memo.speech }
        guard let database = store.database else { return .init() }
        let read = await store.speakerTurns(videoID: videoID)
        let rows = (try? await database.fetchTranscripts(videoID: videoID)) ?? []
        var names: [String: String] = [:]
        for person in read.roster where !person.name.isEmpty { names[person.key] = person.name }
        for person in store.people { names[person.key] = person.displayName }
        let speech = await Task.detached(priority: .userInitiated) { [names] in
            RecipePreviewLooks.speech(rows: rows, turns: DubPlanning.namingTurns(read.turns, roster: read.roster),
                                      names: names.compactMapValues { $0.split(separator: " ").first.map(String.init) })
        }.value
        speechMemo = (key, speech)
        return speech
    }
    private static var speechMemo: (key: String, speech: RecipePreviewLooks.Speech)?

    /// Step requests for a reel already cut into passages (Nano step 4):
    /// reel time walks the passages in order, drawn with the reel's options.
    static func stepRequests(passages: [ClosedRange<Double>], scene: SceneRecord, options: WizardOptions,
                             recipeID: String, plan: RecipeStepPlan, headline: String?, contentStamp: String = "",
                             store: AppStore) -> [RecipeSnapshotRequest] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let optionsText = (try? encoder.encode(options)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let info = fileAttributes(URL(fileURLWithPath: scene.videoPath))
        let size = (info?[.size] as? NSNumber)?.int64Value ?? -1
        let modified = (info?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let stamp = profileStamp(store.activeProfile) + "|p\(store.activeProjectID ?? 0)"
        let recipe = VideoRecipe(id: recipeID, name: "Preview", settings: [:])
        return plan.steps.compactMap { step in
            guard let place = RecipePreviewSteps.passageTime(reelTime: max(0, step.time - plan.lead), passages: passages) else { return nil }
            let passage = passages[place.index]
            var passageScene = scene
            passageScene.startTime = passage.lowerBound
            passageScene.endTime = passage.upperBound
            let key = RecipeSnapshotKey.stableHash([optionsText, scene.videoPath, "\(size)", String(format: "%.0f", modified),
                stamp, "\(passage)", String(format: "%.2f", place.time), step.key, "\(plan.length)", headline ?? "",
                plan.templateStamp, contentStamp, plan.bumper(for: step) ?? ""]
                .joined(separator: "|"))
            return RecipeSnapshotRequest(recipe: recipe,
                                         moment: RecipeMoment(videoSyncID: nil, videoID: scene.videoID, time: place.time, role: "hook"),
                                         scene: passageScene, key: "n" + key,
                                         profileName: store.activeProfile.profileName, projectID: store.activeProjectID,
                                         step: plan.draw(step, headline: headline),
                                         options: options, range: passage, memoryOnly: true)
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
        /// Drawn on the headline and end card; the Instagram handle also
        /// decides whether there is an end card.
        var brandName: String
        var instagramHandle: String
        /// The first cut's length times the name tag.
        var defaultPacing: EditPacing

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
            brandName = profile.brandName
            instagramHandle = profile.socials["instagram"]?.handle ?? ""
            defaultPacing = profile.defaultPacing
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
                     json(profile.defaultRenderSettings), profile.brandName, styles.instagramHandle,
                     json(profile.defaultPacing)]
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

/// A recipe preview's steps as planned off the main actor, with what the
/// plan read from disk that the renders depend on.
nonisolated struct RecipeStepPlan: Sendable {
    var steps: [RecipePreviewSteps.Step]
    var length: Double
    /// The fixed overlay's and watermark's template content, hashed: an
    /// edited template changes the step keys.
    var templateStamp: String
    /// The opening clip's length: the footage starts after it.
    var lead = 0.0
    /// What the overlays are laid over: bumpers, reel and end card.
    var overlayLength = 0.0
    var bumpers = Bumpers()

    /// The opening and closing clips the render adds.
    struct Bumpers: Equatable, Sendable {
        var intro: BumperAsset?
        var outro: BumperAsset?

        init() {}

        /// As `BumperPlanner` picks them: the chosen clip, else one made for
        /// the place (the render draws lots; a preview takes the first).
        /// `settings`: a recipe names its clips by their library path.
        init(options: WizardOptions, settings: [String: JSONSetting] = [:], library: [BumperAsset]) {
            func pick(_ on: Bool, _ placement: BumperPlacement, path: String?, key: String) -> BumperAsset? {
                guard on else { return nil }
                let eligible = library.filter { $0.placements.contains(placement) && ($0.duration ?? 0).isFinite && ($0.duration ?? 0) > 0 }
                let chosen = settings[key]?.string
                return eligible.first { $0.path == path } ?? eligible.first { $0.libraryPath == chosen } ?? eligible.first
            }
            intro = pick(options.includeIntroBumper, .intro, path: options.introBumperPath, key: "introBumperLibraryPath")
            outro = pick(options.includeOutroBumper, .outro, path: options.outroBumperPath, key: "outroBumperLibraryPath")
        }
    }

    func bumper(for step: RecipePreviewSteps.Step) -> String? {
        step.shows.contains(.intro) ? bumpers.intro?.path : step.shows.contains(.outro) ? bumpers.outro?.path : nil
    }

    func draw(_ step: RecipePreviewSteps.Step, headline: String? = nil) -> WizardPreviewComposite.StepDraw {
        .init(reelTime: step.time, reelLength: length, shows: step.shows, headline: headline, overlayLength: overlayLength,
              bumperPath: bumper(for: step))
    }

    /// Whether the picture changes with who is speaking.
    static func changes(options: WizardOptions, profile: BrandProfile) -> RecipePreviewLooks.Changes {
        let subject = options.requestedFraming.subject
        let captions = options.addCaptions && (profile.captionStyle(id: options.captionStyleID).resolvedSpeakerColors
            || !profile.speakerCaptionStyles(runStyleID: options.captionStyleID).isEmpty
            || options.speakerCaptionStyles?.isEmpty == false || options.speakerCaptionPositions?.isEmpty == false)
        // A layout keeps everyone on screen, tags included.
        let tags = options.usesNameTags && subject != .layout
        return .init(bySpeaker: subject == .speakerFocus || captions || tags, nameTags: tags)
    }

    static func templateStamp(options: WizardOptions, templates: [OverlayTemplate]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let names = [options.fixedOverlayTemplate, options.watermarkOverlayTemplate, options.headlineOverlayTemplate].compactMap { $0 }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return "" }
        let parts = names.map { name -> String in
            guard let template = templates.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return name + "=" }
            return name + "=" + ((try? encoder.encode(template.composition)).map { String(decoding: $0, as: UTF8.self) } ?? "")
        }
        return RecipeSnapshotKey.stableHash(parts.joined(separator: "|"))
    }
}
