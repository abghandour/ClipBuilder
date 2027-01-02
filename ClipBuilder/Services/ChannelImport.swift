import Foundation

/// What the beta takes over from the stable app so nothing has to be set up
/// twice. The first launch imports everything; a profile the stable app
/// creates later is imported the first time the beta opens it; a library
/// can be re-imported or promoted from Settings. Libraries are copied with
/// SQLite's online backup (`VACUUM INTO`), which reads a consistent snapshot
/// with the WAL folded in even while the other app has the file open.
nonisolated enum ChannelImport {
    nonisolated struct Report: Equatable, Sendable {
        var settingsImported = false
        var librariesImported: [String] = []
        var defaultsImported = 0
        var failures: [String] = []

        var isEmpty: Bool { !settingsImported && librariesImported.isEmpty && defaultsImported == 0 }

        var summary: String {
            var parts: [String] = []
            if settingsImported { parts.append("settings") }
            if !librariesImported.isEmpty {
                parts.append(librariesImported.count == 1 ? "the \(librariesImported[0]) library"
                             : "\(librariesImported.count) libraries")
            }
            if defaultsImported > 0 { parts.append("window and screen preferences") }
            return parts.isEmpty ? "Nothing to import" : "Imported " + parts.joined(separator: ", ")
        }
    }

    nonisolated struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The beta's first launch: it has no settings file of its own yet.
    static func isFirstLaunch(channel: AppChannel = .current) -> Bool {
        channel == .beta && !FileManager.default.fileExists(atPath: SettingsStore.settingsURL(channel: .beta).path)
    }

    /// Settings, every profile's library and the stable app's user defaults.
    /// Never throws: each part that fails is named in the report and the
    /// app starts with what it got.
    static func importEverything(profiles: [String], defaults: UserDefaults = .standard,
                                 stableDefaults: UserDefaults? = UserDefaults(suiteName: AppChannel.stableBundleID),
                                 stableDomain: String = AppChannel.stableBundleID)
        -> Report {
        var report = Report()
        let stableSettings = SettingsStore.settingsURL(channel: .stable)
        let betaSettings = SettingsStore.settingsURL(channel: .beta)
        if FileManager.default.fileExists(atPath: stableSettings.path),
           !FileManager.default.fileExists(atPath: betaSettings.path) {
            do {
                try FileManager.default.createDirectory(at: betaSettings.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: stableSettings, to: betaSettings)
                report.settingsImported = true
            } catch {
                report.failures.append("settings: \(error.localizedDescription)")
            }
        }
        for profile in profiles {
            do {
                if try importLibraryIfMissing(profileName: profile) { report.librariesImported.append(profile) }
            } catch {
                report.failures.append("\(profile) library: \(error.localizedDescription)")
            }
        }
        if let stableDefaults {
            report.defaultsImported = importDefaults(from: stableDefaults, into: defaults, domain: stableDomain)
        }
        return report
    }

    /// Copies the stable library into the beta's file when the beta has none
    /// and the stable app has one. Returns whether a copy was made.
    @discardableResult
    static func importLibraryIfMissing(profileName: String) throws -> Bool {
        let source = SettingsStore.databaseURL(profileName: profileName, channel: .stable)
        let target = SettingsStore.databaseURL(profileName: profileName, channel: .beta)
        guard FileManager.default.fileExists(atPath: source.path),
              !FileManager.default.fileExists(atPath: target.path) else { return false }
        try copyLibrary(from: source, to: target)
        return true
    }

    /// Replaces `target` with a snapshot of `source`. The caller has closed
    /// its own connection to `target`; `source` may be open elsewhere.
    /// `withFiles` brings what the library keeps in its own folder: without
    /// its paid voices the other app would buy them again.
    static func copyLibrary(from source: URL, to target: URL, withFiles: Bool = true) throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        // Whole before anything goes: a source that cannot be read leaves `target` as it was.
        let incoming = target.appendingPathExtension("incoming")
        try? FileManager.default.removeItem(at: incoming)
        do {
            try LibraryCopies.requireLibrary(source)
            let connection = try SQLiteConnection(path: source.path)
            try connection.execute("PRAGMA busy_timeout=5000")
            let quoted = incoming.path.replacingOccurrences(of: "'", with: "''")
            try connection.execute("VACUUM INTO '\(quoted)'")
        } catch {
            try? FileManager.default.removeItem(at: incoming)
            throw error
        }
        for suffix in ["", "-wal", "-shm"] {
            let stale = URL(fileURLWithPath: target.path + suffix)
            if FileManager.default.fileExists(atPath: stale.path) { try FileManager.default.removeItem(at: stale) }
        }
        try FileManager.default.moveItem(at: incoming, to: target)
        guard withFiles else { return }
        let from = LibraryFiles.folder(database: source), to = LibraryFiles.folder(database: target), files = FileManager.default
        for path in files.enumerator(atPath: from.path)?.compactMap({ $0 as? String }) ?? [] {
            let file = from.appendingPathComponent(path), copy = to.appendingPathComponent(path)
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            // Not those deeper down: a model's belong to the model beside them.
            if file.pathExtension == "json", !path.contains("/") { try? files.removeItem(at: copy) }
            guard !files.fileExists(atPath: copy.path) else { continue }
            try files.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            // The other app can be open, and have thrown the file away since.
            do { try files.copyItem(at: file, to: copy) } catch where !files.fileExists(atPath: file.path) { continue }
        }
        // What it still reads from the files all libraries shared: the new
        // file is younger than those, so it would never take them over.
        for name in LibraryFiles.names where !files.fileExists(atPath: from.appendingPathComponent(name).path) {
            guard let shared = LibraryFiles.shared(name, database: source) else { continue }
            let copy = to.appendingPathComponent(name)
            try? files.removeItem(at: copy)
            try files.createDirectory(at: to, withIntermediateDirectories: true)
            try files.copyItem(at: shared, to: copy)
        }
    }

    /// A line's voice as one library has it, to tell whether two libraries
    /// mean the same sound: both name its file after the line.
    struct Voice {
        var file: String
        var text: String
        var alignment: DubTakeAlignment?
        var updated: String

        func sounds(like other: Voice) -> Bool { text == other.text && alignment == other.alignment }

        /// `comingBack`: only those `Database.takeInPaidVoices` can read, by way of their video.
        static func all(in library: URL, comingBack: Bool = false) throws -> [String: Voice] {
            let connection = try SQLiteConnection(path: library.path)
            try connection.execute("PRAGMA busy_timeout=5000")
            guard try connection.columnNames(of: "dub_takes").contains("updated_at") else { return [:] }
            let video = comingBack ? " JOIN videos v ON v.id = t.video_id WHERE v.hash IS NOT NULL" : ""
            return try connection.query("SELECT t.id, t.audio_file, t.text, t.alignment_json, t.updated_at FROM dub_takes t\(video)").reduce(into: [:]) { voices, row in
                guard let id = row["id"]?.stringValue, let file = row["audio_file"]?.stringValue,
                      !file.isEmpty, file == URL(fileURLWithPath: file).lastPathComponent else { return }
                voices[id] = Voice(file: file, text: row["text"]?.stringValue ?? "",
                                   alignment: row["alignment_json"]?.stringValue.flatMap { try? JSONDecoder().decode(DubTakeAlignment.self, from: Data($0.utf8)) },
                                   updated: row["updated_at"]?.stringValue ?? "")
            }
        }
    }

    /// `copyLibrary` over a library whose newer voices come back afterwards
    /// (`Database.takeInPaidVoices`, from `before`): each line ends up with
    /// the sound of the row that stays, or with none, to be fetched again.
    /// A sound that gives way is moved beside `before`, never deleted: a
    /// damaged or newer library could not keep it as a version.
    /// All or nothing: when it throws, `target` and its sounds are as they were.
    static func replaceLibrary(_ target: URL, with source: URL, before: URL) throws {
        let files = FileManager.default, parts = ["", "-wal", "-shm"], own = LibraryFiles.folder(database: target)
        let old = target.deletingLastPathComponent().appendingPathComponent(".replaced-" + UUID().uuidString, isDirectory: true)
        let folder = old.appendingPathComponent("files", isDirectory: true)
        var isSpare = true
        defer { if isSpare { try? files.removeItem(at: old) } }
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        for part in parts where files.fileExists(atPath: target.path + part) {
            try files.copyItem(atPath: target.path + part, toPath: old.appendingPathComponent("library" + part).path)
        }
        // Clones on APFS: no time and no space.
        if files.fileExists(atPath: own.path) { try files.copyItem(at: own, to: folder) }
        do {
            try replace(target, with: source, before: before)
        } catch {
            do {
                for part in parts {
                    let kept = old.appendingPathComponent("library" + part).path
                    if files.fileExists(atPath: target.path + part) { try files.removeItem(atPath: target.path + part) }
                    if files.fileExists(atPath: kept) { try files.moveItem(atPath: kept, toPath: target.path + part) }
                }
                if files.fileExists(atPath: own.path) { try files.moveItem(at: own, to: old.appendingPathComponent("stopped")) }
                if files.fileExists(atPath: folder.path) { try files.moveItem(at: folder, to: own) }
            } catch let putBack {
                // What is not back in its place is still in `old`.
                isSpare = false
                throw ScriptError.invalid("\(error.localizedDescription) The library could not be put back either (\(putBack.localizedDescription)). "
                    + "What is missing from it is in \(old.path).")
            }
            throw error
        }
    }

    private static func replace(_ target: URL, with source: URL, before: URL) throws {
        let files = FileManager.default
        let folder = LibraryFiles.folder(database: target).appendingPathComponent("dub-takes", isDirectory: true)
        let origin = LibraryFiles.folder(database: source).appendingPathComponent("dub-takes", isDirectory: true)
        let had = Set((try? files.contentsOfDirectory(atPath: folder.path)) ?? [])
        let aside = before.deletingLastPathComponent().appendingPathComponent("dub-takes", isDirectory: true)
        // A library too damaged to read gives no rows back either.
        let mine = (try? Voice.all(in: before, comingBack: true)) ?? [:]
        try copyLibrary(from: source, to: target)
        let now = try Voice.all(in: target), named = Set(now.values.map(\.file))
        // A leftover of the other library is not the sound of a line only this one has.
        for (id, own) in mine where now[id] == nil && !had.contains(own.file) && !named.contains(own.file) {
            try? files.removeItem(at: folder.appendingPathComponent(own.file))
        }
        for (id, theirs) in now {
            let sound = folder.appendingPathComponent(theirs.file), copied = origin.appendingPathComponent(theirs.file)
            if let own = mine[id], own.file == theirs.file {
                guard !own.sounds(like: theirs) else { continue }
                if own.updated >= theirs.updated {
                    // This row comes back; the sound just copied is not its own.
                    if !had.contains(own.file) { try? files.removeItem(at: sound) }
                    continue
                }
            }
            // Without a row of this library, nothing says what its sound speaks.
            guard had.contains(theirs.file), !files.contentsEqual(atPath: sound.path, andPath: copied.path) else { continue }
            try files.createDirectory(at: aside, withIntermediateDirectories: true)
            var place = aside.appendingPathComponent(theirs.file)
            if files.fileExists(atPath: place.path) { place = aside.appendingPathComponent(UUID().uuidString + " " + theirs.file) }
            try files.moveItem(at: sound, to: place)
            // Without it the line has no sound, and it is fetched again.
            try? files.copyItem(at: copied, to: sound)
        }
    }

    /// `PRAGMA user_version` of a library file, nil when there is none.
    static func stamp(of library: URL) -> Int64? {
        guard FileManager.default.fileExists(atPath: library.path),
              let connection = try? SQLiteConnection(path: library.path) else { return nil }
        return try? connection.query("PRAGMA user_version").first?.values.first?.intValue
    }

    /// Whether the beta's library may replace the stable one: only once the
    /// stable app has opened a library at the beta file's schema or newer,
    /// which its own library's stamp shows. An older stable app would refuse
    /// the copy (`Database.NewerLibrary`) and the user would have nothing.
    static func promotionBlocker(profileName: String) -> String? {
        let beta = SettingsStore.databaseURL(profileName: profileName, channel: .beta)
        let stable = SettingsStore.databaseURL(profileName: profileName, channel: .stable)
        guard let betaStamp = stamp(of: beta) else { return "The beta has no library for this profile." }
        guard let stableStamp = stamp(of: stable) else { return nil }
        if stableStamp < betaStamp {
            return "Clip Builder has not opened this profile at library version \(betaStamp) yet "
                + "(its library is at \(stableStamp)). Update Clip Builder, open the profile in it once, "
                + "then copy."
        }
        return nil
    }

    /// Keys the stable app has set that this app has not: window frames,
    /// screen choices, dismissed banners. The data folder key is skipped
    /// when it names a folder that no longer passes validation.
    /// `domain` is the stable app's own; tests name another, because
    /// writing a persistent domain by name replaces the real app's
    /// preferences whichever `UserDefaults` instance the call goes through.
    static func importDefaults(from source: UserDefaults, into target: UserDefaults,
                               domain name: String = AppChannel.stableBundleID) -> Int {
        guard let domain = source.persistentDomain(forName: name) else { return 0 }
        var copied = 0
        for (key, value) in domain where target.object(forKey: key) == nil {
            if key == SettingsStore.dataFolderDefaultsKey, let path = value as? String,
               SettingsStore.dataFolderRejection(forPath: path) != nil { continue }
            target.set(value, forKey: key)
            copied += 1
        }
        return copied
    }
}
