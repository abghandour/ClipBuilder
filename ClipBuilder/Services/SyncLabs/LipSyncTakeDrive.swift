import Foundation

/// Lip sync takes shared through the team's Drive folder, like dub takes:
/// "Lip sync takes/<key>.mp4" with its "<key>.json" sidecar. The key already
/// names the recording's content, the range, the model and the dubbed lines,
/// so a teammate with the same recording and the same shared dub takes asks
/// for the same key and downloads instead of paying. The folder itself is
/// the index: no database row and no server column.
actor LipSyncTakeDrive {
    static let shared = LipSyncTakeDrive()
    static let folderName = "Lip sync takes"

    private struct Context: Sendable {
        var client: GoogleDriveClient
        var profile: String
        var teamFolderID: String?
        var transfers: GoogleDriveTransfers
    }
    private var contexts: [URL: Context] = [:]
    /// One lookup per team folder, shared by everything that asks while it runs:
    /// two callers must never both find no folder and each create one.
    private var folders: [FolderKey: Task<String, Error>] = [:]
    private struct FolderKey: Hashable { var profile: String, team: String }
    private var uploads: [String: Task<Void, Never>] = [:]
    /// Uploads whose turn has come.
    private var started: Set<String> = []
    private var tail: Task<Void, Never>?
    private var fetches: [UUID: (path: URL, task: Task<Fetched, Error>)] = [:]

    func register(database: Database, client: GoogleDriveClient, teamFolderID: String?, transfers: GoogleDriveTransfers) async {
        let path = await database.path
        let profile = await client.profile
        contexts[path] = Context(client: client, profile: profile, teamFolderID: teamFolderID, transfers: transfers)
    }

    /// None for a library let go of: the one opened since at the same place is another.
    private func context(of database: Database, at path: URL) -> Context? {
        database.isLetGo ? nil : contexts[path]
    }

    /// Its library is replaced or deleted: what goes up or comes down ends
    /// here. One still waiting for its turn touches nothing when it comes.
    func unregister(database: Database) async {
        let path = await database.path, own = path.path + "/"
        if let profile = contexts.removeValue(forKey: path)?.profile {
            // Work waiting for the folder ends only when the lookup does.
            for (key, lookup) in folders where key.profile == profile {
                folders[key] = nil
                lookup.cancel()
            }
        }
        let going = uploads.filter { $0.key.hasPrefix(own) }
        for (key, task) in going {
            uploads[key] = nil
            task.cancel()
        }
        let coming = fetches.values.filter { $0.path == path }
        coming.forEach { $0.task.cancel() }
        for (key, task) in going where started.contains(key) { await task.value }
        for item in coming { _ = await item.task.result }
    }

    /// The team's folder and what is in it by name; nil without a connected team folder.
    private func remote(_ context: Context) async throws -> (folder: String, files: [String: DriveFile])? {
        guard let team = context.teamFolderID, !team.isEmpty,
              case .connected = await context.client.auth.state(profile: context.profile) else { return nil }
        try Task.checkCancellation()
        let folderKey = FolderKey(profile: context.profile, team: team)
        let lookup: Task<String, Error>
        if let existing = folders[folderKey] { lookup = existing }
        else {
            lookup = Task { try await context.client.findOrCreateFolder(name: Self.folderName, parent: team).id }
            folders[folderKey] = lookup
        }
        let folder: String
        do { folder = try await lookup.value } catch {
            // Another caller may have started it anew meanwhile.
            if folders[folderKey] == lookup { folders[folderKey] = nil }
            throw error
        }
        var files: [String: DriveFile] = [:]
        var token: String?
        repeat {
            let page = try await context.client.list(folder: folder, videosOnly: false, pageToken: token)
            for file in page.files where files[file.name] == nil { files[file.name] = file }
            token = page.nextPageToken
            try Task.checkCancellation()
        } while token != nil
        return (folder, files)
    }

    /// What came of asking the team's folder.
    struct Fetched: Sendable {
        /// The takes now on this Mac.
        var keys: Set<String> = []
        /// Takes that are, or may be, paid for and could not be brought here.
        var unreachable: Set<String> = []
        /// Why, in words.
        var reason: String?
    }

    /// Downloads the takes a teammate already made. Only cancellation throws:
    /// what Drive would not give is in `unreachable`, never silently bought.
    func fetch(_ keys: [String], into directory: URL, database: Database,
               log: @escaping @Sendable (String) -> Void) async throws -> Fetched {
        let path = await database.path
        // Let go of under this work: never read as "nobody shared it", which would buy it.
        try database.checkKept()
        guard !keys.isEmpty, let context = context(of: database, at: path) else { return Fetched() }
        let id = UUID(), task = Task { try await bring(keys, into: directory, context: context, log: log) }
        fetches[id] = (path, task)
        defer { fetches[id] = nil }
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        // Nor while it was asking: what it heard then says nothing either.
        try database.checkKept()
        // Stopped: nobody is to be asked about what it did not bring.
        try Task.checkCancellation()
        return try result.get()
    }

    private func bring(_ keys: [String], into directory: URL, context: Context,
                       log: @escaping @Sendable (String) -> Void) async throws -> Fetched {
        var fetched = Fetched()
        do {
            guard let remote = try await remote(context) else {
                // A team folder nobody is signed in to: it may hold these clips.
                guard let team = context.teamFolderID, !team.isEmpty else { return Fetched() }
                return Fetched(unreachable: Set(keys), reason: "this Mac is not signed in to Google Drive.")
            }
            let group = UUID()
            for key in keys {
                guard let video = remote.files[key + ".mp4"] else { continue }
                // The record is uploaded after the video: the pair is on its way.
                guard let sidecar = remote.files[key + ".json"] else {
                    fetched.unreachable.insert(key)
                    fetched.reason = "the upload from the other Mac is not finished."
                    continue
                }
                try Task.checkCancellation()
                let staging = directory.appendingPathComponent("download-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                let picture = staging.appendingPathComponent(key + ".mp4"), record = staging.appendingPathComponent(key + ".json")
                do {
                    _ = try await context.transfers.assetTransfer(profile: context.profile, group: group,
                        path: Self.folderName + "/" + video.name, upload: false, size: Int64(video.size ?? "") ?? 0) { progress in
                        try await context.client.download(id: video.id, to: picture, progress: progress)
                    }
                    _ = try await context.client.download(id: sidecar.id, to: record)
                    // Drive checks the bytes, not that this is the take it is named after.
                    guard LipSyncTakes.all(in: staging).contains(where: { $0.key == key }) else {
                        log("Lip sync: a shared take was unreadable and is made here instead")
                        continue
                    }
                    // The video lands first: a sidecar without its video is not a take.
                    try? FileManager.default.removeItem(at: LipSyncTakes.video(key, in: directory))
                    try FileManager.default.moveItem(at: picture, to: LipSyncTakes.video(key, in: directory))
                    try? FileManager.default.removeItem(at: LipSyncTakes.sidecar(key, in: directory))
                    try FileManager.default.moveItem(at: record, to: LipSyncTakes.sidecar(key, in: directory))
                    fetched.keys.insert(key)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    log("Lip sync: a shared take could not be downloaded (\(error.localizedDescription))")
                    fetched.unreachable.insert(key)
                    fetched.reason = GoogleDriveError.message(for: error)
                }
            }
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            ErrorLog.record("Lip sync", "Could not read shared takes: \(error.localizedDescription)")
            fetched.unreachable = Set(keys).subtracting(fetched.keys)
            fetched.reason = GoogleDriveError.message(for: error)
        }
        return fetched
    }

    /// Uploads a take the team folder does not have yet, in the background, one at a time.
    func enqueue(_ key: String, directory: URL, database: Database) async {
        let path = await database.path
        guard let context = context(of: database, at: path), let team = context.teamFolderID, !team.isEmpty else { return }
        let id = path.path + "/" + key
        guard uploads[id] == nil else { return }
        let previous = tail
        let task = Task {
            await previous?.value
            // Let go of meanwhile; the same key may be queued anew.
            guard !Task.isCancelled else { return }
            started.insert(id)
            defer {
                started.remove(id)
                if !Task.isCancelled { uploads[id] = nil }
            }
            do {
                guard let remote = try await remote(context) else { return }
                let video = LipSyncTakes.video(key, in: directory)
                guard var take = LipSyncTakes.all(in: directory).first(where: { $0.key == key }) else { return }
                try Task.checkCancellation()
                let staging = directory.appendingPathComponent("upload-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                if remote.files[key + ".mp4"] == nil {
                    let copy = staging.appendingPathComponent(key + ".mp4")
                    try FileManager.default.copyItem(at: video, to: copy)
                    let size = (try FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? NSNumber)?.int64Value ?? 0
                    _ = try await context.transfers.assetTransfer(profile: context.profile, group: UUID(),
                        path: Self.folderName + "/" + key + ".mp4", upload: true, size: size) { progress in
                        try await context.client.upload(file: copy, folder: remote.folder,
                            checkpoint: staging.appendingPathComponent("upload.json"), verifyChecksum: true, progress: progress)
                    }
                }
                // The sidecar goes last: teammates only take a pair.
                if remote.files[key + ".json"] == nil {
                    // Neither the folder nor the recording's name leaves this Mac:
                    // the key already says which recording, and a teammate's copy lives elsewhere.
                    take.sourcePath = ""
                    try LipSyncTakes.write(take, in: staging)
                    _ = try await context.client.upload(file: LipSyncTakes.sidecar(key, in: staging), folder: remote.folder,
                        checkpoint: staging.appendingPathComponent("sidecar.json.checkpoint"))
                }
            } catch {
                if !(error is CancellationError), !Task.isCancelled {
                    ErrorLog.record("Lip sync", "Could not share take: \(error.localizedDescription)")
                }
            }
        }
        uploads[id] = task
        tail = task
    }
}

/// How the service reaches the team's shared takes; nil where nothing is shared (tests).
nonisolated struct LipSyncTakeSharing: Sendable {
    var fetch: @Sendable ([String], URL, @escaping @Sendable (String) -> Void) async throws -> LipSyncTakeDrive.Fetched
    var publish: @Sendable (String, URL) async -> Void

    static func drive(_ database: Database) -> LipSyncTakeSharing {
        .init(fetch: { keys, directory, log in
            try await LipSyncTakeDrive.shared.fetch(keys, into: directory, database: database, log: log)
        }, publish: { key, directory in
            await LipSyncTakeDrive.shared.enqueue(key, directory: directory, database: database)
        })
    }
}
