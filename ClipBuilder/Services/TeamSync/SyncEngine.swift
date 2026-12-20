import Foundation

/// Cancellable, dependency-ordered multi-table cycle. Nothing instantiates this
/// for unattached profiles. The coordinator owns scheduling and admission.
actor SyncEngine {
    static let understoodSchemaVersion = 19
    /// The live server stays at 18 until the release that ships this gate,
    /// because released 1.177 only syncs with exactly 18 (user decision,
    /// December 15, 2026). Schema 19's only addition, `transcript_reviews`
    /// (migration 20261215120000), is already applied there, so 18 has
    /// everything this client syncs. The gate confirms that before binding
    /// (`SyncSchemaGate.admit` probes `transcript_reviews`), so a schema-18
    /// server without it is `serverNotReady`, not a failure mid-cycle.
    /// Raise to 19 with the server's bump.
    static let requiredServerSchemaVersion = 18

    enum Status: Sendable, Equatable {
        case idle, syncing, synced
        case pending(changes: Int)
        case offline(pending: Int)
        case needsUpdate(serverVersion: Int)
        case failed(String)
    }

    private let database: Database
    private let client: SupabaseClient
    private let scope: SyncScope
    private let batchSize: Int
    private var running = false
    private(set) var changedTables: Set<String> = []
    /// Local changes this cycle pushed, for the closing summary.
    private(set) var sentChanges = 0
    private(set) var status: Status = .idle

    init(database: Database, client: SupabaseClient, scope: SyncScope, batchSize: Int = 200) {
        self.database = database
        self.client = client
        self.scope = scope
        self.batchSize = max(1, batchSize)
    }

    private func pull(_ table: SyncTable, serverWinsThrough: Int64? = nil) async throws {
        while true {
            try Task.checkCancellation()
            let cursor = try await database.syncCursor(table: table)
            let rows = try await client.pull(scope: scope, after: cursor, limit: batchSize, table: table)
            if rows.isEmpty { return }
            try Task.checkCancellation()
            if try await database.applySyncRows(rows, scope: scope, table: table, serverWinsThrough: serverWinsThrough) {
                changedTables.insert(table.name)
            }
        }
    }

    func resolveAssets() async throws {
        if try await database.resolveSyncAssets() { changedTables.insert("library_asset_metadata") }
    }

    enum PushOnlyResult: Sendable, Equatable {
        /// Sent this many changes (zero: nothing was waiting).
        case sent(Int)
        /// Stopped before a table a teammate changed since the last pull;
        /// the changes sent before it stay sent. A full sync merges the rest.
        case teamChanged(sent: Int)
        /// No completed first sync or binding: only a full sync may run.
        case needsFullSync
    }

    /// Sends waiting local changes without pulling (docs/Team-Sync-Cadence-Plan.md).
    /// Applies no remote rows, so Undo and the library are never touched.
    /// `profile_documents` is left to full syncs, which three-way merge it.
    /// The last `pushOnly` answer, for callers that run it through the coordinator.
    private(set) var lastPushOnly: PushOnlyResult?

    @discardableResult
    func pushOnly() async throws -> PushOnlyResult {
        let result = try await pushOnlyCycle()
        lastPushOnly = result
        return result
    }

    private func pushOnlyCycle() async throws -> PushOnlyResult {
        guard !running else { throw SyncError.alreadySyncing }
        running = true
        defer { running = false }
        sentChanges = 0
        try await client.admitSync(client: Self.understoodSchemaVersion,
                                   requiredServer: Self.requiredServerSchemaVersion)
        guard try await database.syncScope() == scope, try await !database.initialSyncPending() else {
            return .needsFullSync
        }
        for table in SyncTable.all where table.name != "profile_documents" {
            guard try await database.syncPending(table: table) else { continue }
            let cursor = try await database.syncCursor(table: table)
            while true {
                try Task.checkCancellation()
                let changes = try await database.pendingSyncChanges(scope: scope, limit: batchSize, table: table)
                if changes.isEmpty { break }
                let server = try await client.stampsSince(scope: scope, table: table,
                                                          syncIDs: changes.map(\.syncID), cursor: cursor)
                let sent = try await database.syncSentStamps(table: table)
                if TeamSyncCadence.teammateWrote(serverStamps: server, sentStamps: sent) {
                    return .teamChanged(sent: sentChanges)
                }
                try Task.checkCancellation()
                let stamps = try await client.pushReturningStamps(changes.map(\.wire), table: table)
                try await database.recordSyncSentStamps(table: table, stamps: stamps)
                try await database.acknowledgeSyncChanges(changes)
                sentChanges += changes.count
            }
        }
        return .sent(sentChanges)
    }

    /// Rows teammates changed since this Mac's last pull, counted on the
    /// server. Nil when the server cannot answer (no RPC yet).
    func teamChangesWaiting() async throws -> Int? {
        guard try await database.syncScope() == scope, try await !database.initialSyncPending() else { return nil }
        var cursors: [String: String?] = [:]
        for table in SyncTable.all { cursors[table.name] = try await database.syncCursor(table: table)?.timestamp }
        return try await client.teamChangesSince(scope: scope, cursors: cursors)
    }

    func sync(log: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        guard !running else { throw SyncError.alreadySyncing }
        running = true
        defer { running = false }
        status = .syncing
        changedTables = []
        sentChanges = 0
        do {
            // Gate before binding, queue seeding, acknowledgements or applies.
            try await client.admitSync(client: Self.understoodSchemaVersion,
                                       requiredServer: Self.requiredServerSchemaVersion)
            try Task.checkCancellation()
            try await database.bindSync(to: scope)
            try await database.canonicalizeSyncIdentities(scope: scope)
            try await database.beginSyncProfileAdoption()
            // Complete every initial pull before any upload. This state survives
            // cancellation/relaunch; matching queued local rows are discarded.
            let initial = try await database.initialSyncPending()
            if initial {
                let boundary = try await database.initialSyncBoundary()
                for table in SyncTable.all { try await pull(table, serverWinsThrough: boundary) }
            }
            for (index, table) in SyncTable.all.enumerated() {
                if try await database.retrySyncParents(scope: scope, table: table) {
                    changedTables.insert(table.name)
                }
                // The status row only: one App Log line per table filled
                // the log on every cycle (TeamSyncSummary).
                log("\(TeamSyncSummary.statusPrefix) Syncing \(TeamSyncSummary.area(table.name))…")
                // With changes waiting, read the teammates' first: the pull
                // merges them into the waiting rows (and lets their deletes
                // win), so the push below does not write an older copy over
                // what they changed.
                if try await database.syncPending(table: table) { try await pull(table) }
                while true {
                    try Task.checkCancellation()
                    let changes = try await database.pendingSyncChanges(scope: scope, limit: batchSize, table: table)
                    if changes.isEmpty { break }
                    try Task.checkCancellation()
                    try await client.push(changes.map(\.wire), table: table)
                    try await database.acknowledgeSyncChanges(changes)
                    sentChanges += changes.count
                }
                try await pull(table)
                // Self-referencing scenes can arrive before their parent in a batch.
                while try await database.retrySyncParents(scope: scope, table: table) {
                    changedTables.insert(table.name)
                }
                log("PROGRESS: \(Double(index + 1) / Double(SyncTable.all.count))")
            }
            try await database.completeInitialSync()
            // Every table was pulled past this Mac's automatic sends.
            try await database.clearSyncSentStamps()
            let pending = try await database.syncPendingCount()
            status = pending == 0 ? .synced : .pending(changes: pending)
        } catch let error as SyncError {
            if case .needsUpdate(let version) = error { status = .needsUpdate(serverVersion: version) }
            else { status = .failed(error.localizedDescription) }
            throw error
        } catch is CancellationError {
            status = .idle
            throw CancellationError()
        } catch {
            if error is URLError { status = .offline(pending: (try? await database.syncPendingCount()) ?? 0) }
            else { status = .failed(error.localizedDescription) }
            throw error
        }
    }
}
