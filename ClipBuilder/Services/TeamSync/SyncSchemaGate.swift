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
}
