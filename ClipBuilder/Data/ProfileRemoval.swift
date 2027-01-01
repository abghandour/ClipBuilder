import Foundation

/// Deleting a profile moves its files to the Trash as one folder, its
/// paid voices with them, so a mistake can be taken back.
nonisolated enum ProfileRemoval {
    static func trash(profile: URL, library: URL,
                      discard: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let files = FileManager.default, name = profile.deletingPathExtension().lastPathComponent
        let folder = library.deletingLastPathComponent().appendingPathComponent(".deleting-" + UUID().uuidString, isDirectory: true)
            .appendingPathComponent("\(name) (Clip Builder profile)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder.deletingLastPathComponent()) }
        // The profile last: until it has moved, the profile is still listed.
        let parts = [library, URL(fileURLWithPath: library.path + "-wal"), URL(fileURLWithPath: library.path + "-shm"),
                     LibraryFiles.folder(database: library), profile]
        var moved: [(from: URL, to: URL)] = []
        do {
            for part in parts where files.fileExists(atPath: part.path) {
                let target = folder.appendingPathComponent(part.lastPathComponent)
                try files.moveItem(at: part, to: target)
                moved.append((part, target))
            }
            try discard(folder)
        } catch {
            for (from, to) in moved.reversed() { try? files.moveItem(at: to, to: from) }
            throw error
        }
    }
}
