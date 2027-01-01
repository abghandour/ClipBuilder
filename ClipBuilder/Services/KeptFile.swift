import Foundation
import Synchronization

/// JSON files that hold somebody's work. One that cannot be read is never
/// taken for an empty one and written over: it is set aside first, in
/// "Unreadable files" beside it, and the user is told.
nonisolated enum KeptFile {
    struct Problem: Equatable, Sendable {
        var name: String
        /// Where the old file is kept; nil when it could not even be copied.
        var keptAt: URL?

        var title: String { "\(name) could not be read" }
        var message: String {
            guard let keptAt else {
                return "Clip Builder leaves the file alone and saves nothing to it until it can be read again. Check that Clip Builder may open your Documents folder in System Settings › Privacy & Security, then open it again."
            }
            return "Clip Builder starts without it. The old file is kept as “\(keptAt.lastPathComponent)” in “\(folderName)”, so nothing is lost. Settings › General › Library Copies can go back to an earlier day."
        }
    }

    static let folderName = "Unreadable files"

    private struct State {
        var problems: [Problem] = []
        /// Files that exist but could not be opened at all.
        var closed: Set<String> = []
        var listener: (@Sendable (Problem) -> Void)?
    }
    private static let state = Mutex(State())

    /// Tells `listener` of every problem, those found before it listened too.
    static func listen(_ listener: @escaping @Sendable (Problem) -> Void) {
        let waiting = state.withLock { state in
            state.listener = listener
            defer { state.problems = [] }
            return state.problems
        }
        waiting.forEach(listener)
    }

    private static func report(_ problem: Problem) {
        let listener = state.withLock { state in
            if state.listener == nil { state.problems.append(problem) }
            return state.listener
        }
        listener?(problem)
    }

    /// The file's value, or nil when there is none or it cannot be read.
    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            setAside(url)
            return nil
        }
    }

    /// Writes unless an unreadable file is there that could not be kept.
    static func write(_ data: Data, to url: URL) throws {
        let isClosed = state.withLock { $0.closed.contains(url.path) }
        if isClosed, FileManager.default.fileExists(atPath: url.path) {
            setAside(url)
            guard !state.withLock({ $0.closed.contains(url.path) }) else {
                throw ScriptError.invalid("\(url.lastPathComponent) cannot be read, so it is not written over.")
            }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try write(JSONEncoder().encode(value), to: url)
    }

    /// Copies an unreadable file aside, once for the same contents. The file
    /// itself stays: the other channel's app may be able to read it.
    private static func setAside(_ url: URL) {
        let folder = url.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
        let stem = url.deletingPathExtension().lastPathComponent, files = FileManager.default
        let earlier = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(stem + " ") }
        if earlier.contains(where: { files.contentsEqual(atPath: $0.path, andPath: url.path) }) {
            _ = state.withLock { $0.closed.remove(url.path) }
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let kept = folder.appendingPathComponent("\(stem) \(formatter.string(from: Date()))-\(UUID().uuidString.prefix(4)).\(url.pathExtension)")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.copyItem(at: url, to: kept)
            _ = state.withLock { $0.closed.remove(url.path) }
            report(.init(name: url.lastPathComponent, keptAt: kept))
        } catch {
            if state.withLock({ $0.closed.insert(url.path).inserted }) { report(.init(name: url.lastPathComponent)) }
        }
    }
}

/// What a library remembers in files of its own, in the folder that also
/// holds its paid voices. They used to be one set beside all libraries.
nonisolated enum LibraryFiles {
    static func folder(database: URL) -> URL { database.deletingPathExtension() }

    /// The files that used to be shared.
    static let names = ["dub_line_edits.json", "dub_phrases.json", "dub_expressions.json", "dub_accepted.json",
                        "dub_overlay_texts.json", "nano_passage_checks.json"]

    /// The old shared file, for a library that was there while it was written.
    static func shared(_ name: String, database: URL) -> URL? {
        let shared = database.deletingLastPathComponent().appendingPathComponent(name), files = FileManager.default
        guard let written = try? files.attributesOfItem(atPath: shared.path)[.modificationDate] as? Date,
              let made = try? files.attributesOfItem(atPath: database.path)[.creationDate] as? Date, made <= written else { return nil }
        return shared
    }

    static func url(_ name: String, database: URL) -> URL {
        let url = folder(database: database).appendingPathComponent(name), files = FileManager.default
        guard !files.fileExists(atPath: url.path) else { return url }
        if let shared = shared(name, database: database) {
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? files.copyItem(at: shared, to: url)
        }
        return url
    }
}
