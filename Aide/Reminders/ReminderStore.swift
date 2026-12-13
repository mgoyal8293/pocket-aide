import Foundation

/// A reminder as the tool wants it created, before it touches EventKit.
struct ReminderDraft: Equatable, Sendable {
    var title: String
    var due: DueDate?
    var notes: String?
}

/// Whether Aide may write to Reminders.
enum ReminderAccess: Equatable, Sendable {
    case granted
    case denied
    case restricted
}

/// Where reminders are written. The app uses EventKit; tests use a fake.
protocol ReminderStore: Sendable {
    /// Returns the current access, asking the owner the first time it is needed.
    func requestAccess() async -> ReminderAccess
    /// Saves the reminder to the default Reminders list.
    func save(_ draft: ReminderDraft) async throws
}
