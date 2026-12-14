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

    /// `length` bytes from the passphrase: the first 32 are the files' key, the next 32 the seed of
    /// the key pair the documents' numbers are sealed to.
    static func deriveKeyMaterial(passphrase raw: String, salt: Data, iterations: Int, length: Int = 64) throws -> Data {
        let passphrase = normalized(raw)
        guard passphrase.count >= shortestPassphrase else { throw BackupCryptoError.passphraseTooShort }
        let password = Array(passphrase.utf8).map { CChar(bitPattern: $0) }
        let saltBytes = [UInt8](salt)
        var derived = [UInt8](repeating: 0, count: length)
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
        return Data(derived)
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

/// What the phone keeps from his passphrase so the weekly backup runs without asking for it: the
/// files' key, and only the public half of the key pair the documents' numbers are sealed to. The
/// private half is made from the passphrase each time it is typed and never kept, so the backup's
/// copy of the numbers cannot be opened on the phone - only with the passphrase.
struct BackupKey: Codable, Equatable, Sendable {
    var key: Data
    var salt: Data
    var iterations: Int
    /// Curve25519 key agreement public key the numbers are sealed to.
    var secretsPublic: Data

    var symmetric: SymmetricKey { SymmetricKey(data: key) }

    static func make(passphrase: String, salt: Data, iterations: Int) throws -> BackupKey {
        try BackupUnlock.make(passphrase: passphrase, salt: salt, iterations: iterations).key
    }

    /// Seals a document's numbers so only the passphrase opens them: a one-time Curve25519 key
    /// agreement with `secretsPublic`, HKDF-SHA256, AES-256-GCM.
    func sealSecrets(_ data: Data) throws -> Data {
        let target = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: secretsPublic)
        let oneTime = Curve25519.KeyAgreement.PrivateKey()
        let shared = try oneTime.sharedSecretFromKeyAgreement(with: target)
        let key = BackupUnlock.derive(shared, oneTimePublic: oneTime.publicKey.rawRepresentation)
        return oneTime.publicKey.rawRepresentation + (try BackupCrypto.seal(data, key: key))
    }
}

/// The passphrase typed: the stored key, and the private key that opens the numbers. Held only
/// while a restore or setup runs.
struct BackupUnlock: @unchecked Sendable {
    let key: BackupKey
    let secretsPrivate: Curve25519.KeyAgreement.PrivateKey

    static func make(passphrase: String, salt: Data, iterations: Int) throws -> BackupUnlock {
        let material = try BackupCrypto.deriveKeyMaterial(passphrase: passphrase, salt: salt, iterations: iterations)
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: material.suffix(32))
        let key = BackupKey(key: Data(material.prefix(32)), salt: salt, iterations: iterations,
                            secretsPublic: privateKey.publicKey.rawRepresentation)
        return BackupUnlock(key: key, secretsPrivate: privateKey)
    }

    func openSecrets(_ sealed: Data) throws -> Data {
        guard sealed.count > 32 else { throw BackupCryptoError.damaged }
        let oneTimePublic = Data(sealed.prefix(32))
        do {
            let other = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: oneTimePublic)
            let shared = try secretsPrivate.sharedSecretFromKeyAgreement(with: other)
            return try BackupCrypto.open(Data(sealed.dropFirst(32)), key: Self.derive(shared, oneTimePublic: oneTimePublic))
        } catch {
            throw BackupCryptoError.damaged
        }
    }

    static func derive(_ shared: SharedSecret, oneTimePublic: Data) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: oneTimePublic,
                                       sharedInfo: Data("Friday backup secrets".utf8), outputByteCount: 32)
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
