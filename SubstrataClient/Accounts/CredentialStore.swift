import Foundation
import Security

/// A saved username and password for one server.
struct Credentials: Hashable, Sendable {
    var username: String
    var password: String
}

/// Where saved logins live. The app uses the Keychain; tests use `InMemoryCredentialStore`.
/// One login per server host, as upstream does per domain.
protocol CredentialStore: Sendable {
    func load(host: String) -> Credentials?
    func save(_ credentials: Credentials, host: String) throws
    func delete(host: String) throws
}

struct KeychainError: Error, CustomStringConvertible {
    let status: OSStatus
    var description: String {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "Keychain error \(status): \(message)"
    }
}

/// Stores logins as Keychain internet passwords, keyed by server host.
/// Items are readable after first unlock and stay on this device (no iCloud sync).
struct KeychainCredentialStore: CredentialStore {
    private func query(host: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrServer as String: host,
            kSecAttrProtocol as String: kSecAttrProtocolHTTPS, // Marks it as a Substrata server login.
        ]
    }

    func load(host: String) -> Credentials? {
        var q = query(host: host)
        q[kSecReturnAttributes as String] = true
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let item = result as? [String: Any],
              let username = item[kSecAttrAccount as String] as? String,
              let data = item[kSecValueData as String] as? Data,
              let password = String(data: data, encoding: .utf8)
        else { return nil }
        return Credentials(username: username, password: password)
    }

    func save(_ credentials: Credentials, host: String) throws {
        try delete(host: host)
        var q = query(host: host)
        q[kSecAttrAccount as String] = credentials.username
        q[kSecValueData as String] = Data(credentials.password.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete(host: String) throws {
        let status = SecItemDelete(query(host: host) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// Keeps logins in memory only. For tests and previews.
final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Credentials]

    init(_ items: [String: Credentials] = [:]) { self.items = items }

    func load(host: String) -> Credentials? { lock.withLock { items[host] } }
    func save(_ credentials: Credentials, host: String) throws { lock.withLock { items[host] = credentials } }
    func delete(host: String) throws { lock.withLock { _ = items.removeValue(forKey: host) } }
}
