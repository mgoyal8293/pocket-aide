import Foundation

enum BackupError: Error, LocalizedError, Equatable {
    case notSetUp
    case noBackupHere
    case otherPassphrase
    case missing(String)
    case busy

    var errorDescription: String? {
        switch self {
        case .notSetUp: return "backup isn't set up yet: pick a folder in iCloud Drive and set a passphrase in Documents > Backup"
        case .noBackupHere: return "there is no Friday backup in that folder"
        case .otherPassphrase: return "the backup in that folder was made with a different passphrase"
        case .missing(let path): return "the backup is missing \(path)"
        case .busy: return "a backup is already running"
        }
    }
}

/// What the backup folder's `manifest.json` holds, in plain text: how the backup is locked (never
/// the key), a check value only the right passphrase opens, and a keyed fingerprint of each sealed
/// file so the next backup writes only what changed.
struct BackupManifest: Codable, Equatable, Sendable {
    var format = 1
    var app = "Friday"
    var algorithm = BackupCrypto.algorithm
    var keyDerivation = BackupCrypto.derivation
    var iterations: Int
    var salt: Data
    var check: Data
    var updatedAt: Date?
    var updatedBy: String?
    /// The install that wrote last; a restore takes its settings.
    var updatedByInstall: String?
    var items: [String: String] = [:]
    var counts: BackupCounts?
}

/// One Friday install, as written in the backup folder's `devices` folder.
struct DeviceRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var setUpAt: Date
    var lastBackup: Date?
    var removed = false
    var removedAt: Date?
    var removedBy: String?
}

/// A document as the backup holds it: the record, and its numbers sealed with the backup's key.
struct DocumentBackupItem: Codable, Equatable, Sendable {
    var document: StoredDocument
    var secrets: Data?
}

struct BackupReport: Equatable, Sendable {
    var written: Int
    var unchanged: Int
    var removed: Int
    var counts: BackupCounts
    /// Documents whose numbers wait for one Face ID before the backup can carry them.
    var waitingForFaceID: Int
    var at: Date

    var line: String {
        var text = "Backed up \(counts.line). \(written) file\(written == 1 ? "" : "s") written, \(unchanged) unchanged."
        if waitingForFaceID > 0 {
            text += " The numbers of \(waitingForFaceID) document\(waitingForFaceID == 1 ? "" : "s") are not in it yet: tap Back up now in Documents > Backup and confirm with Face ID."
        }
        return text
    }
}

/// Where the backup is kept and when it last ran, on this phone.
final class BackupSettings: @unchecked Sendable {
    enum Keys {
        static let folderBookmark = "backupFolderBookmark"
        static let lastBackup = "backupLast"
        static let lastProblem = "backupLastProblem"
        static let installID = "backupInstallID"
        static let deviceName = "backupDeviceName"
        static let setUpAt = "backupInstallSetUpAt"
        static let restoreOfferDone = "backupRestoreOfferDone"
        static let wipedNotice = "backupWipedNotice"
        static let ownedPaths = "backupOwnedPaths"
    }

    /// The files this phone put in the backup last time: the only ones a backup may delete.
    var ownedPaths: Set<String> {
        get { Set(defaults.stringArray(forKey: Keys.ownedPaths) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Keys.ownedPaths) }
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var lastBackup: Date? {
        get { defaults.object(forKey: Keys.lastBackup) as? Date }
        set { defaults.set(newValue, forKey: Keys.lastBackup) }
    }

    var lastProblem: String? {
        get { defaults.string(forKey: Keys.lastProblem) }
        set { defaults.set(newValue, forKey: Keys.lastProblem) }
    }

    /// This install's own name in the device list, made the first time it is asked for.
    var installID: String {
        if let id = defaults.string(forKey: Keys.installID) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Keys.installID)
        return id
    }

    var deviceName: String {
        get { defaults.string(forKey: Keys.deviceName) ?? "iPhone" }
        set { defaults.set(newValue, forKey: Keys.deviceName) }
    }

    var setUpAt: Date {
        if let date = defaults.object(forKey: Keys.setUpAt) as? Date { return date }
        let date = Date()
        defaults.set(date, forKey: Keys.setUpAt)
        return date
    }

    var restoreOfferDone: Bool {
        get { defaults.bool(forKey: Keys.restoreOfferDone) }
        set { defaults.set(newValue, forKey: Keys.restoreOfferDone) }
    }

    var wipedNotice: Bool {
        get { defaults.bool(forKey: Keys.wipedNotice) }
        set { defaults.set(newValue, forKey: Keys.wipedNotice) }
    }

    func setFolder(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(bookmark, forKey: Keys.folderBookmark)
    }

    func pickedFolder() -> URL? {
        guard let data = defaults.data(forKey: Keys.folderBookmark) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale, let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(fresh, forKey: Keys.folderBookmark)
        }
        return url
    }
}


/// The weekly backup to the iCloud Drive folder he picked once, its restore, and the device list.
///
/// Layout, in a "Friday backup" folder inside the one he picked:
/// - `manifest.json` - how it is locked, and a fingerprint per file (plain, no contents).
/// - `index.txt` - what is in it, readable, with no numbers.
/// - `documents/`, `files/`, `note-pictures/` - one sealed file per document, scan and picture.
/// - `installs/<install>/notes.sealed`, `medicines.sealed`, `settings.sealed` - each install's own,
///   so two phones backing up to one folder never write over each other.
/// - `devices/<install>.json` - each install's name and last backup, and whether it was removed.
///
/// Everything is sealed with AES-256-GCM under the passphrase's key; a document's numbers are
/// sealed again inside it so that only the passphrase opens them. Only what changed is written. A
/// backup never deletes what another phone wrote: it removes only files this phone held and has
/// since deleted. Setting the passphrase on a folder that already holds a backup first brings that
/// backup onto this phone.
final class BackupService: @unchecked Sendable {
    static let folderName = "Friday backup"
    static let interval: TimeInterval = 7 * 24 * 60 * 60

    let phone: PhoneData
    let keys: any BackupKeyStoring
    let settings: BackupSettings
    let limits: WaitLimits
    let now: @Sendable () -> Date
    /// The folder to use instead of the picked one: tests.
    var folderOverride: (any BackupFolder)?
    /// PBKDF2 iterations for a new backup; tests use fewer to run quickly. A restore always uses
    /// the count the backup's manifest records.
    var iterations = BackupCrypto.iterations
    private let lock = NSLock()
    private var running = false

    init(phone: PhoneData, keys: any BackupKeyStoring, settings: BackupSettings, limits: WaitLimits = .standard,
         now: @escaping @Sendable () -> Date = { Date() }, folder: (any BackupFolder)? = nil) {
        self.phone = phone
        self.keys = keys
        self.settings = settings
        self.limits = limits
        self.now = now
        self.folderOverride = folder
    }

    func folder() -> (any BackupFolder)? {
        if let folderOverride { return folderOverride }
        return settings.pickedFolder().map(PickedBackupFolder.init)
    }

    var hasPassphrase: Bool { keys.load() != nil }
    var isSetUp: Bool { folder() != nil && hasPassphrase }
    var thisDeviceID: String { settings.installID }

    func isDue(at date: Date) -> Bool {
        guard isSetUp else { return false }
        guard let last = settings.lastBackup else { return true }
        return date.timeIntervalSince(last) >= Self.interval || date < last
    }

    /// This install's own notes, medicines and settings in the folder.
    static func ownPath(_ install: String, _ name: String) -> String {
        "installs/\(install)/\(name).sealed"
    }

    // MARK: Setting up

    /// Locks the backup with his passphrase. A folder that already holds a backup keeps its salt,
    /// so the passphrase must be the one it was made with, and what it holds comes onto this phone
    /// first - nothing in it is lost. Returns how much came in, when anything did.
    @discardableResult
    func setUp(passphrase: String) async throws -> BackupCounts? {
        guard let folder = folder() else { throw BackupError.notSetUp }
        let iterations = self.iterations
        return try await timed(limits.backup) { [self] () throws -> BackupCounts? in
            let root = try Self.root(in: folder)
            if let manifest = try Self.manifest(in: folder, root: root) {
                let unlock = try BackupUnlock.make(passphrase: passphrase, salt: manifest.salt, iterations: manifest.iterations)
                try Self.verify(manifest, key: unlock.key)
                try keys.save(unlock.key)
                let counts = try Self.restoreAll(from: folder, root: root, manifest: manifest, key: unlock.key, unlock: unlock,
                                                 into: phone, merging: true)
                try writeDevice(in: folder, lastBackup: settings.lastBackup)
                return manifest.items.isEmpty ? nil : counts
            }
            let key = try BackupKey.make(passphrase: passphrase, salt: BackupCrypto.newSalt(), iterations: iterations)
            let manifest = BackupManifest(iterations: key.iterations, salt: key.salt,
                                          check: try BackupCrypto.seal(BackupCrypto.checkText, key: key.symmetric))
            try folder.write(root + "manifest.json", try Self.encoder.encode(manifest))
            try keys.save(key)
            try writeDevice(in: folder, lastBackup: settings.lastBackup)
            return nil
        }
    }

    // MARK: Backing up

    /// The weekly backup, when it is due.
    func backUpIfDue() async -> BackupReport? {
        guard isDue(at: now()) else { return nil }
        return try? await backUp()
    }

    /// A backup now: only what changed is written.
    func backUp() async throws -> BackupReport {
        guard let folder = folder(), let key = keys.load() else { throw BackupError.notSetUp }
        try lock.withLock {
            guard !running else { throw BackupError.busy }
            running = true
        }
        defer { lock.withLock { running = false } }
        do {
            let report = try await timed(limits.backup) { [self] () throws -> BackupReport in try run(folder: folder, key: key) }
            settings.lastBackup = report.at
            settings.lastProblem = nil
            return report
        } catch {
            settings.lastProblem = "The last backup failed: \(error.localizedDescription)."
            throw error
        }
    }

    private func run(folder: any BackupFolder, key: BackupKey) throws -> BackupReport {
        let root = try Self.root(in: folder)
        guard var manifest = try Self.manifest(in: folder, root: root) else { throw BackupError.notSetUp }
        guard manifest.salt == key.salt else { throw BackupError.otherPassphrase }
        let symmetric = key.symmetric
        let at = now()
        let install = thisDeviceID
        var wanted: [String: String] = [:]
        var written = 0
        var unchanged = 0
        var waiting = 0

        func put(_ path: String, tag: String, load: () throws -> Data?) throws {
            if manifest.items[path] == tag {
                wanted[path] = tag
                unchanged += 1
                return
            }
            guard let plain = try load() else { return }
            try folder.write(root + path, try BackupCrypto.seal(plain, key: symmetric))
            wanted[path] = tag
            written += 1
        }
        func putData(_ path: String, _ plain: Data) throws {
            try put(path, tag: BackupCrypto.tag(plain, key: symmetric)) { plain }
        }

        for document in try phone.vault.all() {
            let secrets = phone.vault.backupSecrets(document.id)
            if secrets == nil, !document.lastFour.isEmpty { waiting += 1 }
            try putData("documents/\(document.id.uuidString).sealed",
                        try Self.encoder.encode(DocumentBackupItem(document: document, secrets: secrets)))
            for file in document.files {
                // A kept file never changes under its name, so its name is its fingerprint.
                try put("files/\(file.name).sealed", tag: "file:" + file.name) { phone.vault.fileData(file.name) }
            }
        }
        try putData(Self.ownPath(install, "notes"), try phone.notesData())
        for name in phone.notePictureNames() {
            try put("note-pictures/\(name).sealed", tag: "file:" + name) { phone.noteImages.data(name) }
        }
        try putData(Self.ownPath(install, "medicines"), try phone.medicinesData())
        try putData(Self.ownPath(install, "settings"), try phone.settingsData())

        // Only what this phone held and has since deleted is removed; what another phone wrote stays.
        let owned = settings.ownedPaths
        var removed = 0
        var items = manifest.items
        for path in manifest.items.keys where wanted[path] == nil && owned.contains(path) {
            try? folder.remove(root + path)
            items[path] = nil
            removed += 1
        }
        for (path, tag) in wanted { items[path] = tag }
        let counts = phone.counts()
        manifest.items = items
        manifest.updatedAt = at
        manifest.updatedBy = settings.deviceName
        manifest.updatedByInstall = install
        manifest.counts = counts
        try folder.write(root + "manifest.json", try Self.encoder.encode(manifest))
        settings.ownedPaths = Set(wanted.keys)
        try folder.write(root + "index.txt", Data(index(counts: counts, at: at).utf8))
        try writeDevice(in: folder, lastBackup: at)
        return BackupReport(written: written, unchanged: unchanged, removed: removed, counts: counts,
                            waitingForFaceID: waiting, at: at)
    }

    /// What is in the backup, readable without the passphrase: titles, whose and counts, never a
    /// number.
    func index(counts: BackupCounts, at: Date) -> String {
        let formatter = ISO8601DateFormatter()
        var lines = [
            "Friday backup",
            "Last backup: \(formatter.string(from: at)) from \(settings.deviceName).",
            "Everything here is locked with your passphrase (\(BackupCrypto.algorithm), key from \(BackupCrypto.derivation)). Without the passphrase it cannot be read, by anyone, including Friday.",
            "",
            "Documents: \(counts.documents) (\(counts.documentFiles) files)",
        ]
        let documents = ((try? phone.vault.all()) ?? []).sorted { ($0.person, $0.title) < ($1.person, $1.title) }
        for document in documents {
            lines.append("- \(Self.withoutNumbers(document.title)) (\(document.kind.title), \(document.person))")
        }
        lines += [
            "",
            "Notes: \(counts.notes) (\(counts.notePictures) pictures)",
            "Medicines: \(counts.medicines)",
            "Settings: \(counts.settings)",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    static func withoutNumbers(_ text: String) -> String {
        SensitiveText.redacted(text).replacingOccurrences(of: "[0-9]{5,}", with: "•••", options: .regularExpression)
    }

    // MARK: Restoring

    /// Everything in the backup comes back into `target`: the passphrase opens it, every file's
    /// tag is checked, and the documents' numbers are sealed again for this phone's Face ID.
    func restore(passphrase: String, from folder: any BackupFolder, into target: PhoneData) async throws -> BackupCounts {
        try await timed(limits.backup) { () throws -> BackupCounts in
            let root = try Self.root(in: folder)
            guard let manifest = try Self.manifest(in: folder, root: root) else { throw BackupError.noBackupHere }
            let unlock = try BackupUnlock.make(passphrase: passphrase, salt: manifest.salt, iterations: manifest.iterations)
            try Self.verify(manifest, key: unlock.key)
            return try Self.restoreAll(from: folder, root: root, manifest: manifest, key: unlock.key, unlock: unlock,
                                       into: target, merging: false)
        }
    }

    /// The self-test: the backup in the picked folder, restored with the key on this phone into a
    /// scratch store, and the counts compared with what the backup holds. The documents' numbers
    /// stay sealed: only the passphrase opens them.
    func restoreTest() async -> (passed: Bool, detail: String) {
        guard let folder = folder(), let key = keys.load() else {
            return (false, "Backup isn't set up, so there is nothing to restore.")
        }
        let scratch = PhoneData.scratch()
        defer { scratch.wipe(keys: MemoryBackupKeyStore()) }
        do {
            let (restored, expected, empty) = try await timed(limits.backup) { () throws -> (BackupCounts, BackupCounts, Bool) in
                let root = try Self.root(in: folder)
                guard let manifest = try Self.manifest(in: folder, root: root) else { throw BackupError.noBackupHere }
                try Self.verify(manifest, key: key)
                let counts = try Self.restoreAll(from: folder, root: root, manifest: manifest, key: key, unlock: nil,
                                                 into: scratch, merging: false)
                func count(_ prefix: String) -> Int { manifest.items.keys.filter { $0.hasPrefix(prefix) }.count }
                var expected = counts
                expected.documents = count("documents/")
                expected.documentFiles = count("files/")
                expected.notePictures = count("note-pictures/")
                return (counts, expected, manifest.items.isEmpty)
            }
            guard !empty else {
                return (false, "The backup has not run yet: tap Back up now first.")
            }
            if restored == expected {
                return (true, "Restored from \(folder.name) into a scratch store: \(restored.line) - every file the backup lists.")
            }
            return (false, "Restored \(restored.line), but the backup lists \(expected.line).")
        } catch {
            return (false, "The restore failed: \(error.localizedDescription).")
        }
    }

    /// Reads every file the manifest lists into `target`. `merging` brings in only what the phone
    /// lacks and keeps its own settings. Without
    /// `unlock` (no passphrase typed) documents come back without their numbers.
    static func restoreAll(from folder: any BackupFolder, root: String, manifest: BackupManifest, key: BackupKey,
                           unlock: BackupUnlock?, into target: PhoneData, merging: Bool) throws -> BackupCounts {
        let symmetric = key.symmetric
        // The key first, so restored documents get their backup copy sealed too.
        try target.vault.backupKeys.save(key)
        let haveDocuments = Set(((try? target.vault.all()) ?? []).map(\.id))
        let settingsPaths = manifest.items.keys.filter { $0.hasSuffix("/settings.sealed") }.sorted()
        let settingsPath = manifest.updatedByInstall.map { ownPath($0, "settings") }.flatMap { settingsPaths.contains($0) ? $0 : nil }
            ?? settingsPaths.first
        for path in manifest.items.keys.sorted() {
            let name = String((path as NSString).lastPathComponent.dropLast(".sealed".count))
            if merging {
                if path.hasPrefix("documents/"), let id = UUID(uuidString: name), haveDocuments.contains(id) { continue }
                if path.hasPrefix("files/"), target.vault.fileData(name) != nil { continue }
                if path.hasPrefix("note-pictures/"), target.noteImages.data(name) != nil { continue }
            }
            if path.hasSuffix("/settings.sealed"), merging || path != settingsPath { continue }
            guard let sealed = try folder.read(root + path) else { throw BackupError.missing(path) }
            let plain = try BackupCrypto.open(sealed, key: symmetric)
            if path.hasPrefix("documents/") {
                let item = try decoder.decode(DocumentBackupItem.self, from: plain)
                if let unlock, let sealedSecrets = item.secrets {
                    let secrets = try decoder.decode([String: String].self, from: unlock.openSecrets(sealedSecrets))
                    try target.vault.restore(item.document, secrets: secrets)
                } else {
                    var document = item.document
                    document.lastFour = [:]
                    try target.vault.restore(document, secrets: nil)
                }
            } else if path.hasPrefix("files/") {
                try target.vault.addFile(plain, named: name)
            } else if path.hasPrefix("note-pictures/") {
                try target.restoreNotePicture(plain, named: name)
            } else if path.hasSuffix("/notes.sealed") {
                try target.restoreNotes(plain)
            } else if path.hasSuffix("/medicines.sealed") {
                try target.restoreMedicines(plain, onlyNew: merging)
            } else if path.hasSuffix("/settings.sealed") {
                try target.restoreSettings(plain)
            }
        }
        return target.counts()
    }

    /// After a restore onto this phone: the folder and key are kept, and this install joins the
    /// device list.
    func finishRestore(folder url: URL?, passphraseKeyFrom target: PhoneData) async throws {
        if let url { try settings.setFolder(url) }
        if let key = target.vault.backupKeys.load(), keys.load() == nil { try keys.save(key) }
        settings.restoreOfferDone = true
        guard let folder = folder() else { return }
        try await timed(limits.reading) { [self] () throws -> Void in try writeDevice(in: folder, lastBackup: nil) }
    }

    // MARK: Devices

    /// Every install that has written to the backup folder, read away from the screen under a limit.
    func devices() async throws -> [DeviceRecord] {
        guard let folder = folder() else { return [] }
        return try await timed(limits.reading) { () throws -> [DeviceRecord] in
            let root = try Self.root(in: folder)
            return try folder.list(root + "devices").compactMap { name in
                guard name.hasSuffix(".json"), let data = try folder.read(root + "devices/" + name) else { return nil }
                return try? Self.decoder.decode(DeviceRecord.self, from: data)
            }.sorted { ($0.lastBackup ?? $0.setUpAt) > ($1.lastBackup ?? $1.setUpAt) }
        }
    }

    /// Marks another install removed. It wipes its own data the next time it opens with the
    /// folder reachable.
    func markRemoved(_ id: String) async throws {
        guard id != thisDeviceID else { return }
        guard let folder = folder() else { throw BackupError.notSetUp }
        let by = settings.deviceName
        let at = now()
        try await timed(limits.reading) { () throws -> Void in
            let root = try Self.root(in: folder)
            let path = root + "devices/\(id).json"
            guard let data = try folder.read(path) else { return }
            var record = try Self.decoder.decode(DeviceRecord.self, from: data)
            record.removed = true
            record.removedAt = at
            record.removedBy = by
            try folder.write(path, try Self.encoder.encode(record))
        }
    }

    /// Whether another phone marked this install removed. If it did, everything Friday keeps here
    /// is wiped now. Nothing happens when the folder cannot be reached in time.
    @discardableResult
    func wipeIfRemoved() async -> Bool {
        guard let folder = folder() else { return false }
        let id = thisDeviceID
        let removed = (try? await timed(limits.reading) { () throws -> Bool in
            let root = try Self.root(in: folder)
            guard let data = try folder.read(root + "devices/\(id).json") else { return false }
            return try Self.decoder.decode(DeviceRecord.self, from: data).removed
        }) ?? false
        guard removed else { return false }
        phone.wipe(keys: keys)
        settings.wipedNotice = true
        return true
    }

    private func writeDevice(in folder: any BackupFolder, lastBackup: Date?) throws {
        let root = try Self.root(in: folder)
        let path = root + "devices/\(thisDeviceID).json"
        var record = (try? folder.read(path)).flatMap { $0 }.flatMap { try? Self.decoder.decode(DeviceRecord.self, from: $0) }
            ?? DeviceRecord(id: thisDeviceID, name: settings.deviceName, setUpAt: settings.setUpAt)
        record.name = settings.deviceName
        record.lastBackup = lastBackup ?? record.lastBackup
        try folder.write(path, try Self.encoder.encode(record))
    }

    // MARK: Shared

    /// "Friday backup/" inside the picked folder - or the top, when he picked that folder itself.
    static func root(in folder: any BackupFolder) throws -> String {
        if try folder.read("manifest.json") != nil { return "" }
        return folderName + "/"
    }

    static func manifest(in folder: any BackupFolder, root: String) throws -> BackupManifest? {
        guard let data = try folder.read(root + "manifest.json") else { return nil }
        return try decoder.decode(BackupManifest.self, from: data)
    }

    static func verify(_ manifest: BackupManifest, key: BackupKey) throws {
        guard let opened = try? BackupCrypto.open(manifest.check, key: key.symmetric), opened == BackupCrypto.checkText else {
            throw BackupCryptoError.wrongPassphrase
        }
    }

    /// Runs folder work away from the screen, under a limit: iCloud Drive may have to download a
    /// file first, and a stuck download must not hold the screen.
    /// The work runs on a dispatch queue, not Swift's small pool of task threads: a file
    /// coordinator blocks its thread while it waits, and blocked task threads would keep the
    /// limit's own timer from firing.
    private func timed<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Wait.run(within: limit) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try work() })
                }
            }
        }
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}