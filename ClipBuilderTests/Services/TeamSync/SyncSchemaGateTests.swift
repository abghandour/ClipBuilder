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
}
