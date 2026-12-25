import Foundation

enum DocumentVaultError: Error, LocalizedError {
    case notFound
    case noSecrets

    var errorDescription: String? {
        switch self {
        case .notFound: return "that document is no longer saved"
        case .noSecrets: return "it has no numbers to show"
        }
    }
}

/// Where documents are kept on the phone, in Application Support (Files does not show it), every
/// file written with complete protection, so nothing in it can be read while the phone is locked:
///
/// - `documents.json`: what may be shown and searched - kind, person, title, plain fields and the
///   last 4 of each number.
/// - `secrets/<id>.reveal`: the full numbers and the CVV, sealed by the Secure Enclave key behind
///   Face ID (`SecretSealing`).
/// - `secrets/<id>.backup`: the same, sealed to the public half of a key pair made from his backup
///   passphrase, so the weekly backup carries them without asking for Face ID. Nothing on the
///   phone can open it: the private half exists only while he types the passphrase to restore.
///   Absent until a passphrase is set.
/// - `files/`: the scans, pictures and PDFs.
final class DocumentVault: @unchecked Sendable {
    let folder: URL
    let box: any SecretSealing
    let backupKeys: any BackupKeyStoring
    private let lock = NSLock()
    private var cache: [StoredDocument]?

    init(folder: URL, box: any SecretSealing, backupKeys: any BackupKeyStoring) {
        self.folder = folder
        self.box = box
        self.backupKeys = backupKeys
    }

    static func live(backupKeys: any BackupKeyStoring) -> DocumentVault {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return DocumentVault(folder: base.appendingPathComponent("Documents vault", isDirectory: true),
                             box: SecureEnclaveSecretBox(), backupKeys: backupKeys)
    }

    /// A vault in a new temporary folder with an in-memory box: tests and the self-test.
    static func temporary(box: any SecretSealing = MemorySecretBox(),
                          backupKeys: any BackupKeyStoring = MemoryBackupKeyStore()) -> DocumentVault {
        DocumentVault(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent("friday-vault-\(UUID().uuidString)", isDirectory: true),
                      box: box, backupKeys: backupKeys)
    }

    private var listURL: URL { folder.appendingPathComponent("documents.json") }
    private var secretsFolder: URL { folder.appendingPathComponent("secrets", isDirectory: true) }
    var filesFolder: URL { folder.appendingPathComponent("files", isDirectory: true) }

    // MARK: Documents

    /// Every document, oldest first.
    func all() throws -> [StoredDocument] {
        lock.lock(); defer { lock.unlock() }
        return try load()
    }

    var isEmpty: Bool {
        ((try? all()) ?? []).isEmpty
    }

    /// Saves the document. `secrets`, when given, replace its sealed fields (by `FieldKey` raw
    /// value); its last-4 copies are made from them here, so they always agree.
    func save(_ document: StoredDocument, secrets: [String: String]?) throws {
        lock.lock(); defer { lock.unlock() }
        var document = document
        if let secrets {
            let kept = secrets.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            var lastFour: [String: String] = [:]
            for (key, value) in kept {
                lastFour[key] = key == FieldKey.cvv.rawValue ? "" : SensitiveText.lastFour(value)
            }
            document.lastFour = lastFour
            try writeSecrets(kept, for: document.id)
        }
        var documents = try load()
        if let index = documents.firstIndex(where: { $0.id == document.id }) {
            documents[index] = document
        } else {
            documents.append(document)
        }
        try write(documents)
    }

    /// Removes the document, its sealed numbers and its files.
    func delete(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        var documents = try load()
        guard let index = documents.firstIndex(where: { $0.id == id }) else { throw DocumentVaultError.notFound }
        let removed = documents.remove(at: index)
        try write(documents)
        for file in removed.files {
            try? FileManager.default.removeItem(at: fileURL(file.name))
        }
        try? FileManager.default.removeItem(at: revealURL(id))
        try? FileManager.default.removeItem(at: backupURL(id))
    }

    // MARK: The sealed numbers

    /// The full numbers and the CVV, after Face ID, every time.
    func reveal(_ id: UUID, reason: String) async throws -> [String: String] {
        let sealed = lock.withLock { try? Data(contentsOf: revealURL(id)) }
        guard let sealed else { throw DocumentVaultError.noSecrets }
        let opened = try await box.open([sealed], reason: reason)
        guard let first = opened.first,
              let secrets = try? JSONDecoder().decode([String: String].self, from: first)
        else { throw SecretBoxError.unreadable }
        return secrets
    }

    /// The full numbers of several documents after one Face ID, by id: to tell whether a card
    /// about to be added is already saved.
    func reveal(_ ids: [UUID], reason: String) async throws -> [UUID: [String: String]] {
        let sealed = lock.withLock { ids.compactMap { id in (try? Data(contentsOf: revealURL(id))).map { (id, $0) } } }
        guard !sealed.isEmpty else { return [:] }
        let opened = try await box.open(sealed.map(\.1), reason: reason)
        var secrets: [UUID: [String: String]] = [:]
        for (index, data) in opened.enumerated() where index < sealed.count {
            if let values = try? JSONDecoder().decode([String: String].self, from: data) {
                secrets[sealed[index].0] = values
            }
        }
        return secrets
    }

    /// The backup's sealed copy of a document's numbers, or nil when there is none yet.
    func backupSecrets(_ id: UUID) -> Data? {
        lock.withLock { try? Data(contentsOf: backupURL(id)) }
    }

    /// Documents with numbers that the backup's key has not sealed yet - those saved before the
    /// passphrase was set. `sealMissingForBackup` seals them after one Face ID.
    func waitingForBackupSeal() -> [UUID] {
        lock.lock(); defer { lock.unlock() }
        let documents = (try? load()) ?? []
        return documents.filter { !$0.lastFour.isEmpty && !FileManager.default.fileExists(atPath: backupURL($0.id).path) }.map(\.id)
    }

    /// Seals every waiting document's numbers with the backup's key, after one Face ID.
    func sealMissingForBackup(reason: String) async throws -> Int {
        let waiting = waitingForBackupSeal()
        guard !waiting.isEmpty, let key = backupKeys.load() else { return 0 }
        let sealed = lock.withLock { waiting.compactMap { id in (try? Data(contentsOf: revealURL(id))).map { (id, $0) } } }
        guard !sealed.isEmpty else { return 0 }
        let opened = try await box.open(sealed.map(\.1), reason: reason)
        try lock.withLock {
            for (index, data) in opened.enumerated() {
                try writeProtected(try key.sealSecrets(data), to: backupURL(sealed[index].0))
            }
        }
        return opened.count
    }

    /// Restores a document from the backup: its numbers sealed again for this phone's Face ID key
    /// and for the backup's key.
    func restore(_ document: StoredDocument, secrets: [String: String]?) throws {
        try save(document, secrets: secrets ?? [:])
    }

    private func writeSecrets(_ secrets: [String: String], for id: UUID) throws {
        guard !secrets.isEmpty else {
            try? FileManager.default.removeItem(at: revealURL(id))
            try? FileManager.default.removeItem(at: backupURL(id))
            return
        }
        let plain = try JSONEncoder().encode(secrets)
        try writeProtected(try box.seal(plain), to: revealURL(id))
        if let key = backupKeys.load() {
            try writeProtected(try key.sealSecrets(plain), to: backupURL(id))
        } else {
            try? FileManager.default.removeItem(at: backupURL(id))
        }
    }

    private func revealURL(_ id: UUID) -> URL { secretsFolder.appendingPathComponent("\(id.uuidString).reveal") }
    private func backupURL(_ id: UUID) -> URL { secretsFolder.appendingPathComponent("\(id.uuidString).backup") }

    // MARK: Files

    /// Keeps a scan, picture or PDF and returns it as the document holds it.
    func addFile(_ data: Data, type: DocumentFile.FileType) throws -> DocumentFile {
        let name = "\(UUID().uuidString).\(type == .pdf ? "pdf" : "jpg")"
        try addFile(data, named: name)
        return DocumentFile(name: name, type: type)
    }

    /// Keeps a file under the name it had in the backup.
    func addFile(_ data: Data, named name: String) throws {
        lock.lock(); defer { lock.unlock() }
        try writeProtected(data, to: fileURL(name))
    }

    func fileData(_ name: String) -> Data? {
        lock.withLock { try? Data(contentsOf: fileURL(name)) }
    }

    func fileURL(_ name: String) -> URL {
        filesFolder.appendingPathComponent((name as NSString).lastPathComponent)
    }

    func removeFiles(_ names: [String]) {
        lock.withLock {
            for name in names { try? FileManager.default.removeItem(at: fileURL(name)) }
        }
    }


    // MARK: Wipe

    /// Everything gone: the documents, their files, their sealed numbers and the Face ID key.
    func wipe() {
        lock.withLock {
            try? FileManager.default.removeItem(at: folder)
            cache = []
        }
        box.destroy()
    }

    // MARK: Disk

    private func load() throws -> [StoredDocument] {
        if let cache { return cache }
        guard FileManager.default.fileExists(atPath: listURL.path) else {
            cache = []
            return []
        }
        let documents = try Self.decoder.decode(DocumentList.self, from: Data(contentsOf: listURL)).documents
        cache = documents
        return documents
    }

    private func write(_ documents: [StoredDocument]) throws {
        try writeProtected(try Self.encoder.encode(DocumentList(documents: documents)), to: listURL)
        cache = documents
    }

    private func writeProtected(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private struct DocumentList: Codable {
        var version = 1
        var documents: [StoredDocument]
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder = JSONDecoder()
}
