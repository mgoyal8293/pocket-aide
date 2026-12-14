import Foundation

/// How much of each kind of thing there is, to compare a restore with what was backed up.
struct BackupCounts: Codable, Equatable, Sendable {
    var documents = 0
    var documentFiles = 0
    var notes = 0
    var notePictures = 0
    var medicines = 0
    var settings = 0

    /// "12 documents (14 files), 30 notes (3 pictures), 4 medicines, 9 settings"
    var line: String {
        "\(documents) document\(documents == 1 ? "" : "s") (\(documentFiles) file\(documentFiles == 1 ? "" : "s")), "
            + "\(notes) note\(notes == 1 ? "" : "s") (\(notePictures) picture\(notePictures == 1 ? "" : "s")), "
            + "\(medicines) medicine\(medicines == 1 ? "" : "s"), \(settings) setting\(settings == 1 ? "" : "s")"
    }
}

/// Everything the backup holds, as it is kept on this phone: documents (with their files and
/// sealed numbers), notes and their pictures, medicines, and Friday's settings. The same type
/// over temporary stores is the scratch store a restore test fills.
struct PhoneData: Sendable {
    let vault: DocumentVault
    let notes: any NoteStore
    let medicines: any MedicineStore
    let noteImages: NoteImageStore
    let defaults: UserDefaults
    /// The settings domain: the app's bundle identifier, or a test suite's name.
    let settingsDomain: String
    /// Other folders of Friday's own that a wipe empties: the notes copies in On My iPhone.
    var extraFolders: [URL] = []

    /// Settings that belong to this phone and are never carried to another: where the backup and
    /// the notes copy go, this install's identity, and whether Restore was offered.
    static let deviceOnlyKeys: Set<String> = [
        BackupSettings.Keys.folderBookmark, BackupSettings.Keys.lastBackup, BackupSettings.Keys.lastProblem,
        BackupSettings.Keys.installID, BackupSettings.Keys.deviceName, BackupSettings.Keys.setUpAt,
        BackupSettings.Keys.restoreOfferDone, BackupSettings.Keys.wipedNotice, BackupSettings.Keys.ownedPaths,
        NotesExporter.Keys.folderBookmark, NotesExporter.Keys.lastExport, NotesExporter.Keys.lastProblem,
    ]

    /// Temporary stores: a restore test fills these, never the owner's own.
    static func scratch() -> PhoneData {
        let name = "friday-scratch-\(UUID().uuidString)"
        return PhoneData(vault: .temporary(), notes: MemoryNoteStore(), medicines: InMemoryMedicineStore(),
                         noteImages: .temporary(), defaults: UserDefaults(suiteName: name)!, settingsDomain: name)
    }

    var isEmpty: Bool {
        vault.isEmpty && ((try? notes.all()) ?? []).isEmpty && ((try? medicines.all()) ?? []).isEmpty
    }

    func counts() -> BackupCounts {
        let documents = (try? vault.all()) ?? []
        let notes = (try? self.notes.all()) ?? []
        return BackupCounts(documents: documents.count,
                            documentFiles: documents.reduce(0) { $0 + $1.files.count },
                            notes: notes.count,
                            notePictures: notes.reduce(0) { $0 + ($1.picture?.images.count ?? 0) },
                            medicines: ((try? medicines.all()) ?? []).count,
                            settings: settings().count)
    }

    // MARK: Reading for the backup

    /// The settings that travel with the backup.
    func settings() -> [String: Any] {
        (defaults.persistentDomain(forName: settingsDomain) ?? [:]).filter { !Self.deviceOnlyKeys.contains($0.key) }
    }

    func settingsData() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: settings(), format: .binary, options: 0)
    }

    func notesData() throws -> Data {
        try Self.encoder.encode(try notes.all())
    }

    func medicinesData() throws -> Data {
        try Self.encoder.encode(try medicines.all())
    }

    /// Sorted keys, so the same notes always give the same bytes and an unchanged file is not
    /// written again.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    func notePictureNames() -> [String] {
        ((try? notes.all()) ?? []).compactMap(\.picture).flatMap(\.images)
    }

    // MARK: Restoring

    /// Notes from the backup that this phone does not have yet.
    func restoreNotes(_ data: Data) throws {
        let have = Set(((try? notes.all()) ?? []).map(\.id))
        for note in try JSONDecoder().decode([Note].self, from: data) where !have.contains(note.id) {
            try notes.add(note)
        }
    }

    /// Medicines from the backup; with `onlyNew`, those this phone already has are left as they are.
    func restoreMedicines(_ data: Data, onlyNew: Bool = false) throws {
        let have = Set(((try? medicines.all()) ?? []).map(\.id))
        for medicine in try JSONDecoder().decode([Medicine].self, from: data) where !(onlyNew && have.contains(medicine.id)) {
            try medicines.save(medicine)
        }
    }

    func restoreSettings(_ data: Data) throws {
        guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return }
        for (key, value) in values where !Self.deviceOnlyKeys.contains(key) {
            defaults.set(value, forKey: key)
        }
    }

    func restoreNotePicture(_ data: Data, named name: String) throws {
        let target = noteImages.url(name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Wiping

    /// Everything Friday keeps on this phone, gone: for an install marked removed from another
    /// phone.
    func wipe(keys: any BackupKeyStoring) {
        vault.wipe()
        for note in (try? notes.all()) ?? [] {
            _ = try? notes.delete(id: note.id)
        }
        for medicine in (try? medicines.all()) ?? [] {
            try? medicines.remove(id: medicine.id)
        }
        try? FileManager.default.removeItem(at: noteImages.folder)
        for folder in extraFolders {
            for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.removeItem(at: item)
            }
        }
        for key in (defaults.persistentDomain(forName: settingsDomain) ?? [:]).keys {
            defaults.removeObject(forKey: key)
        }
        keys.clear()
    }
}
