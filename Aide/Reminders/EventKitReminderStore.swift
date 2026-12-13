import EventKit
import Foundation

enum ReminderStoreError: LocalizedError {
    case noDefaultList

    var errorDescription: String? {
        switch self {
        case .noDefaultList:
            return "there is no default Reminders list"
        }
    }
}

/// Writes reminders to the owner's Reminders app through EventKit.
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

    func save(_ draft: ReminderDraft) async throws {
        guard let list = store.defaultCalendarForNewReminders() else {
            throw ReminderStoreError.noDefaultList
        }
        let reminder = EKReminder(eventStore: store)
        ReminderMapper.apply(draft, to: reminder, calendar: calendar)
        reminder.calendar = list
        try store.save(reminder, commit: true)
    }
}
