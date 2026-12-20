import Foundation
import Security

nonisolated protocol DriveCredentialStore: Sendable {
    func read(profile: String) throws -> Data?
    func write(_ data: Data?, profile: String) throws
}

/// The four Security calls this store makes, behind a seam so the migration
/// can be tested without touching a real keychain.
nonisolated struct KeychainAPI: Sendable {
    var copyMatching: @Sendable ([String: Any]) -> (status: OSStatus, data: Data?)
    var update: @Sendable ([String: Any], [String: Any]) -> OSStatus
    var add: @Sendable ([String: Any]) -> OSStatus
    var delete: @Sendable ([String: Any]) -> OSStatus

    /// Launch with `-ClipBuilderNoKeychain YES` to run without the keychain:
    /// a scratch copy of an ad-hoc build then never raises the login
    /// keychain's password prompt on a shared screen.
    static let disabledDefaultsKey = "ClipBuilderNoKeychain"

    /// The real keychain, unless this launch turned it off. A bare
    /// `-ClipBuilderNoKeychain` with no value counts too: UserDefaults
    /// ignores it, and the prompt it was meant to prevent then appears.
    /// `-ClipBuilderNoKeychain memory` keeps items in memory for this launch
    /// instead, so a scratch copy can sign in (Team Sync) and drive a flow
    /// end to end without the login keychain.
    static let system = UserDefaults.standard.string(forKey: disabledDefaultsKey) == "memory" ? memory
        : UserDefaults.standard.bool(forKey: disabledDefaultsKey)
        || bareFlag(in: Array(ProcessInfo.processInfo.arguments.dropFirst())) ? disabled : live

    /// Items by service and account, gone when the app quits.
    static let memory: KeychainAPI = {
        let store = MemoryKeychain()
        return KeychainAPI(
            copyMatching: { query in store.read(query) },
            update: { query, attributes in store.update(query, attributes) },
            add: { attributes in store.add(attributes) },
            delete: { query in store.delete(query) })
    }()

    /// The flag with no value after it: last, or followed by another flag.
    static func bareFlag(in arguments: [String]) -> Bool {
        arguments.indices.contains { index in
            arguments[index] == "-" + disabledDefaultsKey
                && (index == arguments.count - 1 || arguments[index + 1].hasPrefix("-"))
        }
    }

    /// No keychain at all: every key reads as absent, and saving one is
    /// refused so the app says so instead of pretending it was kept.
    static let disabled = KeychainAPI(
        copyMatching: { _ in (errSecItemNotFound, nil) },
        update: { _, _ in errSecItemNotFound },
        add: { _ in errSecInteractionNotAllowed },
        delete: { _ in errSecItemNotFound })

    static let live = KeychainAPI(
        copyMatching: { query in
            var value: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &value)
            return (status, value as? Data)
        },
        update: { query, attributes in
            SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        },
        add: { attributes in SecItemAdd(attributes as CFDictionary, nil) },
        delete: { query in SecItemDelete(query as CFDictionary) })
}

/// One item per profile in the shared keychain (`AppKeychain`).
nonisolated struct GoogleDriveKeychain: DriveCredentialStore {
    var service = "com.clipbuilder.google-drive"
    /// Injected by tests; the real Security framework otherwise.
    var api: KeychainAPI = .system

    private func item(_ profile: String) -> AppKeychain.Item {
        AppKeychain.Item(service: service, account: profile, api: api)
    }

    func read(profile: String) throws -> Data? {
        do { return try item(profile).read() } catch { throw GoogleDriveError.keychain(error.status) }
    }

    func write(_ data: Data?, profile: String) throws {
        do { try item(profile).write(data) } catch { throw GoogleDriveError.keychain(error.status) }
    }
}


/// The `memory` keychain: one dictionary behind a lock.
nonisolated final class MemoryKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    private func key(_ query: [String: Any]) -> String {
        "\(query[kSecAttrService as String] as? String ?? "")\u{1F}\(query[kSecAttrAccount as String] as? String ?? "")"
    }

    func read(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        lock.withLock { items[key(query)].map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil) }
    }

    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            let id = key(query)
            guard items[id] != nil else { return errSecItemNotFound }
            if let data = attributes[kSecValueData as String] as? Data { items[id] = data }
            return errSecSuccess
        }
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            let id = key(attributes)
            guard items[id] == nil else { return errSecDuplicateItem }
            items[id] = attributes[kSecValueData as String] as? Data ?? Data()
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock { items.removeValue(forKey: key(query)) == nil ? errSecItemNotFound : errSecSuccess }
    }
}
