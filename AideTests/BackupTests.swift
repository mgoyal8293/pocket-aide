import XCTest
@testable import Aide

/// The encrypted backup against a folder in memory: back up, restore with the right passphrase and
/// get everything back; a wrong passphrase or a changed file is refused; nothing in the folder
/// holds a number in clear; and a phone marked removed from another wipes itself.
@MainActor
final class BackupTests: XCTestCase {
    static let passphrase = "correct horse battery"
    private var suites: [String] = []

    override func tearDown() async throws {
        for suite in suites {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        suites = []
    }

    private func suite(_ prefix: String) -> (UserDefaults, String) {
        let name = "\(prefix)-\(UUID().uuidString)"
        suites.append(name)
        return (UserDefaults(suiteName: name)!, name)
    }

    /// A phone with one note, one medicine and one setting, and the key store its vault uses.
    private func makePhone() -> (PhoneData, MemoryBackupKeyStore) {
        let keys = MemoryBackupKeyStore()
        let (defaults, name) = suite("friday-phone")
        defaults.set("dark", forKey: Preferences.Keys.theme)
        let note = Note(text: "Paid the water bill", savedAt: TestClock.now,
                        savedDay: NoteDay(TestClock.now, calendar: TestClock.calendar), about: nil)
        let medicine = Medicine(name: "Sample tablets", quantity: 30, doses: DoseSlots(morning: 1),
                                quantitySetOn: TestClock.date(2026, 12, 14))
        let data = PhoneData(vault: .temporary(backupKeys: keys), notes: MemoryNoteStore([note]),
                             medicines: InMemoryMedicineStore([medicine]), noteImages: .temporary(),
                             defaults: defaults, settingsDomain: name)
        return (data, keys)
    }

    private func service(_ phone: PhoneData, keys: any BackupKeyStoring, folder: any BackupFolder) -> BackupService {
        let (defaults, _) = suite("friday-backup-settings")
        let service = BackupService(phone: phone, keys: keys, settings: BackupSettings(defaults: defaults),
                                    now: { TestClock.now }, folder: folder)
        service.iterations = 1_000
        return service
    }

    func testTheKeyComesFromThePassphraseAndSealedFilesRefuseChanges() throws {
        let salt = Data(repeating: 7, count: BackupCrypto.saltLength)
        let one = try BackupKey.make(passphrase: Self.passphrase, salt: salt, iterations: 1_000)
        let two = try BackupKey.make(passphrase: "  \(Self.passphrase) ", salt: salt, iterations: 1_000)
        XCTAssertEqual(one, two, "Spaces at the ends do not change the key")
        XCTAssertNotEqual(try BackupKey.make(passphrase: "another passphrase", salt: salt, iterations: 1_000), one)
        XCTAssertThrowsError(try BackupKey.make(passphrase: "short", salt: salt, iterations: 1_000))

        var sealed = try BackupCrypto.seal(Data("hello".utf8), key: one.symmetric)
        XCTAssertEqual(try BackupCrypto.open(sealed, key: one.symmetric), Data("hello".utf8))
        sealed[sealed.startIndex + 14] ^= 0x01
        XCTAssertThrowsError(try BackupCrypto.open(sealed, key: one.symmetric)) { error in
            XCTAssertEqual(error as? BackupCryptoError, .damaged)
        }
    }

    func testBackUpThenRestoreWithTheRightPassphraseBringsEverythingBack() async throws {
        let folder = MemoryBackupFolder()
        let (phone, keys) = makePhone()
        let backup = service(phone, keys: keys, folder: folder)
        try await backup.setUp(passphrase: Self.passphrase)
        XCTAssertTrue(backup.isSetUp)

        let aadhaar = DocumentsTests.aadhaar()
        let scan = Data("a scan of the card".utf8)
        let file = try phone.vault.addFile(scan, type: .image)
        let document = StoredDocument(kind: .aadhaar, person: DocumentPeople.me, title: "Aadhaar", files: [file],
                                      addedAt: TestClock.now)
        try phone.vault.save(document, secrets: [FieldKey.number.rawValue: aadhaar])

        let report = try await backup.backUp()
        XCTAssertEqual(report.waitingForFaceID, 0)
        XCTAssertEqual(report.counts.documents, 1)
        XCTAssertEqual(report.counts.documentFiles, 1)
        XCTAssertEqual(report.counts.notes, 1)
        XCTAssertEqual(report.counts.medicines, 1)
        XCTAssertEqual(backup.settings.lastBackup, TestClock.now)

        // Nothing in the folder holds the number, or the scan, in clear.
        XCTAssertTrue(folder.paths.contains("Friday backup/index.txt"))
        XCTAssertTrue(folder.paths.contains("Friday backup/manifest.json"))
        for path in folder.paths {
            let data = try XCTUnwrap(try folder.read(path))
            XCTAssertNil(data.range(of: Data(aadhaar.utf8)), path)
            XCTAssertNil(data.range(of: Data(aadhaar.filter(\.isNumber).utf8)), path)
            XCTAssertNil(data.range(of: scan), path)
        }
        let index = String(decoding: try XCTUnwrap(try folder.read("Friday backup/index.txt")), as: UTF8.self)
        XCTAssertTrue(index.contains("Aadhaar"), index)
        XCTAssertTrue(index.contains("AES-256-GCM"), index)

        // Only what changed is written again.
        let again = try await backup.backUp()
        XCTAssertGreaterThanOrEqual(again.unchanged, 3)
        XCTAssertLessThan(again.written, report.written)

        let scratch = PhoneData.scratch()
        let counts = try await backup.restore(passphrase: Self.passphrase, from: folder, into: scratch)
        XCTAssertEqual(counts.documents, 1)
        XCTAssertEqual(counts.documentFiles, 1)
        XCTAssertEqual(counts.notes, 1)
        XCTAssertEqual(counts.medicines, 1)
        let restored = try XCTUnwrap(try scratch.vault.all().first)
        XCTAssertEqual(restored.title, "Aadhaar")
        XCTAssertEqual(restored.lastFour[FieldKey.number.rawValue], String(aadhaar.suffix(4)))
        let secrets = try await scratch.vault.reveal(restored.id, reason: "test")
        XCTAssertEqual(secrets[FieldKey.number.rawValue], aadhaar)
        XCTAssertEqual(scratch.vault.fileData(file.name), scan)
        XCTAssertEqual(try scratch.notes.all().first?.text, "Paid the water bill")
        XCTAssertEqual(try scratch.medicines.all().first?.name, "Sample tablets")

        // The self-test's restore into a scratch store agrees with what was backed up.
        let test = await backup.restoreTest()
        XCTAssertTrue(test.passed, test.detail)
    }

    func testAWrongPassphraseOrAChangedFileIsRefused() async throws {
        let folder = MemoryBackupFolder()
        let (phone, keys) = makePhone()
        let backup = service(phone, keys: keys, folder: folder)
        try await backup.setUp(passphrase: Self.passphrase)
        let document = StoredDocument(kind: .pan, person: DocumentPeople.me, title: "PAN card", addedAt: TestClock.now)
        try phone.vault.save(document, secrets: [FieldKey.number.rawValue: DocumentsTests.pan])
        _ = try await backup.backUp()

        do {
            _ = try await backup.restore(passphrase: "not the passphrase", from: folder, into: PhoneData.scratch())
            XCTFail("A wrong passphrase opens nothing")
        } catch {
            XCTAssertEqual(error as? BackupCryptoError, .wrongPassphrase)
        }

        // Setting up again on the same folder needs the passphrase it was made with.
        let (other, otherKeys) = self.makePhone()
        let second = service(other, keys: otherKeys, folder: folder)
        do {
            try await second.setUp(passphrase: "a different passphrase")
            XCTFail("The folder's backup was made with another passphrase")
        } catch {
            XCTAssertEqual(error as? BackupCryptoError, .wrongPassphrase)
        }

        folder.damage("Friday backup/documents/\(document.id.uuidString).sealed")
        let scratch = PhoneData.scratch()
        do {
            _ = try await backup.restore(passphrase: Self.passphrase, from: folder, into: scratch)
            XCTFail("A changed file is refused")
        } catch {
            XCTAssertEqual(error as? BackupCryptoError, .damaged)
        }
    }

    func testDocumentsSavedBeforeThePassphraseWaitForOneFaceID() async throws {
        let folder = MemoryBackupFolder()
        let (phone, keys) = makePhone()
        let document = StoredDocument(kind: .pan, person: DocumentPeople.me, title: "PAN card", addedAt: TestClock.now)
        try phone.vault.save(document, secrets: [FieldKey.number.rawValue: DocumentsTests.pan])
        let backup = service(phone, keys: keys, folder: folder)
        try await backup.setUp(passphrase: Self.passphrase)

        let first = try await backup.backUp()
        XCTAssertEqual(first.waitingForFaceID, 1)
        XCTAssertEqual(phone.vault.waitingForBackupSeal(), [document.id])
        let sealed = try await phone.vault.sealMissingForBackup(reason: "test")
        XCTAssertEqual(sealed, 1)
        let second = try await backup.backUp()
        XCTAssertEqual(second.waitingForFaceID, 0)
    }

    func testANewPhoneSeesTheOldOneAndMarkingItRemovedWipesIt() async throws {
        let folder = MemoryBackupFolder()
        let (oldPhone, oldKeys) = makePhone()
        let old = service(oldPhone, keys: oldKeys, folder: folder)
        try await old.setUp(passphrase: Self.passphrase)
        let document = StoredDocument(kind: .pan, person: DocumentPeople.me, title: "PAN card", addedAt: TestClock.now)
        try oldPhone.vault.save(document, secrets: [FieldKey.number.rawValue: DocumentsTests.pan])
        _ = try await old.backUp()

        let newPhone = PhoneData.scratch()
        let newKeys = MemoryBackupKeyStore()
        let new = service(newPhone, keys: newKeys, folder: folder)
        let counts = try await new.restore(passphrase: Self.passphrase, from: folder, into: newPhone)
        XCTAssertEqual(counts.documents, 1)
        try new.finishRestore(folder: nil, passphraseKeyFrom: newPhone)
        XCTAssertNotNil(newKeys.load(), "The new phone keeps the key for its weekly backups")

        let devices = try new.devices()
        XCTAssertEqual(Set(devices.map(\.id)), [old.thisDeviceID, new.thisDeviceID])
        XCTAssertEqual(devices.first { $0.id == old.thisDeviceID }?.lastBackup, TestClock.now)

        // A phone cannot remove itself.
        try new.markRemoved(new.thisDeviceID)
        XCTAssertFalse(new.wipeIfRemoved())

        try new.markRemoved(old.thisDeviceID)
        XCTAssertTrue(try new.devices().first { $0.id == old.thisDeviceID }?.removed == true)
        XCTAssertTrue(old.wipeIfRemoved())
        XCTAssertTrue(try oldPhone.vault.all().isEmpty)
        XCTAssertTrue(try oldPhone.notes.all().isEmpty)
        XCTAssertTrue(try oldPhone.medicines.all().isEmpty)
        XCTAssertNil(oldKeys.load())
        XCTAssertTrue(old.settings.wipedNotice)

        // The new phone keeps everything.
        XCTAssertFalse(new.wipeIfRemoved())
        XCTAssertEqual(try newPhone.vault.all().count, 1)
        XCTAssertEqual(try newPhone.notes.all().count, 1)
    }

    func testBackUpNowIsRecognised() {
        XCTAssertTrue(BackupWords.isBackupNow("back up now"))
        XCTAssertTrue(BackupWords.isBackupNow("Backup now."))
        XCTAssertTrue(BackupWords.isBackupNow("please back up my documents"))
        XCTAssertFalse(BackupWords.isBackupNow("back up the car"))
    }
}
