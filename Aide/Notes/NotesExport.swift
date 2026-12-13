import Foundation

/// The plain, readable file every note is copied into.
enum NotesExportText {
    /// "Friday notes 2026-12-14.txt" - one file per day it was made, so older copies are kept.
    static func fileName(for day: NoteDay) -> String {
        "Friday notes \(day).txt"
    }

    /// Every note, newest first, each with its date, the day it was saved and his words.
    static func render(_ notes: [Note], exportedAt: Date, calendar: Calendar, locale: Locale) -> String {
        let stamp = DateFormatter()
        stamp.locale = locale
        stamp.calendar = calendar
        stamp.timeZone = calendar.timeZone
        stamp.dateStyle = .full
        stamp.timeStyle = .short

        var lines = [
            "Friday notes",
            "Copied \(stamp.string(from: exportedAt)).",
            notes.count == 1 ? "1 note, newest first." : "\(notes.count) notes, newest first.",
            "",
        ]
        for note in notes.sorted(by: NoteBook.newestFirst) {
            lines.append(NoteDateText.label(note.when, locale: locale))
            lines.append(note.text)
            if note.about != nil {
                lines.append("(saved \(NoteDateText.label(NoteSpan(day: note.savedDay), locale: locale)))")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

/// When the weekly copy is due.
enum ExportSchedule {
    static let interval: TimeInterval = 7 * 24 * 60 * 60

    static func isDue(lastExport: Date?, now: Date) -> Bool {
        guard let lastExport else { return true }
        return now.timeIntervalSince(lastExport) >= interval || now < lastExport
    }
}

/// Copies every note to a plain text file in a Files folder: weekly by itself, and whenever the
/// owner says "export my notes". The folder defaults to Friday's own folder under On My iPhone
/// (the app's Documents folder, shown in Files); the owner can pick another once, which is kept
/// as a bookmark. The copy exists because a missed 7-day refresh can lose what lives only in the
/// app.
final class NotesExporter: @unchecked Sendable {
    enum Keys {
        static let lastExport = "notesLastExport"
        static let folderBookmark = "notesExportFolderBookmark"
        static let lastProblem = "notesLastExportProblem"
    }

    enum Outcome: Equatable {
        case exported(count: Int, place: String)
        case failed(String)
    }

    private let store: any NoteStore
    private let defaults: UserDefaults
    private let defaultFolder: URL
    private let lock = NSLock()

    init(store: any NoteStore, defaults: UserDefaults = .standard, defaultFolder: URL? = nil) {
        self.store = store
        self.defaults = defaults
        self.defaultFolder = defaultFolder
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var lastExport: Date? {
        defaults.object(forKey: Keys.lastExport) as? Date
    }

    var lastProblem: String? {
        defaults.string(forKey: Keys.lastProblem)
    }

    /// Where copies go, as the owner would find it in Files.
    var placeName: String {
        if let folder = pickedFolder() {
            return "the \(folder.lastPathComponent) folder you picked in Files"
        }
        return "Files > On My iPhone > Friday"
    }

    /// The weekly copy: made when a week has passed since the last one.
    @discardableResult
    func exportIfDue(now: Date, calendar: Calendar, locale: Locale) -> Outcome? {
        guard ExportSchedule.isDue(lastExport: lastExport, now: now) else { return nil }
        return export(now: now, calendar: calendar, locale: locale)
    }

    /// A copy now.
    @discardableResult
    func export(now: Date, calendar: Calendar, locale: Locale) -> Outcome {
        lock.lock(); defer { lock.unlock() }
        let notes: [Note]
        do {
            notes = try store.all()
        } catch {
            return failed("the notes could not be read: \(error.localizedDescription)")
        }
        let text = NotesExportText.render(notes, exportedAt: now, calendar: calendar, locale: locale)
        let name = NotesExportText.fileName(for: NoteDay(now, calendar: calendar))

        if let folder = pickedFolder() {
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            do {
                try text.write(to: folder.appendingPathComponent(name), atomically: false, encoding: .utf8)
                return succeeded(count: notes.count, place: placeName, now: now)
            } catch {
                // The picked folder is gone or no longer allowed; the copy goes to the default
                // folder instead, and the problem is kept for the self-test screen.
                defaults.set("The folder you picked could not be written (\(error.localizedDescription)), so the copy went to On My iPhone > Friday.", forKey: Keys.lastProblem)
            }
        }
        do {
            try FileManager.default.createDirectory(at: defaultFolder, withIntermediateDirectories: true)
            try text.write(to: defaultFolder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        } catch {
            return failed("the file could not be written: \(error.localizedDescription)")
        }
        let problem = defaults.string(forKey: Keys.lastProblem)
        let outcome = succeeded(count: notes.count, place: "Files > On My iPhone > Friday", now: now)
        if let problem { defaults.set(problem, forKey: Keys.lastProblem) }
        return outcome
    }

    /// Remembers a folder the owner picked in Files for the copies.
    func setFolder(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(bookmark, forKey: Keys.folderBookmark)
        defaults.removeObject(forKey: Keys.lastProblem)
    }

    /// Goes back to On My iPhone > Friday.
    func useDefaultFolder() {
        defaults.removeObject(forKey: Keys.folderBookmark)
        defaults.removeObject(forKey: Keys.lastProblem)
    }

    private func pickedFolder() -> URL? {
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

    private func succeeded(count: Int, place: String, now: Date) -> Outcome {
        defaults.set(now, forKey: Keys.lastExport)
        defaults.removeObject(forKey: Keys.lastProblem)
        return .exported(count: count, place: place)
    }

    private func failed(_ reason: String) -> Outcome {
        defaults.set("The last copy failed: \(reason).", forKey: Keys.lastProblem)
        return .failed(reason)
    }

    /// What Friday says after "export my notes".
    static func reply(_ outcome: Outcome) -> String {
        switch outcome {
        case .exported(let count, let place):
            let notes = count == 1 ? "1 note" : "\(count) notes"
            return "Copied \(notes) to \(place) as a plain text file."
        case .failed(let reason):
            return "I couldn't copy your notes: \(reason). They are still saved in Friday."
        }
    }
}
