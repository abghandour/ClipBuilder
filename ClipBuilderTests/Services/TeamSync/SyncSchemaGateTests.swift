import Foundation
import Synchronization
import Testing
@testable import Clip_Builder

@Suite("Team Sync schema gate")
struct SyncSchemaGateTests {
    @Test("Same version passes, an older server is not ready")
    func sameAndOlder() throws {
        try SyncSchemaGate.check(.init(version: 18, minClientVersion: nil), client: 18)
        #expect(throws: SyncError.serverNotReady) { try SyncSchemaGate.check(.init(version: 17, minClientVersion: 15), client: 18) }
    }

    @Test("A newer server accepts clients down to its minimum")
    func newerServer() throws {
        try SyncSchemaGate.check(.init(version: 18, minClientVersion: 15), client: 15)
        try SyncSchemaGate.check(.init(version: 18, minClientVersion: 15), client: 17)
        #expect(throws: SyncError.needsUpdate(18)) { try SyncSchemaGate.check(.init(version: 18, minClientVersion: 16), client: 15) }
    }

    @Test("A server without a minimum accepts only its own version")
    func noMinimum() {
        #expect(throws: SyncError.needsUpdate(19)) { try SyncSchemaGate.check(.init(version: 19, minClientVersion: nil), client: 18) }
    }

    @Test("A client syncs with an older server that already has its tables")
    func requiredServerBelowClient() throws {
        try SyncSchemaGate.check(.init(version: 18, minClientVersion: 15), client: 19, requiredServer: 18)
        try SyncSchemaGate.check(.init(version: 18, minClientVersion: nil), client: 19, requiredServer: 18)
        #expect(throws: SyncError.serverNotReady) {
            try SyncSchemaGate.check(.init(version: 17, minClientVersion: 15), client: 19, requiredServer: 18)
        }
        #expect(throws: SyncError.serverNotReady) {
            try SyncSchemaGate.check(.init(version: 18, minClientVersion: 15), client: 19)
        }
    }

    @Test("This build syncs with the live server at 18")
    func liveServer() throws {
        try SyncSchemaGate.check(.init(version: 18, minClientVersion: 15), client: SyncEngine.understoodSchemaVersion,
                                 requiredServer: SyncEngine.requiredServerSchemaVersion)
    }
    // Review 13 #6: a server below the client's version must really have
    // the tables the versions above it added.

    @Test("Only the tables added above the server's version are confirmed")
    func tablesToConfirm() {
        #expect(SyncSchemaGate.tablesToConfirm(.init(version: 18, minClientVersion: 15), client: 19) == ["transcript_reviews"])
        #expect(SyncSchemaGate.tablesToConfirm(.init(version: 19, minClientVersion: 15), client: 19).isEmpty)
        #expect(SyncSchemaGate.tablesToConfirm(.init(version: 20, minClientVersion: 15), client: 19).isEmpty)
        // Every version this build may sync below has its tables listed.
        for version in SyncEngine.requiredServerSchemaVersion..<SyncEngine.understoodSchemaVersion {
            #expect(SyncSchemaGate.tablesAdded[version + 1]?.isEmpty == false, "schema \(version + 1)")
        }
    }

    @Test("A schema-18 server without transcript_reviews is not ready; with it, it is")
    func admitProbesMissingTables() async throws {
        let server = SyncSchemaGate.Server(version: 18, minClientVersion: 15)
        await #expect(throws: SyncError.serverNotReady) {
            try await SyncSchemaGate.admit(server, client: 19, requiredServer: 18) { _ in false }
        }
        let asked = Mutex<[String]>([])
        try await SyncSchemaGate.admit(server, client: 19, requiredServer: 18) { table in
            asked.withLock { $0.append(table) }
            return true
        }
        #expect(asked.withLock { $0 } == ["transcript_reviews"])
        // A server at the client's version is never probed.
        try await SyncSchemaGate.admit(.init(version: 19, minClientVersion: 15), client: 19, requiredServer: 18) { _ in
            Issue.record("probed a server at the client's version")
            return false
        }
        // The number check still comes first.
        await #expect(throws: SyncError.serverNotReady) {
            try await SyncSchemaGate.admit(.init(version: 17, minClientVersion: 15), client: 19, requiredServer: 18) { _ in true }
        }
        // A probe that fails for another reason is thrown as it is.
        await #expect(throws: URLError.self) {
            try await SyncSchemaGate.admit(server, client: 19, requiredServer: 18) { _ in throw URLError(.notConnectedToInternet) }
        }
    }

    @Test("Sync against a schema-18 server without the table fails before binding anything")
    func engineStopsBeforeBinding() async throws {
        let folder = try SyncTestFolder(), server = StubSyncServer()
        let scope = SyncScope(teamID: UUID(), profileID: UUID())
        _ = try await folder.database.addLesson(text: "Local", pinned: true, evidence: "A")
        await server.setVersion(18, minClient: 15)
        await server.setMissing(["transcript_reviews"])
        let engine = SyncEngine(database: folder.database, client: server.client(), scope: scope)
        await #expect(throws: SyncError.serverNotReady) { try await engine.sync() }
        #expect(try await folder.database.syncScope() == nil)
        #expect(await server.allRows().isEmpty)
        let pulls = await server.capturedRequests().filter { $0.url?.lastPathComponent == "wizard_lessons" }
        #expect(pulls.isEmpty)

        // The live server: 18 with the table applied.
        await server.setMissing([])
        try await engine.sync()
        #expect(try await folder.database.syncScope() == scope)
        #expect(await server.allRows().count == 1)
    }
}
