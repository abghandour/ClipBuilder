import Foundation

/// Server stamps of rows this Mac sent automatically since its last full
/// sync (docs/Team-Sync-Cadence-Plan.md). A later automatic send treats a
/// server row stamped after the last pull as a teammate's write unless the
/// stamp is one recorded here. A full sync pulls past them and clears it.
extension Database {
    private func ensureSyncSentStamps() throws {
        try connection.execute("""
            CREATE TABLE IF NOT EXISTS sync_sent_stamps (
                "table" TEXT NOT NULL, sync_id TEXT NOT NULL, server_updated_at TEXT NOT NULL,
                PRIMARY KEY ("table", sync_id)
            )
            """)
    }

    func recordSyncSentStamps(table: SyncTable, stamps: [String: String]) throws {
        guard !stamps.isEmpty else { return }
        try ensureSyncSentStamps()
        try connection.transaction {
            for (syncID, stamp) in stamps {
                try connection.execute("""
                    INSERT INTO sync_sent_stamps("table", sync_id, server_updated_at) VALUES (?, ?, ?)
                    ON CONFLICT("table", sync_id) DO UPDATE SET server_updated_at = excluded.server_updated_at
                    """, [.text(table.name), .text(syncID.lowercased()), .text(stamp)])
            }
        }
    }

    func syncSentStamps(table: SyncTable) throws -> [String: String] {
        try ensureSyncSentStamps()
        var result: [String: String] = [:]
        for row in try connection.query("SELECT sync_id, server_updated_at FROM sync_sent_stamps WHERE \"table\" = ?",
                                        [.text(table.name)]) {
            if let id = row["sync_id"]?.stringValue, let stamp = row["server_updated_at"]?.stringValue { result[id] = stamp }
        }
        return result
    }

    func clearSyncSentStamps() throws {
        try ensureSyncSentStamps()
        try connection.execute("DELETE FROM sync_sent_stamps")
    }
}
