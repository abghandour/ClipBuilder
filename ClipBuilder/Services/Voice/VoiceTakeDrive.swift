import Foundation

/// Audio of shared voice takes, through the team's Drive folder: the row
/// travels with Team Sync and names its file here. Like `DubTakeDrive`, the
/// durable row is the queue: a take with no Drive file is shared the next
/// time its reel is opened, and one with no audio here is fetched then or
/// when a reel that uses it is generated.
actor VoiceTakeDrive {
    static let shared = VoiceTakeDrive()

    private struct Context: Sendable {
        var client: GoogleDriveClient
        var profile: String
        var teamFolderID: String?
        var transfers: GoogleDriveTransfers
    }
    private var contexts: [URL: Context] = [:]
    private var uploads: [String: Task<Void, Never>] = [:]
    private var downloads: [String: Task<Bool, Never>] = [:]
    private var tail: Task<Void, Never>?
    private var folders: [String: String] = [:]

    func register(database: Database, client: GoogleDriveClient, teamFolderID: String?, transfers: GoogleDriveTransfers) async {
        let path = await database.path
        let profile = await client.profile
        contexts[path] = Context(client: client, profile: profile, teamFolderID: teamFolderID, transfers: transfers)
    }

    /// A name that stays inside the takes folder. Rows pulled from the team
    /// do not pass `saveVoiceTake`'s check.
    nonisolated static func isLeaf(_ file: String) -> Bool {
        !file.isEmpty && !file.hasPrefix(".") && file == URL(fileURLWithPath: file).lastPathComponent
    }

    /// Shares the take's audio, one upload at a time, and records its file
    /// on the row. Does nothing without a team folder or a connection.
    func enqueue(_ take: VoiceTake, database: Database) async {
        let path = await database.path
        guard take.driveFileID == nil, Self.isLeaf(take.file), let context = contexts[path],
              let teamFolderID = context.teamFolderID, !teamFolderID.isEmpty else { return }
        let key = path.path + "/" + take.id + "/" + take.file
        guard uploads[key] == nil else { return }
        let previous = tail
        let task = Task {
            await previous?.value
            defer { uploads[key] = nil }
            do {
                guard case .connected = await context.client.auth.state(profile: context.profile) else { return }
                guard let current = try await database.fetchVoiceTake(id: take.id), current.file == take.file,
                      current.driveFileID == nil else { return }
                let directory = database.voiceTakesDirectory
                let source = directory.appendingPathComponent(take.file)
                guard DubTakeStore.hasAudio(source) else { return }
                // A copy, so the bytes sent are the bytes that were there when
                // the upload began (a regenerate replaces takes meanwhile).
                let staging = directory.appendingPathComponent("upload-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                let audio = staging.appendingPathComponent(take.file)
                try FileManager.default.copyItem(at: source, to: audio)
                let size = (try FileManager.default.attributesOfItem(atPath: audio.path)[.size] as? NSNumber)?.int64Value ?? 0
                let folderKey = context.profile + "/" + teamFolderID
                let folder: String
                if let existing = folders[folderKey] { folder = existing }
                else {
                    folder = try await context.client.findOrCreateFolder(name: "Voice takes", parent: teamFolderID).id
                    folders[folderKey] = folder
                }
                let file = try await context.transfers.assetTransfer(profile: context.profile,
                    group: UUID(), path: "Voice takes/" + take.file, upload: true, size: size) { progress in
                    try await context.client.upload(file: audio, folder: folder,
                        checkpoint: staging.appendingPathComponent("upload.json"), verifyChecksum: true, progress: progress)
                }
                try await database.setVoiceTakeDriveFile(file.id, id: take.id, audioFile: take.file)
            } catch {
                if !(error is CancellationError) {
                    ErrorLog.record("Voice over", "Could not share a recording: \(error.localizedDescription)")
                }
            }
        }
        uploads[key] = task
        tail = task
    }

    /// Fetches the audio of takes that have a Drive file and no audio here.
    /// Returns how many arrived. A take that cannot be fetched is left as it
    /// is, and tried again the next time.
    func fetchMissing(_ takes: [VoiceTake], database: Database) async -> Int {
        let path = await database.path
        guard let context = contexts[path] else { return 0 }
        let directory = database.voiceTakesDirectory
        var arrived = 0
        for take in takes {
            guard let fileID = take.driveFileID, !fileID.isEmpty, Self.isLeaf(take.file) else { continue }
            let destination = directory.appendingPathComponent(take.file)
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            let key = path.path + "/" + take.file
            let task: Task<Bool, Never>
            if let running = downloads[key] { task = running }
            else {
                task = Task {
                    do {
                        guard case .connected = await context.client.auth.state(profile: context.profile) else { return false }
                        let staging = directory.appendingPathComponent("download-" + UUID().uuidString, isDirectory: true)
                        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                        defer { try? FileManager.default.removeItem(at: staging) }
                        let partial = staging.appendingPathComponent(take.file)
                        _ = try await context.client.download(id: fileID, to: partial)
                        guard DubTakeStore.hasAudio(partial) else { return false }
                        if !FileManager.default.fileExists(atPath: destination.path) {
                            try FileManager.default.moveItem(at: partial, to: destination)
                        }
                        return true
                    } catch {
                        if !(error is CancellationError) {
                            ErrorLog.record("Voice over", "Could not fetch a shared recording: \(error.localizedDescription)")
                        }
                        return false
                    }
                }
                downloads[key] = task
            }
            if await task.value { arrived += 1 }
            downloads[key] = nil
        }
        return arrived
    }
}
