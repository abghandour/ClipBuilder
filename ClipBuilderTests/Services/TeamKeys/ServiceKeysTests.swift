import Foundation
import Security
import Synchronization
import Testing
@testable import Clip_Builder

@Suite struct ServiceKeysTests {
    /// A keychain in memory, one per test.
    private final class Box: Sendable {
        let items = Mutex<[String: Data]>([:])
        let failing = Mutex<String?>(nil)
        nonisolated static func id(_ q: [String: Any]) -> String {
            "\(q[kSecAttrService as String] ?? "")|\(q[kSecAttrAccount as String] ?? "")|\(q[kSecUseDataProtectionKeychain as String] != nil)"
        }
        var api: KeychainAPI {
            KeychainAPI(
                copyMatching: { q in
                    let id = Self.id(q)
                    if let bad = self.failing.withLock({ $0 }), id.contains(bad) { return (errSecInteractionNotAllowed, nil) }
                    let data = self.items.withLock { $0[id] }
                    return (data == nil ? errSecItemNotFound : errSecSuccess, data)
                },
                update: { q, a in
                    let id = Self.id(q), data = a[kSecValueData as String] as? Data
                    return self.items.withLock { items in
                        guard items[id] != nil else { return errSecItemNotFound }
                        items[id] = data
                        return errSecSuccess
                    }
                },
                add: { q in
                    let id = Self.id(q), data = q[kSecValueData as String] as? Data
                    self.items.withLock { $0[id] = data }
                    return errSecSuccess
                },
                delete: { q in
                    let id = Self.id(q)
                    return self.items.withLock { $0.removeValue(forKey: id) } == nil ? errSecItemNotFound : errSecSuccess
                })
        }
    }

    private let a = ServiceKeyScope(teamID: UUID(), profileID: UUID())
    private let b = ServiceKeyScope(teamID: UUID(), profileID: UUID())

    @Test func sharedKeyWinsThenTheMacsOwn() throws {
        let box = Box(), store = SharedKeyStore(api: box.api)
        try ElevenLabsKeychain(api: box.api).write("mine")
        try store.write(.init(key: "teams", revision: UUID()), service: .elevenLabs, scope: a)
        try ServiceKeys.$pin.withValue(.init(scope: a)) {
            try #expect(ServiceKeys.elevenLabs(api: box.api) == "teams")
            try #expect(ServiceKeys.syncLabs(api: box.api) == nil)
        }
        try ServiceKeys.$pin.withValue(.init(scope: b)) { try #expect(ServiceKeys.elevenLabs(api: box.api) == "mine") }
        try ServiceKeys.$pin.withValue(.init(scope: nil)) { try #expect(ServiceKeys.elevenLabs(api: box.api) == "mine") }
    }

    @Test func removingTheSharedKeyFallsBackAndKeepsOtherProfiles() throws {
        let box = Box(), store = SharedKeyStore(api: box.api)
        try SyncLabsKeychain(api: box.api).write("mine")
        for scope in [a, b] { try store.write(.init(key: "teams", revision: UUID()), service: .syncLabs, scope: scope) }
        try store.removeAll(scope: a)
        try ServiceKeys.$pin.withValue(.init(scope: a)) { try #expect(ServiceKeys.syncLabs(api: box.api) == "mine") }
        try ServiceKeys.$pin.withValue(.init(scope: b)) { try #expect(ServiceKeys.syncLabs(api: box.api) == "teams") }
    }

    @Test func anUnreadableSharedKeyNeverUsesTheMacsOwn() throws {
        let box = Box()
        try ElevenLabsKeychain(api: box.api).write("mine")
        box.failing.withLock { $0 = "team-keys" }
        ServiceKeys.$pin.withValue(.init(scope: a)) {
            _ = #expect(throws: ElevenLabsKeychain.StoreError.self) { try ServiceKeys.elevenLabs(api: box.api) }
        }
    }

    /// The job's profile stays, also in the tasks it starts.
    @Test func aPinnedJobKeepsItsProfile() async {
        let task = ServiceKeys.$pin.withValue(.init(scope: a)) { Task { await Task { ServiceKeys.scope }.value } }
        #expect(await task.value == a)
    }

    @Test func changesFollowTheServer() {
        let one = UUID(), two = UUID()
        #expect(SharedKeyChange.changes(server: [:], stored: [:]) == [])
        #expect(SharedKeyChange.changes(server: [.elevenLabs: one], stored: [.elevenLabs: one]) == [])
        #expect(SharedKeyChange.changes(server: [.elevenLabs: two, .syncLabs: one], stored: [.elevenLabs: one])
                == [.fetch(.elevenLabs), .fetch(.syncLabs)])
        #expect(SharedKeyChange.changes(server: [:], stored: [.syncLabs: one]) == [.remove(.syncLabs)])
    }

    private func client(_ status: Int, _ body: String, seen: @escaping @Sendable (URLRequest) -> Void = { _ in }) -> SupabaseClient {
        SupabaseClient(baseURL: URL(string: "https://example.test")!, apiKey: "k", accessToken: "t") { request in
            seen(request)
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func statusIgnoresServicesThisAppDoesNotKnow() async throws {
        let id = UUID()
        let body = #"{"member":true,"role":"owner","keys":[{"service":"elevenlabs","revision":"\#(id)"},{"service":"later","revision":"\#(id)"}]}"#
        let status = try #require(try await client(200, body).serviceKeyStatus(scope: a))
        #expect(status.member && status.role == "owner" && status.revisions == [.elevenLabs: id])
        let gone = try #require(try await client(200, #"{"member":false,"keys":[]}"#).serviceKeyStatus(scope: a))
        #expect(!gone.member && gone.role == nil)
    }

    @Test func anOlderServerHasNoSharedKeys() async throws {
        #expect(try await client(404, "{}").serviceKeyStatus(scope: a) == nil)
    }

    /// A server that answers the status and the key by path.
    private func server(member: Bool = true, revision: UUID?, key: String = "sk_new") -> SupabaseClient {
        SupabaseClient(baseURL: URL(string: "https://example.test")!, apiKey: "k", accessToken: "t") { request in
            let keys = revision.map { #"[{"service":"elevenlabs","revision":"\#($0)"}]"# } ?? "[]"
            let body = request.url!.path.hasSuffix("status")
                ? (member ? #"{"member":true,"role":"member","keys":\#(keys)}"# : #"{"member":false,"keys":[]}"#)
                : revision.map { #"{"key":"\#(key)","revision":"\#($0)"}"# } ?? "null"
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func aCheckFetchesReplacesAndRemoves() async throws {
        let one = UUID(), two = UUID()
        var outcome = try await SharedKeyRefresh.run(client: server(revision: one), scope: a, held: [:])
        #expect(outcome == .member(role: "member", writes: [.init(service: .elevenLabs, stored: .init(key: "sk_new", revision: one))]))
        outcome = try await SharedKeyRefresh.run(client: server(revision: one), scope: a, held: [.elevenLabs: one])
        #expect(outcome == .member(role: "member", writes: []))
        outcome = try await SharedKeyRefresh.run(client: server(revision: two, key: "sk_newer"), scope: a, held: [.elevenLabs: one])
        #expect(outcome == .member(role: "member", writes: [.init(service: .elevenLabs, stored: .init(key: "sk_newer", revision: two))]))
        outcome = try await SharedKeyRefresh.run(client: server(revision: nil), scope: a, held: [.elevenLabs: two])
        #expect(outcome == .member(role: "member", writes: [.init(service: .elevenLabs, stored: nil)]))
    }

    @Test func aRemovedMemberIsTold() async throws {
        #expect(try await SharedKeyRefresh.run(client: server(member: false, revision: nil), scope: a, held: [:]) == .notMember)
    }

    /// Offline or a server error changes nothing.
    @Test func aFailedCheckIsAnError() async throws {
        await #expect(throws: SyncError.http(500)) {
            try await SharedKeyRefresh.run(client: client(500, "{}"), scope: a, held: [:])
        }
        #expect(try await SharedKeyRefresh.run(client: client(404, "{}"), scope: a, held: [:]) == .unsupported)
    }

    @Test func aLockedKeychainIsNotNoKey() throws {
        let box = Box()
        box.failing.withLock { $0 = "team-keys" }
        #expect(throws: AppKeychain.Failure.self) { try SharedKeyRefresh.held(scope: a, store: SharedKeyStore(api: box.api)) }
    }

    /// A copy that can't be decoded is replaced or removed, not kept.
    @Test func aDamagedCopyIsStale() throws {
        let box = Box(), store = SharedKeyStore(api: box.api), id = UUID()
        try store.write(.init(key: "teams", revision: id), service: .syncLabs, scope: a)
        #expect(try SharedKeyRefresh.held(scope: a, store: store) == [.syncLabs: id])
        box.items.withLock { items in for name in items.keys { items[name] = Data("x".utf8) } }
        let held = try SharedKeyRefresh.held(scope: a, store: store)
        #expect(SharedKeyChange.changes(server: [:], stored: held) == [.remove(.syncLabs)])
        #expect(SharedKeyChange.changes(server: [.syncLabs: id], stored: held) == [.fetch(.syncLabs)])
    }

    @Test func aKeyNoLongerSharedReadsAsNone() async throws {
        #expect(try await client(200, "null").serviceKey(.syncLabs, scope: a) == nil)
        let id = UUID()
        #expect(try await client(200, #"{"key":"sk_x","revision":"\#(id)"}"#).serviceKey(.syncLabs, scope: a)
                == .init(key: "sk_x", revision: id))
    }

    /// The key goes out in the body only, never in the address.
    @Test func sharingSendsTheKeyInTheBody() async throws {
        let sent = Mutex<URLRequest?>(nil), id = UUID()
        let stored = try await client(200, "\"\(id)\"", seen: { request in sent.withLock { $0 = request } })
            .setServiceKey("sk_secret", service: .elevenLabs, scope: a)
        #expect(stored == .init(key: "sk_secret", revision: id))
        let request = try #require(sent.withLock { $0 })
        #expect(request.url?.absoluteString.contains("sk_secret") == false)
        #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("sk_secret"))
    }

    @Test func aRefusedShareSaysWhyWithoutTheKey() async {
        await #expect {
            try await client(400, #"{"message":"Only the team owner can share a key"}"#).setServiceKey("sk_secret", service: .elevenLabs, scope: a)
        } throws: { error in
            error.localizedDescription.contains("own the team") && !error.localizedDescription.contains("sk_secret")
        }
    }

    /// Shared keys are linked to the profile, never written in it.
    @Test func theProfileDocumentHasNoKeyField() {
        #expect(!TeamProfileDocument.keys.contains { $0.contains("elevenlabs") || $0.contains("synclabs") || $0.contains("api_key") })
    }
}
