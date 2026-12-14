import Foundation

/// A reminder as the tool wants it created, before it touches EventKit.
struct ReminderDraft: Equatable, Sendable {
    var title: String
    var due: DueDate?
    var notes: String?
    /// Nil for a one-off.
    var repeats: ReminderRepeat? = nil
    /// The last day a repeat comes on; nil for no end.
    var repeatEnds: Date? = nil
}

/// A reminder as it was read back from the Reminders app.
struct ReminderItem: Equatable, Sendable {
    /// The Reminders app's own identifier for it, used to delete or move exactly this one.
    var id: String
    var title: String
    var due: DueDate?
    var isCompleted: Bool
    /// Nil for a one-off.
    var repeats: ReminderRepeat?

    init(id: String? = nil, title: String, due: DueDate?, isCompleted: Bool = false, repeats: ReminderRepeat? = nil) {
        self.id = id ?? title
        self.title = title
        self.due = due
        self.isCompleted = isCompleted
        self.repeats = repeats
    }
}

/// What to read from Reminders. `start` and `end` bound the due date (start inclusive, end
/// exclusive); nil leaves that side open. Undated reminders are read only when asked for.
struct ReminderQuery: Equatable, Sendable {
    var start: Date?
    var end: Date?
    var includeUndated: Bool = false
    var includeCompleted: Bool = false
}

/// Whether Aide may use Reminders.
enum ReminderAccess: Equatable, Sendable {
    case granted
    case denied
    case restricted
    /// iOS did not answer the permission question in time; nothing was done.
    case unanswered
}

/// Where reminders are written and read. The app uses EventKit; tests use a fake.
protocol ReminderStore: Sendable {
    /// Returns the current access, asking the owner the first time it is needed.
    func requestAccess() async -> ReminderAccess
    /// Saves the reminder to the default Reminders list and returns it as saved, with its id.
    @discardableResult
    func save(_ draft: ReminderDraft) async throws -> ReminderItem
    /// Reads reminders from all of the owner's lists. A store may return more than the query
    /// asks for; the caller filters to the exact window with `ReminderWindow`.
    func reminders(matching query: ReminderQuery) async throws -> [ReminderItem]
    /// Reads one reminder as it is saved now, or nil when it no longer exists.
    func reminder(id: String) async throws -> ReminderItem?
    /// Deletes one reminder.
    func delete(id: String) async throws
    /// Gives one reminder a new due date, and a matching alert when it has a time.
    func reschedule(id: String, to due: DueDate) async throws
    /// Marks one reminder completed; it stays in Reminders with its history.
    func complete(id: String) async throws
    /// Gives one reminder a new title.
    func rename(id: String, to title: String) async throws
    /// Replaces how one reminder repeats.
    func setRepeat(id: String, to repeats: ReminderRepeat) async throws
}

extension ReminderStore {
    func complete(id: String) async throws {
        throw ReminderStoreError.notFound
    }

    func rename(id: String, to title: String) async throws {
        throw ReminderStoreError.notFound
    }

    func setRepeat(id: String, to repeats: ReminderRepeat) async throws {
        throw ReminderStoreError.notFound
    }
}
