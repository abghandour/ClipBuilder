import Foundation

/// Automatic sending and the "new from team" check
/// (docs/Team-Sync-Cadence-Plan.md).
extension SupabaseClient {
    /// Server stamps (`server_updated_at`) of these rows written after this
    /// Mac's last pull of the table, by sync_id. The server keeps the last
    /// write with no stale check (`stamp_sync_row`), so an automatic send
    /// compares them with the stamps of its own earlier sends: any other
    /// stamp is a teammate's write (or this account's on another Mac) that a
    /// full sync must merge first.
    func stampsSince(scope: SyncScope, table: SyncTable, syncIDs: [String],
                     cursor: SyncCursor?) async throws -> [String: String] {
        guard !syncIDs.isEmpty else { return [:] }
        // A full 200-row batch of ids would make a request line near the
        // gateway's 8 KB limit; 50 at a time stays near 2 KB.
        if syncIDs.count > Self.stampChunk {
            var all: [String: String] = [:]
            for start in stride(from: 0, to: syncIDs.count, by: Self.stampChunk) {
                let chunk = Array(syncIDs[start..<min(start + Self.stampChunk, syncIDs.count)])
                all.merge(try await stampsSince(scope: scope, table: table, syncIDs: chunk, cursor: cursor)) { _, new in new }
            }
            return all
        }
        var query: [URLQueryItem] = [
            .init(name: "select", value: "sync_id,server_updated_at"),
            .init(name: "team_id", value: "eq.\(scope.teamID.uuidString.lowercased())"),
            .init(name: "profile_id", value: "eq.\(scope.profileID.uuidString.lowercased())"),
            .init(name: "sync_id", value: "in.(\(syncIDs.map { $0.lowercased() }.joined(separator: ",")))")
        ]
        if let cursor {
            query.append(.init(name: "or", value:
                "(server_updated_at.gt.\(cursor.timestamp),and(server_updated_at.eq.\(cursor.timestamp),sync_id.gt.\(cursor.syncID)))"))
        }
        let data = try await request(path: "rest/v1/\(table.name)", query: query)
        return Self.stamps(try JSONDecoder().decode([RowStamp].self, from: data))
    }

    static let stampChunk = 50

    /// `push`, returning the server stamp each row received, by sync_id.
    func pushReturningStamps(_ rows: [SyncMapping.WireRow], table: SyncTable) async throws -> [String: String] {
        guard !rows.isEmpty else { return [:] }
        // Same key-set grouping as `push` (PostgREST array inserts need equal keys).
        var groups: [Set<String>: [SyncMapping.WireRow]] = [:]
        var order: [Set<String>] = []
        for row in rows {
            let keys = Set(row.keys)
            if groups[keys] == nil { order.append(keys) }
            groups[keys, default: []].append(row)
        }
        var stamps: [String: String] = [:]
        for keys in order {
            let data = try await request(path: "rest/v1/\(table.name)", method: "POST",
                                         query: [.init(name: "on_conflict", value: "sync_id"),
                                                 .init(name: "select", value: "sync_id,server_updated_at")],
                                         encodedBody: try JSONEncoder().encode(groups[keys] ?? []),
                                         prefer: "resolution=merge-duplicates,return=representation")
            stamps.merge(Self.stamps(try JSONDecoder().decode([RowStamp].self, from: data))) { $1 }
        }
        return stamps
    }

    /// How many rows teammates changed since this Mac's pull cursors, without
    /// downloading them. `cursors` maps a synced table to its cursor's
    /// timestamp (nil: never pulled). Nil when the server has no such RPC yet.
    func teamChangesSince(scope: SyncScope, cursors: [String: String?]) async throws -> Int? {
        let map = cursors.mapValues { $0.map(SyncJSON.string) ?? .null }
        do {
            let data = try await request(path: "rest/v1/rpc/team_changes_since", method: "POST", body: [
                "team_id": .string(scope.teamID.uuidString.lowercased()),
                "profile_id": .string(scope.profileID.uuidString.lowercased()),
                "cursors": .object(map)
            ], quiet: [404])
            return try JSONDecoder().decode(Int.self, from: data)
        } catch SyncError.http(404) { return nil }
    }

    private struct RowStamp: Decodable {
        let sync_id: String
        let server_updated_at: String
    }

    private static func stamps(_ rows: [RowStamp]) -> [String: String] {
        Dictionary(rows.map { ($0.sync_id.lowercased(), $0.server_updated_at) }, uniquingKeysWith: { $1 })
    }
}
