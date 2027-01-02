import Foundation

/// Whole copies of a library, one a day, so a broken file or something
/// deleted by mistake can be taken back. Each is a folder in
/// `data/db-backups/<library>` with the database, the profile, the settings
/// and the library's own files. Paid voices and lip syncs are not copied:
/// going back leaves them where they are.
nonisolated enum LibraryCopies {
    struct Copy: Identifiable, Equatable, Sendable {
        var url: URL
        var date: Date
        var bytes: Int64
        /// What it was made before ("before going back"), nil for a daily one.
        var reason: String?
        var id: String { url.path }
    }

    static let kept = 7
    static let libraryName = "library.db", profileName = "profile.json", settingsName = "settings.json", filesName = "files"

    struct Damaged: LocalizedError {
        var found: String
        var errorDescription: String? { "The library is damaged (\(found))." }
    }

    /// Where a library's copies are; nil for one that is not in `profiles_db`.
    static func folder(for library: URL) -> URL? {
        Database.defaultBackupFolder(for: library)?
            .appendingPathComponent(library.deletingPathExtension().lastPathComponent, isDirectory: true)
    }

    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        return formatter
    }

    static func all(in folder: URL) -> [Copy] {
        let formatter = formatter(), files = FileManager.default
        return ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap { url in
            let name = url.lastPathComponent
            guard name.count >= 17, let date = formatter.date(from: String(name.prefix(17))),
                  files.fileExists(atPath: url.appendingPathComponent(libraryName).path) else { return nil }
            let reason = name.dropFirst(17).trimmingCharacters(in: .whitespaces)
            return Copy(url: url, date: date, bytes: size(of: url), reason: reason.isEmpty ? nil : reason)
        }.sorted { $0.date > $1.date }
    }

    private static func size(of folder: URL) -> Int64 {
        let files = FileManager.default
        return (files.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []).reduce(0) { total, name in
            total + (((try? files.attributesOfItem(atPath: folder.appendingPathComponent(name).path))?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    static func isDue(_ copies: [Copy], now: Date = Date(), calendar: Calendar = .current) -> Bool {
        !copies.contains { calendar.isDate($0.date, inSameDayAs: now) }
    }

    /// The copies no longer kept: today's all stay, then the last of each of
    /// the days before, seven days in all.
    static func outdated(_ copies: [Copy], now: Date = Date(), calendar: Calendar = .current) -> [Copy] {
        var days: [Date] = []
        return copies.sorted { $0.date > $1.date }.filter { copy in
            let day = calendar.startOfDay(for: copy.date)
            if day == calendar.startOfDay(for: now) {
                if !days.contains(day) { days.append(day) }
                return false
            }
            guard !days.contains(day) else { return true }
            days.append(day)
            return days.count > kept
        }
    }

    /// SQLite makes an empty library of a path that has none.
    static func requireLibrary(_ library: URL) throws {
        let missing = ScriptError.invalid("There is no library at \(library.path).")
        guard FileManager.default.fileExists(atPath: library.path) else { throw missing }
        guard try reading(library).query("SELECT 1 FROM sqlite_master LIMIT 1").first != nil else { throw missing }
    }

    /// The other app can be writing to it.
    private static func reading(_ library: URL) throws -> SQLiteConnection {
        let connection = try SQLiteConnection(path: library.path)
        try connection.execute("PRAGMA busy_timeout=5000")
        return connection
    }

    /// "ok", or what SQLite found wrong.
    static func check(_ library: URL) throws {
        let found = try reading(library).query("PRAGMA quick_check(1)").first?.values.first?.stringValue ?? "no answer"
        guard found == "ok" else { throw Damaged(found: found) }
    }

    /// Copies the library as it is now. A damaged one is never kept as a
    /// copy, so it cannot push a good one out. `keeping`: a copy about to be
    /// gone back to, which stays however old it is.
    @concurrent @discardableResult
    static func make(library: URL, profile: URL?, settings: URL?, reason: String? = nil, keeping: URL? = nil, now: Date = Date()) async throws -> Copy? {
        guard let folder = folder(for: library) else { return nil }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let needed = ((try files.attributesOfItem(atPath: library.path)[.size] as? NSNumber)?.int64Value ?? 0) * 2
        let free = (try files.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? .max
        guard free > needed else { throw ScriptError.invalid("There is not enough free space on this Mac for a library copy.") }
        let partial = folder.appendingPathComponent(".partial-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: partial) }
        let copy = partial.appendingPathComponent(libraryName)
        do {
            let connection = try SQLiteConnection(path: library.path)
            try connection.execute("PRAGMA busy_timeout=5000")
            try connection.execute("VACUUM INTO '\(copy.path.replacingOccurrences(of: "'", with: "''"))'")
        }
        try check(copy)
        if let profile, files.fileExists(atPath: profile.path) { try files.copyItem(at: profile, to: partial.appendingPathComponent(profileName)) }
        if let settings, files.fileExists(atPath: settings.path) { try files.copyItem(at: settings, to: partial.appendingPathComponent(settingsName)) }
        let own = ownFiles(LibraryFiles.folder(database: library))
        if !own.isEmpty {
            let target = partial.appendingPathComponent(filesName, isDirectory: true)
            try files.createDirectory(at: target, withIntermediateDirectories: true)
            for file in own { try files.copyItem(at: file, to: target.appendingPathComponent(file.lastPathComponent)) }
        }
        let name = formatter().string(from: now) + (reason.map { " " + $0 } ?? "")
        let final = folder.appendingPathComponent(name, isDirectory: true)
        guard !files.fileExists(atPath: final.path) else { return all(in: folder).first { $0.url.lastPathComponent == name } }
        try files.moveItem(at: partial, to: final)
        for old in outdated(all(in: folder), now: now) where old.url.lastPathComponent != keeping?.lastPathComponent { try? files.removeItem(at: old.url) }
        return Copy(url: final, date: now, bytes: size(of: final), reason: reason)
    }

    static func isDamage(_ error: Error) -> Bool {
        error is Damaged || (error as? SQLiteError)?.isCorruption == true
    }

    /// A library too damaged for `make`: its files as they are, beside the
    /// copies but never listed as one. Returns the database among them.
    @concurrent
    static func keepDamaged(library: URL, profile: URL?, settings: URL?) async throws -> URL {
        guard let folder = folder(for: library) else { throw ScriptError.invalid("There is no place for a copy of this library.") }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let parts = ["", "-wal", "-shm"].map { URL(fileURLWithPath: library.path + $0) }.filter { files.fileExists(atPath: $0.path) }
        let needed = try parts.reduce(Int64(0)) { $0 + ((try files.attributesOfItem(atPath: $1.path)[.size] as? NSNumber)?.int64Value ?? 0) }
        let free = (try files.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? .max
        guard free > needed else { throw ScriptError.invalid("There is not enough free space on this Mac for a library copy.") }
        let kept = folder.appendingPathComponent("damaged " + UUID().uuidString, isDirectory: true)
        do {
            try files.createDirectory(at: kept, withIntermediateDirectories: true)
            for part in parts { try files.copyItem(at: part, to: kept.appendingPathComponent(part.lastPathComponent)) }
            if let profile, files.fileExists(atPath: profile.path) { try files.copyItem(at: profile, to: kept.appendingPathComponent(profileName)) }
            if let settings, files.fileExists(atPath: settings.path) { try files.copyItem(at: settings, to: kept.appendingPathComponent(settingsName)) }
            let own = ownFiles(LibraryFiles.folder(database: library)), target = kept.appendingPathComponent(filesName, isDirectory: true)
            if !own.isEmpty { try files.createDirectory(at: target, withIntermediateDirectories: true) }
            for file in own { try files.copyItem(at: file, to: target.appendingPathComponent(file.lastPathComponent)) }
        } catch {
            try? files.removeItem(at: kept)
            throw error
        }
        return kept.appendingPathComponent(library.lastPathComponent)
    }

    private static func ownFiles(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
    }

    /// Whether this app can open the copy, told before anything is replaced.
    @concurrent
    static func verify(_ copy: Copy) async throws {
        try await verify(library: copy.url.appendingPathComponent(libraryName))
    }

    @concurrent
    static func verify(library: URL) async throws {
        try requireLibrary(library)
        try check(library)
        let stamped = try reading(library).query("PRAGMA user_version").first?.values.first?.intValue ?? 0
        guard stamped <= Database.schemaVersion else { throw Database.NewerLibrary(stamped: stamped, supported: Database.schemaVersion) }
    }

    /// Puts a copy in place of the library, its profile and its own files.
    /// The caller has closed the library and kept a copy of it. Settings
    /// belong to every profile and stay as they are.
    static func putBack(_ copy: Copy, library: URL, profile: URL?) throws {
        let files = FileManager.default, incoming = library.appendingPathExtension("incoming")
        try? files.removeItem(at: incoming)
        try files.copyItem(at: copy.url.appendingPathComponent(libraryName), to: incoming)
        for suffix in ["-wal", "-shm"] { try? files.removeItem(atPath: library.path + suffix) }
        if files.fileExists(atPath: library.path) { _ = try files.replaceItemAt(library, withItemAt: incoming) }
        else { try files.moveItem(at: incoming, to: library) }
        let own = LibraryFiles.folder(database: library)
        for file in ownFiles(own) { try? files.removeItem(at: file) }
        for file in ownFiles(copy.url.appendingPathComponent(filesName)) {
            try files.createDirectory(at: own, withIntermediateDirectories: true)
            try files.copyItem(at: file, to: own.appendingPathComponent(file.lastPathComponent))
        }
        if let profile {
            let kept = copy.url.appendingPathComponent(profileName)
            if let data = try? Data(contentsOf: kept) { try data.write(to: profile, options: .atomic) }
        }
    }
}

extension Database {
    /// Before its files are replaced or thrown away.
    func close() { connection.close() }
    var isClosed: Bool { connection.isClosed }

    /// The voices bought after a copy was made: their files are still here,
    /// and only these rows say so. Without them they would be bought again.
    /// A line voiced again since has the newer sound under the same file
    /// name, so its row comes along too; the earlier voice is a version.
    /// The other library may number its videos differently: the file's hash tells them apart.
    func takeInPaidVoices(from other: URL) throws {
        try connection.execute("ATTACH DATABASE ? AS later", [.text(other.path)])
        defer { try? connection.execute("DETACH DATABASE later") }
        for table in ["dub_takes", "dub_take_versions"] {
            func columns(_ schema: String) throws -> [String] {
                try connection.query("PRAGMA \(schema).table_info(\(table))").compactMap { $0["name"]?.stringValue }
            }
            let there = Set(try columns("later")), shared = try columns("main").filter(there.contains)
            guard !shared.isEmpty else { continue }
            let list = shared.joined(separator: ", "), taken = shared.map { $0 == "video_id" ? "own.id" : "t." + $0 }.joined(separator: ", ")
            // A row keeps its sync id for good, and a newer voice stays.
            let replaced = shared.filter { $0 != "id" && $0 != "sync_id" }.map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
            let newer = shared.contains("updated_at") ? " WHERE excluded.updated_at >= dub_takes.updated_at" : ""
            let conflict = table == "dub_takes" ? "ON CONFLICT(id) DO UPDATE SET \(replaced)\(newer) ON CONFLICT DO NOTHING" : "ON CONFLICT DO NOTHING"
            try connection.execute("""
                INSERT INTO main.\(table) (\(list)) SELECT \(taken) FROM later.\(table) t
                JOIN later.videos v ON v.id = t.video_id JOIN main.videos own ON own.hash = v.hash
                WHERE true \(conflict)
                """)
        }
    }
}
