import EventKit
import Foundation

enum ReminderStoreError: LocalizedError {
    case noDefaultList
    case readFailed
    case notFound

    var errorDescription: String? {
        switch self {
        case .noDefaultList:
            return "there is no default Reminders list"
        case .readFailed:
            return "Reminders did not return a result"
        case .notFound:
            return "that reminder is no longer in Reminders"
        }
    }
}

/// Writes reminders to, and reads them from, the owner's Reminders app through EventKit.
final class EventKitReminderStore: ReminderStore, @unchecked Sendable {
    private let store = EKEventStore()
    private let calendar: Calendar

    init(calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
    }

    func requestAccess() async -> ReminderAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess:
            return .granted
        case .notDetermined:
            do {
                return try await store.requestFullAccessToReminders() ? .granted : .denied
            } catch {
                return .denied
            }
        case .restricted:
            return .restricted
        default:
            return .denied
        }
    }

    func save(_ draft: ReminderDraft) async throws -> ReminderItem {
        guard let list = store.defaultCalendarForNewReminders() else {
            throw ReminderStoreError.noDefaultList
        }
        let reminder = EKReminder(eventStore: store)
        ReminderMapper.apply(draft, to: reminder, calendar: calendar)
        reminder.calendar = list
        try store.save(reminder, commit: true)
        return Self.item(reminder, calendar: calendar)
    }

    func reminders(matching query: ReminderQuery) async throws -> [ReminderItem] {
        // The predicate's window is widened by a day on each side so a date-only reminder near a
        // boundary is never lost to how EventKit places it; the caller then filters exactly.
        let day: TimeInterval = 86_400
        let start = query.includeUndated ? nil : query.start?.addingTimeInterval(-day)
        let end = query.includeUndated ? nil : query.end?.addingTimeInterval(day)

        var items = try await fetch(store.predicateForIncompleteReminders(
            withDueDateStarting: start, ending: end, calendars: nil))
        if query.includeCompleted {
            items += try await fetch(store.predicateForCompletedReminders(
                withCompletionDateStarting: nil, ending: nil, calendars: nil))
        }
        return items
    }

    func reminder(id: String) async throws -> ReminderItem? {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            return nil
        }
        return Self.item(reminder, calendar: calendar)
    }

    func delete(id: String) async throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderStoreError.notFound
        }
        try store.remove(reminder, commit: true)
    }

    func reschedule(id: String, to due: DueDate) async throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderStoreError.notFound
        }
        ReminderMapper.reschedule(reminder, to: due, calendar: calendar)
        try store.save(reminder, commit: true)
    }

    private static func item(_ reminder: EKReminder, calendar: Calendar) -> ReminderItem {
        ReminderItem(
            id: reminder.calendarItemIdentifier,
            title: reminder.title ?? "",
            due: ReminderMapper.dueDate(from: reminder.dueDateComponents, calendar: calendar),
            isCompleted: reminder.isCompleted
        )
    }

    private func fetch(_ predicate: NSPredicate) async throws -> [ReminderItem] {
        let calendar = self.calendar
        return try await withCheckedThrowingContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                guard let reminders else {
                    continuation.resume(throwing: ReminderStoreError.readFailed)
                    return
                }
                continuation.resume(returning: reminders.map { Self.item($0, calendar: calendar) })
            }
        }
    }
}
