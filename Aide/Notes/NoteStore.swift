import Foundation

/// Where notes are kept. The app uses `FileNoteStore`; tests and the self-test use their own.
protocol NoteStore: Sendable {
    /// Every note, oldest saved first.
    func all() throws -> [Note]
    func add(_ note: Note) throws
    /// Replaces the note with the same id. Returns false when there was none.
    @discardableResult
    func update(_ note: Note) throws -> Bool
    /// Removes the note with this id. Returns false when there was none.
    @discardableResult
    func delete(id: UUID) throws -> Bool
}

/// Notes kept in one plain JSON file in the app's own storage on the phone.
///
/// A plain file rather than SwiftData: the whole store is a few hundred short records read in
/// full for every question, so a database buys nothing; the file is the same shape the weekly
/// copy is made from; there is no schema to migrate when a field is added (new fields decode as
/// optional); and tests run it against a temporary folder with no model container. It lives in
/// Application Support, which Files does not show, and is written atomically with file
/// protection that still lets it be read once the phone has been unlocked after a restart.
final class FileNoteStore: NoteStore, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var cache: [Note]?

    init(url: URL) {
        self.url = url
    }

    /// `notes.json` in Application Support.
    static func live() -> FileNoteStore {
        let folder = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return FileNoteStore(url: folder.appendingPathComponent("notes.json"))
    }

    func all() throws -> [Note] {
        lock.lock(); defer { lock.unlock() }
        return try load()
    }

    func add(_ note: Note) throws {
        lock.lock(); defer { lock.unlock() }
        var notes = try load()
        notes.append(note)
        try write(notes)
    }

    @discardableResult
    func update(_ note: Note) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        var notes = try load()
        guard let index = notes.firstIndex(where: { $0.id == note.id }) else { return false }
        notes[index] = note
        try write(notes)
        return true
    }

    @discardableResult
    func delete(id: UUID) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        var notes = try load()
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return false }
        notes.remove(at: index)
        try write(notes)
        return true
    }

    private func load() throws -> [Note] {
        if let cache { return cache }
        guard FileManager.default.fileExists(atPath: url.path) else {
            cache = []
            return []
        }
        let data = try Data(contentsOf: url)
        let notes = try Self.decoder.decode(NoteFile.self, from: data).notes
        cache = notes
        return notes
    }

    private func write(_ notes: [Note]) throws {
        let data = try Self.encoder.encode(NoteFile(notes: notes))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        cache = notes
    }

    private struct NoteFile: Codable {
        var version = 1
        var notes: [Note]
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Notes held in memory only.
final class MemoryNoteStore: NoteStore, @unchecked Sendable {
    private let lock = NSLock()
    private var notes: [Note]

    init(_ notes: [Note] = []) {
        self.notes = notes
    }

    func all() throws -> [Note] {
        lock.lock(); defer { lock.unlock() }
        return notes
    }

    func add(_ note: Note) throws {
        lock.lock(); defer { lock.unlock() }
        notes.append(note)
    }

    @discardableResult
    func update(_ note: Note) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let index = notes.firstIndex(where: { $0.id == note.id }) else { return false }
        notes[index] = note
        return true
    }

    @discardableResult
    func delete(id: UUID) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return false }
        notes.remove(at: index)
        return true
    }
}
