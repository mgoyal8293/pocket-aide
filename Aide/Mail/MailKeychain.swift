import Foundation
import Security

/// The Gmail settings Friday keeps: the OAuth client ID he pastes in, the accounts signed in, and
/// each account's refresh token. All in the iOS Keychain, readable after the phone's first unlock
/// (so the background refresh can use them) and never moved to another device.
protocol MailSecrets: AnyObject, Sendable {
    func string(_ key: String) -> String?
    func set(_ value: String?, for key: String)
    func removeAll()
}

/// The Keychain, under one service name, with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
final class KeychainMailSecrets: MailSecrets, @unchecked Sendable {
    let service: String

    init(service: String = "io.github.mgoyal8293.pocketaide.gmail") {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    func string(_ key: String) -> String? {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func set(_ value: String?, for key: String) {
        guard let value else {
            SecItemDelete(query(key) as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(key)
            add.merge(attributes) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func removeAll() {
        let all: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: service]
        SecItemDelete(all as CFDictionary)
    }
}

/// In memory, for tests.
final class MemoryMailSecrets: MailSecrets, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    init(_ values: [String: String] = [:]) {
        self.values = values
    }

    func string(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }

    func set(_ value: String?, for key: String) {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        values = [:]
    }
}

/// The Gmail settings, read and written through `MailSecrets`.
struct MailKeychain: Sendable {
    let secrets: any MailSecrets

    private static let clientIDKey = "clientID"
    private static let accountsKey = "accounts"
    private static func tokenKey(_ account: String) -> String { "refresh:" + account.lowercased() }

    var clientID: String? {
        let value = secrets.string(Self.clientIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty ?? true) ? nil : value
    }

    func setClientID(_ value: String?) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        secrets.set((trimmed?.isEmpty ?? true) ? nil : trimmed, for: Self.clientIDKey)
    }

    var accounts: [MailAccount] {
        guard let text = secrets.string(Self.accountsKey), let data = text.data(using: .utf8),
              let accounts = try? JSONDecoder().decode([MailAccount].self, from: data)
        else { return [] }
        return accounts
    }

    func setAccounts(_ accounts: [MailAccount]) {
        guard let data = try? JSONEncoder().encode(accounts), let text = String(data: data, encoding: .utf8) else { return }
        secrets.set(accounts.isEmpty ? nil : text, for: Self.accountsKey)
    }

    func refreshToken(_ account: String) -> String? {
        secrets.string(Self.tokenKey(account))
    }

    func setRefreshToken(_ token: String?, for account: String) {
        secrets.set(token, for: Self.tokenKey(account))
    }

    /// Adds or updates an account: a new sign-in clears "sign in again".
    func signedIn(_ address: String, refreshToken: String) {
        setRefreshToken(refreshToken, for: address)
        var all = accounts
        if let index = all.firstIndex(where: { $0.address.lowercased() == address.lowercased() }) {
            all[index].needsSignIn = false
        } else {
            all.append(MailAccount(address: address))
        }
        setAccounts(all)
    }

    func markSignedOut(_ address: String) {
        var all = accounts
        guard let index = all.firstIndex(where: { $0.address.lowercased() == address.lowercased() }) else { return }
        all[index].needsSignIn = true
        setAccounts(all)
    }

    func remove(_ address: String) {
        setRefreshToken(nil, for: address)
        setAccounts(accounts.filter { $0.address.lowercased() != address.lowercased() })
    }

    /// Every account and token goes; the client ID stays, so signing in again needs no pasting.
    func removeAllAccounts() {
        for account in accounts {
            setRefreshToken(nil, for: account.address)
        }
        setAccounts([])
    }
}
