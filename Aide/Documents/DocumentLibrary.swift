import Foundation
import Observation

/// What the Documents and Backup screens work through: the saved documents, the family list,
/// adding, revealing, sharing, the backup and the restore.
@MainActor
@Observable
final class DocumentLibrary {
    private(set) var documents: [StoredDocument] = []
    private(set) var people: [String] = [DocumentPeople.me]
    /// Drafts waiting for his confirmation, one at a time ("3 of 12").
    private(set) var queue: [DocumentDraft] = []
    private(set) var queueTotal = 0
    private(set) var isReading = false
    /// A line about the last thing done, shown at the top of Documents.
    var status: String?
    private(set) var isBackingUp = false

    @ObservationIgnored let dependencies: ToolRegistry.Dependencies

    init(dependencies: ToolRegistry.Dependencies) {
        self.dependencies = dependencies
        reload()
    }

    var vault: DocumentVault { dependencies.documentVault }
    var backup: BackupService? { dependencies.backup }

    func reload() {
        documents = ((try? vault.all()) ?? []).sorted { ($0.person, $0.kind.group.rawValue, $0.title) < ($1.person, $1.kind.group.rawValue, $1.title) }
        people = dependencies.documentPeople.all
    }

    func document(_ id: UUID) -> StoredDocument? {
        documents.first { $0.id == id } ?? ((try? vault.all()) ?? []).first { $0.id == id }
    }

    // MARK: Family

    func addPerson(_ name: String) {
        dependencies.documentPeople.add(name)
        reload()
    }

    func removePerson(_ name: String) {
        dependencies.documentPeople.remove(name)
        reload()
    }

    // MARK: Adding

    /// Files picked, scanned or pasted: each becomes a draft for his confirmation.
    func read(_ items: [(files: [PendingFile], pasted: String, name: String?)]) async {
        guard !items.isEmpty else { return }
        isReading = true
        defer { isReading = false }
        let intake = dependencies.documentIntake
        for item in items {
            let draft = await intake.draft(files: item.files, pasted: item.pasted, name: item.name)
            queue.append(draft)
            queueTotal += 1
        }
    }

    /// Rows from his CSV, each a draft.
    func enqueue(_ drafts: [DocumentDraft]) {
        queue += drafts
        queueTotal += drafts.count
    }

    var current: DocumentDraft? { queue.first }

    /// "3 of 12" while a batch is being confirmed.
    var progress: String? {
        guard queueTotal > 1, !queue.isEmpty else { return nil }
        return "\(queueTotal - queue.count + 1) of \(queueTotal)"
    }

    func updateCurrent(_ draft: DocumentDraft) {
        guard !queue.isEmpty else { return }
        queue[0] = draft
    }

    /// He tapped Save: the draft is checked and saved.
    @discardableResult
    func saveCurrent() -> String {
        guard let draft = queue.first else { return "" }
        let line: String
        do {
            let (document, dropped) = try dependencies.documentIntake.save(
                draft, into: vault, now: dependencies.now(), calendar: dependencies.calendar)
            line = Self.savedLine(document, dropped: dropped)
            if !people.contains(where: { $0.lowercased() == document.person.lowercased() }) {
                dependencies.documentPeople.add(document.person)
            }
        } catch {
            line = "Not saved: \(error.localizedDescription)."
        }
        advance()
        status = line
        reload()
        syncCardReminders()
        return line
    }

    /// Every draft waiting, saved as it is (his CSV rows after he looked them over).
    func saveAll() {
        var saved = 0
        var dropped = 0
        while !queue.isEmpty {
            let draft = queue[0]
            if let result = try? dependencies.documentIntake.save(draft, into: vault, now: dependencies.now(),
                                                                  calendar: dependencies.calendar) {
                saved += 1
                dropped += result.dropped.count
                if !dependencies.documentPeople.all.contains(where: { $0.lowercased() == draft.person.lowercased() }) {
                    dependencies.documentPeople.add(draft.person)
                }
            }
            advance()
        }
        status = "Saved \(saved) document\(saved == 1 ? "" : "s")." + (dropped > 0 ? " \(dropped) field\(dropped == 1 ? "" : "s") left out: not found in what was read or typed." : "")
        reload()
        syncCardReminders()
    }

    /// He tapped Skip.
    func skipCurrent() {
        advance()
    }

    func cancelQueue() {
        queue = []
        queueTotal = 0
    }

    private func advance() {
        if !queue.isEmpty { queue.removeFirst() }
        if queue.isEmpty { queueTotal = 0 }
    }

    static func savedLine(_ document: StoredDocument, dropped: [FieldKey]) -> String {
        var line = "Saved \(document.title) for \(document.person == DocumentPeople.me ? "you" : document.person)."
        if !dropped.isEmpty {
            line += " Left out \(dropped.map { $0.label.lowercased() }.joined(separator: ", ")): not found in what was read or what you typed."
        }
        return line
    }

    // MARK: Changing and deleting

    func change(_ document: StoredDocument, kind: DocumentKind, person: String, title: String) {
        var changed = document
        changed.kind = kind
        changed.person = person
        changed.title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? document.title : title
        changed.updatedAt = dependencies.now()
        do {
            try vault.save(changed, secrets: nil)
            status = "Changed \(changed.title)."
        } catch {
            status = "Not changed: \(error.localizedDescription)."
        }
        reload()
    }

    func delete(_ id: UUID) {
        do {
            try vault.delete(id: id)
            status = "Deleted."
        } catch {
            status = "Not deleted: \(error.localizedDescription)."
        }
        reload()
    }

    // MARK: Reveal

    /// The full numbers, after Face ID - asked every time.
    func reveal(_ id: UUID) async throws -> [String: String] {
        try await vault.reveal(id, reason: "Show the full numbers")
    }

    func fileURL(_ file: DocumentFile) -> URL {
        vault.fileURL(file.name)
    }

    // MARK: Card reminders

    func syncCardReminders() {
        let reminders = dependencies.cardReminders
        Task { await reminders.sync() }
    }

    // MARK: Backup

    var backupFolderName: String? {
        backup?.folder()?.name
    }

    var lastBackupLine: String {
        guard let backup else { return "Backup isn't available in this build." }
        guard backup.isSetUp else {
            return backup.folder() == nil ? "Not set up: pick a folder in iCloud Drive." : "Not set up: set a passphrase."
        }
        guard let last = backup.settings.lastBackup else { return "No backup made yet." }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = dependencies.locale
        formatter.timeZone = dependencies.calendar.timeZone
        var line = "Last backup: \(formatter.string(from: last))."
        if let problem = backup.settings.lastProblem { line += " " + problem }
        return line
    }

    func chooseBackupFolder(_ url: URL) {
        do {
            try backup?.settings.setFolder(url)
            status = "Backups will go to \(url.lastPathComponent)."
        } catch {
            status = "That folder can't be used (\(error.localizedDescription))."
        }
    }

    func setPassphrase(_ passphrase: String) async -> String {
        guard let backup else { return "Backup isn't available in this build." }
        isBackingUp = true
        defer { isBackingUp = false }
        do {
            // A folder that already holds a backup is brought onto this phone first, so the
            // backup that follows loses nothing that was in it.
            let brought = try await backup.setUp(passphrase: passphrase)
            reload()
            let sealed = (try? await vault.sealMissingForBackup(reason: "Add your documents' numbers to the encrypted backup")) ?? 0
            let report = try await backup.backUp()
            var line = "Passphrase set."
            if let brought { line += " That folder already had a backup; it is now on this iPhone too (\(brought.line))." }
            if sealed > 0 { line += " \(sealed) document\(sealed == 1 ? "'s" : "s'") numbers added." }
            return line + " " + report.line
        } catch {
            return "Not set: \(error.localizedDescription)."
        }
    }

    func backUpNow() async -> String {
        guard let backup else { return "Backup isn't available in this build." }
        isBackingUp = true
        defer { isBackingUp = false }
        if !vault.waitingForBackupSeal().isEmpty {
            _ = try? await vault.sealMissingForBackup(reason: "Add your documents' numbers to the encrypted backup")
        }
        do {
            return try await backup.backUp().line
        } catch {
            return "The backup didn't finish: \(error.localizedDescription)."
        }
    }

    /// The device list, read from iCloud Drive away from the screen and under a limit; a line
    /// saying why when it could not be read.
    func devices() async -> (devices: [DeviceRecord], problem: String?) {
        guard let backup else { return ([], nil) }
        do {
            return (try await backup.devices(), nil)
        } catch {
            return ([], "The device list couldn't be read from iCloud Drive (\(error.localizedDescription)).")
        }
    }

    var thisDeviceID: String? { backup?.thisDeviceID }

    func markRemoved(_ id: String) async -> String {
        do {
            try await backup?.markRemoved(id)
            return "Marked removed. That iPhone erases Friday's data the next time Friday opens there with iCloud Drive reachable. If it never comes back, erase it with Find My (Erase This Device)."
        } catch {
            return "Not marked: \(error.localizedDescription)."
        }
    }

    /// Restores everything from a backup folder onto this phone.
    func restore(from url: URL, passphrase: String) async -> String {
        guard let backup else { return "Backup isn't available in this build." }
        isBackingUp = true
        defer { isBackingUp = false }
        let folder = PickedBackupFolder(url: url)
        do {
            let counts = try await backup.restore(passphrase: passphrase, from: folder, into: backup.phone)
            try await backup.finishRestore(folder: url, passphraseKeyFrom: backup.phone)
            reload()
            syncCardReminders()
            return "Restored \(counts.line). Restart Friday to see restored settings."
        } catch {
            return "Not restored: \(error.localizedDescription)."
        }
    }
}
