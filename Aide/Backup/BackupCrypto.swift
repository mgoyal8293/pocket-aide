import CommonCrypto
import CryptoKit
import Foundation
import Security

enum BackupCryptoError: Error, LocalizedError, Equatable {
    case wrongPassphrase
    case damaged
    case passphraseTooShort
    case derivationFailed

    var errorDescription: String? {
        switch self {
        case .wrongPassphrase: return "that passphrase does not open this backup"
        case .damaged: return "part of the backup is damaged or was changed, so it was not used"
        case .passphraseTooShort: return "the passphrase must be at least \(BackupCrypto.shortestPassphrase) characters"
        case .derivationFailed: return "the key could not be made from the passphrase"
        }
    }
}

/// The backup's encryption: a 256-bit key made from his passphrase with PBKDF2-HMAC-SHA256
/// (600,000 iterations, a random 16-byte salt kept in the backup's manifest), and every file
/// sealed with AES-256-GCM, whose tag rejects a changed or cut-short file.
enum BackupCrypto {
    static let iterations = 600_000
    static let saltLength = 16
    static let shortestPassphrase = 8
    static let algorithm = "AES-256-GCM"
    static let derivation = "PBKDF2-HMAC-SHA256"

    /// The same passphrase typed on another phone gives the same key: it is taken in Unicode's
    /// composed form, and spaces at either end are dropped.
    static func normalized(_ passphrase: String) -> String {
        passphrase.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    static func newSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: saltLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            return Data(SymmetricKey(size: .bits128).withUnsafeBytes { Array($0) })
        }
        return Data(bytes)
    }

    static func deriveKey(passphrase raw: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let passphrase = normalized(raw)
        guard passphrase.count >= shortestPassphrase else { throw BackupCryptoError.passphraseTooShort }
        let password = Array(passphrase.utf8).map { CChar(bitPattern: $0) }
        let saltBytes = [UInt8](salt)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBufferPointer { passwordBuffer in
            saltBytes.withUnsafeBufferPointer { saltBuffer in
                derived.withUnsafeMutableBufferPointer { out in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.baseAddress, passwordBuffer.count,
                        saltBuffer.baseAddress, saltBuffer.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        out.baseAddress, out.count)
                }
            }
        }
        guard status == Int32(kCCSuccess) else { throw BackupCryptoError.derivationFailed }
        return SymmetricKey(data: derived)
    }

    static func seal(_ data: Data, key: SymmetricKey) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key).combined else { throw BackupCryptoError.damaged }
        return combined
    }

    static func open(_ data: Data, key: SymmetricKey) throws -> Data {
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
        } catch {
            throw BackupCryptoError.damaged
        }
    }

    /// A keyed fingerprint of a file's contents, so the next backup can tell what changed without
    /// the manifest giving anything away about what is in it.
    static func tag(_ data: Data, key: SymmetricKey) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: key)).base64EncodedString()
    }

    /// What the manifest keeps to tell a right passphrase from a wrong one.
    static let checkText = Data("Friday backup check".utf8)
}

/// The key made from his passphrase, with the salt and iteration count it was made with.
struct BackupKey: Codable, Equatable, Sendable {
    var key: Data
    var salt: Data
    var iterations: Int

    var symmetric: SymmetricKey { SymmetricKey(data: key) }

    static func make(passphrase: String, salt: Data, iterations: Int) throws -> BackupKey {
        let key = try BackupCrypto.deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        return BackupKey(key: key.withUnsafeBytes { Data($0) }, salt: salt, iterations: iterations)
    }
}

/// Where the phone keeps the passphrase's key, so the weekly backup runs without asking for it.
/// The passphrase itself is never kept.
protocol BackupKeyStoring: Sendable {
    func load() -> BackupKey?
    func save(_ key: BackupKey) throws
    func clear()
}

/// The Keychain, this device only, readable after the first unlock so a backup can run whenever
/// Friday is open.
struct KeychainBackupKeyStore: BackupKeyStoring {
    private let service = "io.github.mgoyal8293.pocketaide.backup"
    private let account = "backup-key"

    func load() -> BackupKey? {
        Keychain.read(service: service, account: account).flatMap { try? JSONDecoder().decode(BackupKey.self, from: $0) }
    }

    func save(_ key: BackupKey) throws {
        try Keychain.write(try JSONEncoder().encode(key), service: service, account: account,
                           accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
    }

    func clear() {
        Keychain.delete(service: service, account: account)
    }
}

final class MemoryBackupKeyStore: BackupKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var key: BackupKey?

    init(_ key: BackupKey? = nil) {
        self.key = key
    }

    func load() -> BackupKey? { lock.withLock { key } }
    func save(_ key: BackupKey) throws { lock.withLock { self.key = key } }
    func clear() { lock.withLock { key = nil } }
}
