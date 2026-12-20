import Foundation
import Security

/// Own service/account namespace in the shared keychain (`AppKeychain`), so
/// the stable and beta apps share one sign-in. Never reads or changes
/// Instagram/Drive items.
actor TeamSyncSession {
    private let base: SupabaseClient
    private var session: SupabaseClient.Session?
    private var loaded = false
    private var generation = 0
    /// Changes only when the account may have: sign-in, sign-out, or another
    /// channel's session for a different address. A token rotation keeps it.
    private var accountGeneration = 0
    private var refresh: Task<SupabaseClient.Session, Error>?
    private let item: AppKeychain.Item

    init(url: URL, publishableKey: String, keychain: KeychainAPI = .system) {
        base = SupabaseClient(baseURL: url, apiKey: publishableKey)
        item = AppKeychain.Item(service: "com.mokotti-solutions.clipbuilder.team-sync",
                                account: url.absoluteString, api: keychain)
    }

    /// Whether a session is stored for this server, without touching the
    /// keychain: a keychain read at launch can block on an access prompt.
    /// The marker follows every save and sign-out; a session stored before
    /// the marker existed is recognised on its next restore.
    nonisolated static func hasStoredSession(url: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: markerKey(url: url))
    }

    nonisolated static func markerKey(url: String) -> String { "teamSync.hasSession.\(url)" }

    private func markStored(_ stored: Bool) {
        UserDefaults.standard.set(stored, forKey: Self.markerKey(url: base.baseURL.absoluteString))
    }

    func restore() throws -> SupabaseClient.Session? {
        if loaded { return session }
        let data: Data?
        do { data = try item.read() } catch { throw keychainError(error.status) }
        if let data { session = try JSONDecoder().decode(SupabaseClient.Session.self, from: data) }
        loaded = true
        markStored(session != nil)
        return session
    }

    private func save(_ value: SupabaseClient.Session) throws {
        let data = try JSONEncoder().encode(value)
        do { try item.write(data) } catch { throw keychainError(error.status) }
        session = value
        loaded = true
        markStored(true)
    }

    private func keychainError(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey:
            "Could not access the Team session in Keychain (\(status))."])
    }

    func sendCode(email: String) async throws { try await base.sendEmailCode(to: email) }

    func verify(email: String, code: String) async throws {
        var value = try await base.verifyEmailCode(email: email, code: code)
        value.email = TeamSignIn.email(email)
        value.expires_at = Date().timeIntervalSince1970 + Double(value.expires_in ?? 3600)
        generation += 1
        accountGeneration += 1
        // A refresh of the last session must not answer for this one.
        refresh?.cancel()
        refresh = nil
        try save(value)
    }

    func client() async throws -> SupabaseClient {
        guard var value = try restore() else { throw SyncError.signedOut }
        if (value.expires_at ?? 0) < Date().timeIntervalSince1970 + 60 {
            guard let token = value.refresh_token else { throw SyncError.signedOut }
            let capturedGeneration = generation
            let capturedAccount = accountGeneration
            let task: Task<SupabaseClient.Session, Error>
            if let refresh { task = refresh }
            else {
                task = Task { try await base.refreshSession(refreshToken: token) }
                refresh = task
            }
            do {
                var renewed = try await task.value
                guard capturedGeneration == generation else {
                    // Another waiter already renewed this account: use its session.
                    if capturedAccount == accountGeneration, session != nil { return try await client() }
                    throw CancellationError()
                }
                renewed.email = value.email
                renewed.expires_at = Date().timeIntervalSince1970 + Double(renewed.expires_in ?? 3600)
                try save(renewed)
                value = renewed
                if refresh == task { refresh = nil }
            } catch SyncError.http(let status) where status == 400 || status == 401 {
                // Another waiter already handled this failure: a sign-out
                // ends the session, a renewal or rotation of the same
                // account continues with it, and a new account cancels.
                guard capturedGeneration == generation else {
                    if session == nil { throw SyncError.signedOut }
                    if capturedAccount == accountGeneration { return try await client() }
                    throw CancellationError()
                }
                // The refresh token was revoked or expired: the stored
                // session can never be renewed, so drop it and ask to sign in.
                if refresh == task { refresh = nil }
                // The other channel (stable or beta) may have signed in again
                // since: its newer session in the shared item stays.
                if let data = try? item.read(),
                   let stored = try? JSONDecoder().decode(SupabaseClient.Session.self, from: data),
                   stored.refresh_token != token {
                    generation += 1
                    // The same address: continue with its newer session.
                    if let mine = value.email, let theirs = stored.email, TeamSignIn.email(mine) == TeamSignIn.email(theirs) {
                        session = stored
                        loaded = true
                        markStored(true)
                        return try await client()
                    }
                    // Another address signed in there: this channel's account
                    // ended. Its item stays for that channel; the next explicit
                    // sign-in check here reads it and shows that address.
                    accountGeneration += 1
                    session = nil
                    loaded = false
                    markStored(false)
                    throw SyncError.signedOut
                }
                try? signOut()
                throw SyncError.signedOut
            } catch {
                // Only this caller's own refresh: a newer one keeps running.
                if refresh == task { refresh = nil }
                throw error
            }
        }
        var client = base
        client.accessToken = value.access_token
        return client
    }

    func signOut() throws {
        generation += 1
        accountGeneration += 1
        refresh?.cancel()
        refresh = nil
        do { try item.write(nil) } catch { throw keychainError(error.status) }
        session = nil
        loaded = true
        markStored(false)
    }
}
