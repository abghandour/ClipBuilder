import Foundation
import Synchronization

/// An overlay design: any number of text and image items, each with its own
/// look, position, and timing window relative to the composition's start.
nonisolated struct OverlayComposition: Codable, Sendable, Equatable {
    var texts: [TextOverlayItem] = []
    var images: [ImageOverlayItem] = []
    /// Set when the Overlay Wizard extracted this design from a reference
    /// frame — the model that did it; nil for hand-built templates.
    var provenance: AIProvenance? = nil

    var isEmpty: Bool { texts.isEmpty && images.isEmpty }

    /// Play length: the latest bounded item end. Unbounded items adopt this
    /// (or the clip window, when the Wizard applies the template) — with a
    /// 3s floor so an all-unbounded composition still has a length.
    var duration: Double {
        let bounded = (texts.filter { !$0.unbounded } .map(\.endTime)
            + images.filter { !$0.unbounded }.map(\.endTime)).max() ?? 0
        let hasUnbounded = texts.contains(where: \.unbounded) || images.contains(where: \.unbounded)
        return hasUnbounded ? max(bounded, 3) : bounded
    }

    init(texts: [TextOverlayItem] = [], images: [ImageOverlayItem] = []) {
        self.texts = texts
        self.images = images
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        texts = try container.decodeIfPresent([TextOverlayItem].self, forKey: .texts) ?? []
        images = try container.decodeIfPresent([ImageOverlayItem].self, forKey: .images) ?? []
        provenance = try container.decodeIfPresent(AIProvenance.self, forKey: .provenance)
    }

    enum CodingKeys: String, CodingKey { case texts, images, provenance }
}

/// One saved overlay design. Identity is the file name (like brand
/// profiles): `~/Documents/ClipBuilder/assets/overlays/<name>.json` holds an
/// OverlayComposition, so templates are Finder-visible and shared across
/// profiles like the other asset libraries.
nonisolated struct OverlayTemplate: Identifiable, Equatable, Sendable {
    var name: String
    var composition: OverlayComposition

    var id: String { name }
}

/// Loads, saves, and enumerates overlay templates. The Builder inserts them
/// at the playhead; the AI Wizard offers them to the model alongside the
/// built-in WizardTextStyle palette.
nonisolated enum OverlayTemplateStore {
    private struct ListingCache {
        var fingerprint: [String] = []
        var templates: [OverlayTemplate] = []
        var checkedAt: TimeInterval = 0
        /// A listing has been read; until then every caller reads one.
        var hasListing = false
        /// A save, rename or delete happened here: the next read is
        /// synchronous so the caller sees its own change.
        var mustRead = true
        var refreshing = false
        /// Bumped by `invalidateCache`; a background scan that started
        /// before a change does not overwrite it.
        var revision = 0
    }

    private static let listingCache = Mutex(ListingCache())
    private static let recheckInterval: TimeInterval = 2

    static func invalidateCache() {
        listingCache.withLock {
            $0.checkedAt = 0
            $0.mustRead = true
            $0.revision &+= 1
        }
        // The next read scans synchronously and skips `refreshListing`'s
        // publish: views keyed on the catalog (recipe posters and step
        // previews) learn of the save, rename or delete here.
        AssetCatalogChanges.publish()
    }
    static var directory: URL {
        ProfileStore.profilesDirectory.appendingPathComponent("assets/overlays", isDirectory: true)
    }

    static func templateURL(name: String) -> URL {
        directory.appendingPathComponent(ProfileStore.sanitize(name) + ".json")
    }

    /// The saved templates. Views call this from `body`; on the main thread
    /// the periodic recheck of the folder runs in the background and
    /// returns the last listing meanwhile (`AssetCatalogChanges` redraws
    /// the views when it changed), as `ScreenCropStore.list()` does.
    static func list() -> [OverlayTemplate] {
        withBuiltIns(savedList())
    }

    // MARK: - Built-in templates

    static let talkingHeadTitleName = "Talking Head Title"

    /// Designs that come with Clip Builder. They are code, not files: they
    /// cannot be renamed or deleted, and a saved template of the same name
    /// (an edited copy) takes their place.
    static var builtIn: [OverlayTemplate] {
        [OverlayTemplate(name: talkingHeadTitleName, composition: talkingHeadTitle)]
    }

    /// One centred all-caps line at two thirds of the height for the first
    /// 3.5 s, written by the AI from what is said.
    private static var talkingHeadTitle: OverlayComposition {
        var title = TextOverlayItem(text: "O'MALLEY'S $200 MILLION ENVY!", startTime: 0, endTime: 3.5)
        title.isDynamic = true
        title.hint = "a 3–7 word all-caps hook that names who and the stake, from what is said"
        title.fontfamily = "HelveticaNeue-CondensedBlack"
        title.fontsize = 84
        title.fontcolor = "#ffffff"
        title.bold = true
        title.boxOpacity = 0
        title.shadowOpacity = 0.6
        title.xFrac = 0.5
        title.yFrac = 0.67
        title.wFrac = 0.86
        title.hFrac = 0.1
        title.alignment = "center"
        title.transIn = "fade"
        title.transOut = "fade"
        return OverlayComposition(texts: [title])
    }

    /// A built-in that no saved template of the same name replaces.
    static func isBuiltIn(_ name: String) -> Bool {
        builtIn.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            && !savedList().contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The saved templates with the built-ins they do not replace, by name.
    static func withBuiltIns(_ saved: [OverlayTemplate]) -> [OverlayTemplate] {
        let extra = builtIn.filter { design in
            !saved.contains { $0.name.caseInsensitiveCompare(design.name) == .orderedSame }
        }
        guard !extra.isEmpty else { return saved }
        return (saved + extra).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The templates saved as files, without the built-ins.
    static func savedList() -> [OverlayTemplate] {
        AssetCatalogChanges.observe()
        let now = Date.timeIntervalSinceReferenceDate
        if let cached = listingCache.withLock({ cache -> [OverlayTemplate]? in
            now - cache.checkedAt < recheckInterval ? cache.templates : nil
        }) { return cached }
        if Thread.isMainThread {
            let state = listingCache.withLock { cache -> (launch: Bool, revision: Int, templates: [OverlayTemplate])? in
                guard cache.hasListing, !cache.mustRead else { return nil }
                let launch = !cache.refreshing
                cache.refreshing = true
                return (launch, cache.revision, cache.templates)
            }
            if let state {
                if state.launch { Task { await refreshListing(revision: state.revision) } }
                return state.templates
            }
        }
        return scanListing(revision: listingCache.withLock { $0.revision }).templates
    }

    @concurrent
    private static func refreshListing(revision: Int) async {
        let changed = scanListing(revision: revision).changed
        listingCache.withLock { $0.refreshing = false }
        if changed { AssetCatalogChanges.publish() }
    }

    private static func scanListing(revision: Int) -> (templates: [OverlayTemplate], changed: Bool) {
        let now = Date.timeIntervalSinceReferenceDate
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]))?.filter { $0.pathExtension.lowercased() == "json" } ?? []
        let fingerprint = files.map { url in
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?
                .timeIntervalSinceReferenceDate ?? 0
            return "\(url.lastPathComponent)|\(modified)"
        }.sorted()
        if let cached = listingCache.withLock({ cache -> [OverlayTemplate]? in
            guard cache.hasListing, cache.fingerprint == fingerprint else { return nil }
            if cache.revision == revision {
                cache.checkedAt = now
                cache.mustRead = false
            }
            return cache.templates
        }) { return (cached, false) }
        let result: [OverlayTemplate] = files
            .compactMap { url in
                guard let composition = loadComposition(at: url) else { return nil }
                return OverlayTemplate(name: url.deletingPathExtension().lastPathComponent,
                                       composition: composition)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        listingCache.withLock {
            guard $0.revision == revision else { return }
            $0.fingerprint = fingerprint
            $0.templates = result
            $0.checkedAt = now
            $0.hasListing = true
            $0.mustRead = false
        }
        return (result, true)
    }

    /// Current format is {"texts": [...], "images": [...]}; files from before
    /// compositions hold a single bare TextOverlayItem and migrate on read.
    private static func loadComposition(at url: URL) -> OverlayComposition? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["texts"] != nil || object["images"] != nil {
            return try? JSONDecoder().decode(OverlayComposition.self, from: data)
        }
        guard var item = try? JSONDecoder().decode(TextOverlayItem.self, from: data) else { return nil }
        // A legacy template's one text was the AI-replaceable headline.
        item.isDynamic = true
        return OverlayComposition(texts: [item])
    }

    /// Case-insensitive lookup used when resolving a wizard plan's style name.
    static func composition(named name: String?) -> OverlayComposition? {
        guard let name, !name.isEmpty else { return nil }
        return list().first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.composition
    }

    static func save(_ template: OverlayTemplate) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(template.composition).write(to: templateURL(name: template.name), options: .atomic)
        invalidateCache()
    }

    /// Returns the final (sanitized) name.
    static func rename(_ name: String, to newName: String) throws -> String {
        guard !isBuiltIn(name) else { throw BuiltInError.builtIn(name) }
        let sanitized = ProfileStore.sanitize(newName)
        let current = ProfileStore.sanitize(name)
        guard sanitized != current else { return name }
        let source = templateURL(name: name)
        let destination = templateURL(name: sanitized)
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
        invalidateCache()
        return sanitized
    }

    static func delete(name: String) throws {
        guard !isBuiltIn(name) else { throw BuiltInError.builtIn(name) }
        try FileManager.default.trashItem(at: templateURL(name: name), resultingItemURL: nil)
        invalidateCache()
    }

    enum BuiltInError: LocalizedError {
        case builtIn(String)
        var errorDescription: String? {
            switch self {
            case .builtIn(let name): "“\(name)” comes with Clip Builder and can't be renamed or deleted. Duplicate it to make your own."
            }
        }
    }

    /// "Name", "Name 2", "Name 3", … whichever is free. A built-in's name is taken.
    static func uniqueName(base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespaces)
        let candidate = trimmed.isEmpty ? "Template" : trimmed
        func taken(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: templateURL(name: name).path)
                || builtIn.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard taken(candidate) else { return candidate }
        var counter = 2
        while taken("\(candidate) \(counter)") {
            counter += 1
        }
        return "\(candidate) \(counter)"
    }
}
