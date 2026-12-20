import Foundation

/// Small REST/Auth adapter; no SDK or global session state. The caller owns
/// credentials (eventually Keychain) and can replace transport in every test.
nonisolated struct SupabaseClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    let baseURL: URL
    let apiKey: String
    var accessToken: String?
    private let transport: Transport

    init(baseURL: URL, apiKey: String, accessToken: String? = nil,
         transport: @escaping Transport = { try await SupabaseClient.urlSessionTransport($0) }) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.accessToken = accessToken
        self.transport = transport
    }

    static func urlSessionTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw SyncError.invalidRow("HTTP response") }
        return (data, response)
    }

    // Optional stored properties keep saved auth JSON forward/backward compatible.
    struct Session: Codable, Sendable {
        var access_token: String?
        var refresh_token: String?
        var expires_in: Int?
        var expires_at: Double?
        var email: String?
    }

    /// Configure the Supabase email template with {{ .Token }} for a typed code.
    /// https://supabase.com/docs/guides/auth/auth-email-passwordless
    func sendEmailCode(to email: String) async throws {
        _ = try await request(path: "auth/v1/otp", method: "POST", body: [
            "email": .string(TeamSignIn.email(email)), "create_user": .bool(true)
        ])
    }

    /// Supabase answers 403 `otp_expired` both for an expired code and for
    /// one that does not match; either way the user needs the newest code.
    func verifyEmailCode(email: String, code: String) async throws -> Session {
        let data: Data
        do {
            data = try await request(path: "auth/v1/verify", method: "POST", body: [
                "email": .string(TeamSignIn.email(email)), "token": .string(TeamSignIn.code(code)),
                "type": .string("email")
            ])
        } catch SyncError.http(403) {
            throw SyncError.codeRejected
        }
        let session = try JSONDecoder().decode(Session.self, from: data)
        guard let token = session.access_token, !token.isEmpty else { throw SyncError.invalidRow("access_token") }
        return session
    }

    func refreshSession(refreshToken: String) async throws -> Session {
        let data = try await request(path: "auth/v1/token", method: "POST",
                                     query: [.init(name: "grant_type", value: "refresh_token")],
                                     body: ["refresh_token": .string(refreshToken)])
        let session = try JSONDecoder().decode(Session.self, from: data)
        guard let token = session.access_token, !token.isEmpty else { throw SyncError.invalidRow("access_token") }
        return session
    }

    func schemaVersion() async throws -> Int {
        try await serverSchema().version
    }

    /// The server's schema and the oldest client schema it still accepts.
    /// A server without `min_client_version` (before 2026-12-14) answers 400 to
    /// that column and is read as accepting only its own version.
    func serverSchema() async throws -> SyncSchemaGate.Server {
        struct Row: Decodable { let version: Int; let min_client_version: Int? }
        let data: Data
        do {
            data = try await request(path: "rest/v1/schema_version", query: [
                .init(name: "select", value: "version,min_client_version"), .init(name: "id", value: "eq.1")
            ])
        } catch SyncError.http(400) {
            data = try await request(path: "rest/v1/schema_version", query: [
                .init(name: "select", value: "version"), .init(name: "id", value: "eq.1")
            ])
        }
        let rows = try JSONDecoder().decode([Row].self, from: data)
        guard rows.count == 1, let row = rows.first, row.version > 0 else {
            throw SyncError.invalidRow("schema_version")
        }
        return .init(version: row.version, minClientVersion: row.min_client_version)
    }

    /// Whether the server has `table`: a read of no rows. PostgREST
    /// answers 404 for a table it does not know (400 for a missing
    /// column); anything else is thrown.
    func hasTable(_ table: String) async throws -> Bool {
        do {
            _ = try await request(path: "rest/v1/\(table)", query: [
                .init(name: "select", value: "sync_id"), .init(name: "limit", value: "0")
            ])
            return true
        } catch SyncError.http(let status) where status == 404 || status == 400 {
            return false
        }
    }

    /// The schema gate before binding or syncing: `SyncSchemaGate.admit`
    /// with this server's schema and its tables.
    func admitSync(client: Int, requiredServer: Int?) async throws {
        let server = try await serverSchema()
        try await SyncSchemaGate.admit(server, client: client, requiredServer: requiredServer) { table in
            try await self.hasTable(table)
        }
    }

    func push(_ wire: SyncMapping.WireRow, table: SyncTable = .lessons) async throws {
        try await push([wire], table: table)
    }

    func push(_ rows: [SyncMapping.WireRow], table: SyncTable = .lessons) async throws {
        guard !rows.isEmpty else { return }
        // PostgREST array inserts require the same keys on every object. Rows
        // go out grouped by their key set rather than padded with nulls: a
        // padded delete would send NULL for every column, which a NOT NULL
        // column (transcript_picks.kept) rejects with a 400 for the whole batch.
        var groups: [Set<String>: [SyncMapping.WireRow]] = [:]
        var order: [Set<String>] = []
        for row in rows {
            let keys = Set(row.keys)
            if groups[keys] == nil { order.append(keys) }
            groups[keys, default: []].append(row)
        }
        for keys in order {
            _ = try await request(path: "rest/v1/\(table.name)", method: "POST",
                                  query: [.init(name: "on_conflict", value: "sync_id")],
                                  encodedBody: try JSONEncoder().encode(groups[keys] ?? []),
                                  prefer: "resolution=merge-duplicates,return=minimal")
        }
    }

    /// Keyset pagination includes sync_id so equal server stamps never skip rows.
    func pull(scope: SyncScope, after cursor: SyncCursor?, limit: Int, table: SyncTable = .lessons) async throws -> [SyncMapping.WireRow] {
        var query: [URLQueryItem] = [
            .init(name: "select", value: "*"),
            .init(name: "team_id", value: "eq.\(scope.teamID.uuidString.lowercased())"),
            .init(name: "profile_id", value: "eq.\(scope.profileID.uuidString.lowercased())"),
            .init(name: "order", value: "server_updated_at.asc,sync_id.asc"),
            .init(name: "limit", value: String(limit))
        ]
        if let cursor {
            query.append(.init(name: "or", value:
                "(server_updated_at.gt.\(cursor.timestamp),and(server_updated_at.eq.\(cursor.timestamp),sync_id.gt.\(cursor.syncID)))"))
        }
        let data = try await request(path: "rest/v1/\(table.name)", query: query)
        let rows = try JSONDecoder().decode([SyncMapping.WireRow].self, from: data)
        // Reject malformed or mis-scoped pages before the database sees them.
        var previous = cursor
        for row in rows {
            let next = try SyncMapping.cursor(row, scope: scope)
            if let previous {
                guard try next.isAfter(previous) else {
                    throw SyncError.invalidRow("cursor order")
                }
            }
            previous = next
        }
        return rows
    }

    /// - Parameter quiet: statuses the caller handles itself (a 404 from a
    ///   server without a newer function), kept out of the Errors log.
    func request(path: String, method: String = "GET", query: [URLQueryItem] = [],
                         body: SyncMapping.WireRow? = nil, encodedBody: Data? = nil, prefer: String? = nil,
                         quiet: Set<Int> = []) async throws -> Data {
        try Task.checkCancellation()
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = query.isEmpty ? nil : query
        // URLComponents leaves '+' literal, but PostgREST decodes query strings
        // as form data. Preserve timestamp timezone offsets as %2B, not spaces.
        if let encoded = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components?.url else { throw SyncError.invalidRow("URL") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "apikey")
        if let accessToken { request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        if let encodedBody { request.httpBody = encodedBody }
        else if let body { request.httpBody = try JSONEncoder().encode(body) }
        if request.httpBody != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            // PostgREST says why (an unknown column, a constraint); without it a
            // 400 cannot be diagnosed. Its message never carries the token.
            let reason = String(decoding: data.prefix(600), as: UTF8.self)
            if !quiet.contains(response.statusCode) {
                ErrorLog.record("Team sync", "HTTP \(response.statusCode) for \(method) \(path): \(reason)")
            }
            // Supabase answers 429 when codes or calls come too fast.
            if response.statusCode == 429 { throw SyncError.rateLimited }
            throw SyncError.http(response.statusCode)
        }
        return data
    }
}

/// What the Team sign-in fields send. A pasted code can carry spaces or a
/// newline, and Supabase compares the code exactly, so only its digits go out.
nonisolated enum TeamSignIn {
    /// The code length the Clip Builder Supabase project sends (auth config
    /// `mailer_otp_length`). Supabase allows 6 to 10.
    static let codeLength = 8
    static let codeLengths = 6...10

    static func email(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func code(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { ("0"..."9").contains($0) }.map(Character.init))
    }

    static func canVerify(_ raw: String) -> Bool {
        codeLengths.contains(code(raw).count)
    }
}
