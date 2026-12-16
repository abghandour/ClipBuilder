import Foundation

/// Decides whether a client may sync with the Team server.
///
/// The server must have every table and column the client syncs, so it can
/// never be older than the client. It may be newer: additive server changes
/// (new tables, nullable columns) are invisible to an older client, which only
/// touches the tables it knows and upserts the columns it sends. A change an
/// older client cannot survive raises `min_client_version` on the server.
nonisolated enum SyncSchemaGate {
    struct Server: Sendable, Equatable {
        var version: Int
        /// Oldest client schema the server accepts; nil means only its own.
        var minClientVersion: Int?
    }

    /// `requiredServer` is the oldest server schema that already has every
    /// table and column this client syncs (nil: the client's own version). A
    /// table can be added to the live server ahead of its version bump, so a
    /// newer client can sync with it while older clients' exact gate still
    /// holds.
    static func check(_ server: Server, client: Int, requiredServer: Int? = nil) throws {
        guard server.version >= (requiredServer ?? client) else { throw SyncError.serverNotReady }
        guard (server.minClientVersion ?? server.version) <= client else {
            throw SyncError.needsUpdate(server.version)
        }
    }

    /// The synced tables each schema version added. Keep an entry for every
    /// version a client may sync below (`requiredServer`), so the gate can
    /// confirm the tables are really there.
    static let tablesAdded: [Int: [String]] = [19: ["transcript_reviews"]]

    /// Tables this client syncs that a server at `server.version` would not
    /// have by its number alone: the ones added by the versions above it.
    static func tablesToConfirm(_ server: Server, client: Int) -> [String] {
        guard server.version < client else { return [] }
        return ((server.version + 1)...client).flatMap { tablesAdded[$0] ?? [] }
    }

    /// `check`, then, for a server below the client's version, a probe of
    /// every table the versions above it added (review13 #6). A server
    /// that numbers itself old enough but lacks one is not ready: the
    /// client fails here, before binding or pulling anything, instead of
    /// partway through a cycle. `hasTable` answers false for a missing
    /// table and throws for anything else (offline, auth).
    static func admit(_ server: Server, client: Int, requiredServer: Int? = nil,
                      hasTable: @Sendable (String) async throws -> Bool) async throws {
        try check(server, client: client, requiredServer: requiredServer)
        for table in tablesToConfirm(server, client: client) {
            guard try await hasTable(table) else { throw SyncError.serverNotReady }
        }
    }
}
