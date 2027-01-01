import Foundation

/// What the library's working files take, and the ones that can go
/// (docs/Improvement-List-Plan.md, item 27). Paid voices and lip sync are
/// not among them: clearing those would mean paying again.
nonisolated enum StorageUse {
    enum Item: String, CaseIterable, Identifiable, Sendable {
        case renderPieces, pictures, sound, looks, movement
        var id: Self { self }

        /// The folder inside the library's working files.
        var folder: String {
            switch self {
            case .renderPieces: "render-segments"
            case .pictures: "thumbs"
            case .sound: "source-evidence"
            case .looks: "looks"
            case .movement: "fighter-poses"
            }
        }

        /// Only files with this ending count; nil is everything in the folder.
        var fileExtension: String? { self == .sound ? "wav" : nil }

        var title: String {
            switch self {
            case .renderPieces: "Finished pieces of reels"
            case .pictures: "Small pictures of videos"
            case .sound: "Sound copied out of videos"
            case .looks: "Samples of looks"
            case .movement: "Movement read from fights"
            }
        }

        /// What happens after clearing.
        var note: String {
            switch self {
            case .renderPieces: "The next export of a reel takes longer once."
            case .pictures, .looks: "Made again when you open the page."
            case .sound: "Read again from the video when needed."
            case .movement: "Scoring a fight again takes a few minutes longer."
            }
        }
    }

    /// Kept for good.
    static let paidFolders = ["dubs", "lip-sync"]

    struct Use: Equatable, Sendable {
        var bytes: [Item: Int64] = [:]
        var paid: Int64 = 0
        var clearable: Int64 { bytes.values.reduce(0, +) }
    }

    @concurrent
    static func measured(in cache: URL) async -> Use {
        var use = Use()
        for item in Item.allCases {
            use.bytes[item] = files(item, in: cache).reduce(0) { $0 + size($1) }
        }
        use.paid = paidFolders.reduce(0) { total, folder in
            total + files(in: cache.appendingPathComponent(folder, isDirectory: true), ending: nil).reduce(0) { $0 + size($1) }
        }
        return use
    }

    /// Deletes what `items` hold. Files written in the last minutes may be in
    /// use and stay.
    @concurrent
    static func clear(_ items: Set<Item>, in cache: URL, before: Date = Date(timeIntervalSinceNow: -300)) async {
        for item in Item.allCases where items.contains(item) {
            for file in files(item, in: cache) {
                let changed = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
                if let changed, changed < before { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    /// Time Machine need not copy what the app makes again by itself. The
    /// paid folders stay in the backup.
    @concurrent
    static func leaveOutOfBackups(in cache: URL) async {
        for item in Item.allCases {
            var folder = cache.appendingPathComponent(item.folder, isDirectory: true)
            guard FileManager.default.fileExists(atPath: folder.path) else { continue }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
    }

    private static func files(_ item: Item, in cache: URL) -> [URL] {
        files(in: cache.appendingPathComponent(item.folder, isDirectory: true), ending: item.fileExtension)
    }

    private static func files(in folder: URL, ending: String?) -> [URL] {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        return walk.compactMap { $0 as? URL }.filter { file in
            (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                && (ending == nil || file.pathExtension == ending)
        }
    }

    private static func size(_ file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
