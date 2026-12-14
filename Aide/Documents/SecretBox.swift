import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum SecretBoxError: Error, LocalizedError, Equatable {
    case notAvailable
    case cancelled
    case unreadable
    case keyMissing

    var errorDescription: String? {
        switch self {
        case .notAvailable: return "this iPhone can't protect them with Face ID"
        case .cancelled: return "Face ID was cancelled"
        case .unreadable: return "they could not be opened"
        case .keyMissing: return "the key that locks them is no longer on this iPhone; restore from your backup to get them back"
        }
    }
}

/// Seals the sensitive fields so only Face ID (or the passcode) opens them. Sealing needs no Face
/// ID, so saving a card never asks; opening asks every time.
protocol SecretSealing: Sendable {
    func seal(_ data: Data) throws -> Data
    /// Opens all of `sealed` after one Face ID check, shown with `reason`.
    func open(_ sealed: [Data], reason: String) async throws -> [Data]
    /// Forgets the key, for the wipe.
    func destroy()
}

/// The Secure Enclave's key behind Face ID: each field set is sealed to its public half (P-256
/// key agreement with a new key each time, HKDF-SHA256, AES-256-GCM), and only the Secure
/// Enclave, after Face ID or the passcode, can open it. The key's handle is kept in the Keychain
/// for this device only; it never leaves the Secure Enclave.
final class SecureEnclaveSecretBox: SecretSealing, @unchecked Sendable {
    private let service = "io.github.mgoyal8293.pocketaide.documents"
    private let account = "reveal-key"
    private let lock = NSLock()

    static var isAvailable: Bool { SecureEnclave.isAvailable }

    func seal(_ data: Data) throws -> Data {
        let publicKey = try lock.withLock { try keyHandle().publicKey }
        return try Self.seal(data, to: publicKey)
    }

    func open(_ sealed: [Data], reason: String) async throws -> [Data] {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        do {
            _ = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            throw SecretBoxError.cancelled
        }
        let data = try lock.withLock { () throws -> Data in
            guard let stored = Keychain.read(service: service, account: account) else { throw SecretBoxError.keyMissing }
            return stored
        }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data, authenticationContext: context)
        return try sealed.map { item in
            try Self.open(item, with: { other in try key.sharedSecretFromKeyAgreement(with: other) })
        }
    }

    func destroy() {
        lock.withLock { Keychain.delete(service: service, account: account) }
    }

    /// The key's handle, made the first time a field is sealed.
    private func keyHandle() throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
        guard SecureEnclave.isAvailable else { throw SecretBoxError.notAvailable }
        if let data = Keychain.read(service: service, account: account) {
            return try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data)
        }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &error)
        else { throw SecretBoxError.notAvailable }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        try Keychain.write(key.dataRepresentation, service: service, account: account,
                           accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        return key
    }

    // MARK: The sealed format: 65-byte one-time public key, then AES-GCM's nonce, text and tag.

    static func seal(_ data: Data, to publicKey: P256.KeyAgreement.PublicKey) throws -> Data {
        let oneTime = P256.KeyAgreement.PrivateKey()
        let shared = try oneTime.sharedSecretFromKeyAgreement(with: publicKey)
        let key = derive(shared, oneTimePublic: oneTime.publicKey.x963Representation)
        guard let combined = try AES.GCM.seal(data, using: key).combined else { throw SecretBoxError.unreadable }
        return oneTime.publicKey.x963Representation + combined
    }

    static func open(_ sealed: Data, with agree: (P256.KeyAgreement.PublicKey) throws -> SharedSecret) throws -> Data {
        guard sealed.count > 65 else { throw SecretBoxError.unreadable }
        let publicData = sealed.prefix(65)
        let body = sealed.dropFirst(65)
        let oneTimePublic = try P256.KeyAgreement.PublicKey(x963Representation: publicData)
        let shared = try agree(oneTimePublic)
        let key = derive(shared, oneTimePublic: Data(publicData))
        return try AES.GCM.open(AES.GCM.SealedBox(combined: Data(body)), using: key)
    }

    private static func derive(_ shared: SharedSecret, oneTimePublic: Data) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: oneTimePublic,
                                       sharedInfo: Data("Friday document secrets".utf8), outputByteCount: 32)
    }
}

/// A box with an ordinary key in memory and no Face ID: tests only. `opens` counts the Face ID
/// checks a real box would have asked for; `refuse` stands in for a cancelled Face ID.
final class MemorySecretBox: SecretSealing, @unchecked Sendable {
    private let key = SymmetricKey(size: .bits256)
    private let lock = NSLock()
    private var _opens = 0
    var refuse = false

    init() {}

    var opens: Int { lock.withLock { _opens } }

    func seal(_ data: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key).combined else { throw SecretBoxError.unreadable }
        return combined
    }

    func open(_ sealed: [Data], reason: String) async throws -> [Data] {
        if refuse { throw SecretBoxError.cancelled }
        lock.withLock { _opens += 1 }
        return try sealed.map { try AES.GCM.open(AES.GCM.SealedBox(combined: $0), using: key) }
    }

    func destroy() {}
}

/// The few Keychain calls Friday makes: generic passwords, this device only.
enum Keychain {
    static func read(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func write(_ data: Data, service: String, account: String, accessible: CFString) throws {
        delete(service: service, account: account)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: accessible,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "the Keychain refused it (\(status))"])
        }
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
