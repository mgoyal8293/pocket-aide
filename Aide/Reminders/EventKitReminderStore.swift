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
        if let repeats = draft.repeats {
            let rule = Self.rule(repeats)
            if let ends = draft.repeatEnds {
                rule.recurrenceEnd = EKRecurrenceEnd(end: calendar.date(bySettingHour: 23, minute: 59, second: 0, of: ends) ?? ends)
            }
            reminder.addRecurrenceRule(rule)
        }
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

    func setRepeat(id: String, to repeats: ReminderRepeat) async throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderStoreError.notFound
        }
        for rule in reminder.recurrenceRules ?? [] {
            reminder.removeRecurrenceRule(rule)
        }
        reminder.addRecurrenceRule(Self.rule(repeats))
        try store.save(reminder, commit: true)
    }

    func rename(id: String, to title: String) async throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderStoreError.notFound
        }
        reminder.title = title
        try store.save(reminder, commit: true)
    }

    func complete(id: String) async throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderStoreError.notFound
        }
        reminder.isCompleted = true
        try store.save(reminder, commit: true)
    }

    private static func item(_ reminder: EKReminder, calendar: Calendar) -> ReminderItem {
        ReminderItem(
            id: reminder.calendarItemIdentifier,
            title: reminder.title ?? "",
            due: ReminderMapper.dueDate(from: reminder.dueDateComponents, calendar: calendar),
            isCompleted: reminder.isCompleted,
            repeats: reminder.recurrenceRules?.first.flatMap(repeats(from:))
        )
    }

    /// The series Reminders keeps. A monthly repeat on the 29th to 31st falls on the last day of a
    /// shorter month: the last of the days 28 up to the day asked for.
    static func rule(_ repeats: ReminderRepeat) -> EKRecurrenceRule {
        switch repeats {
        case .daily:
            return EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil)
        case .weekdays:
            return EKRecurrenceRule(recurrenceWith: .weekly, interval: 1,
                                    daysOfTheWeek: [.init(.monday), .init(.tuesday), .init(.wednesday), .init(.thursday), .init(.friday)],
                                    daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil,
                                    setPositions: nil, end: nil)
        case .weekly(let weekday):
            return EKRecurrenceRule(recurrenceWith: .weekly, interval: 1,
                                    daysOfTheWeek: [EKRecurrenceDayOfWeek(EKWeekday(rawValue: weekday) ?? .monday)],
                                    daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil,
                                    setPositions: nil, end: nil)
        case .monthly(let day):
            if day >= 29 {
                return EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, daysOfTheWeek: nil,
                                        daysOfTheMonth: (28...day).map { NSNumber(value: $0) }, monthsOfTheYear: nil,
                                        weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: [-1], end: nil)
            }
            return EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, daysOfTheWeek: nil,
                                    daysOfTheMonth: [NSNumber(value: day)], monthsOfTheYear: nil, weeksOfTheYear: nil,
                                    daysOfTheYear: nil, setPositions: nil, end: nil)
        case .yearly(let month, let day):
            return EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, daysOfTheWeek: nil,
                                    daysOfTheMonth: [NSNumber(value: day)], monthsOfTheYear: [NSNumber(value: month)],
                                    weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil)
        }
    }

    private static func repeats(from rule: EKRecurrenceRule) -> ReminderRepeat? {
        guard rule.interval == 1 else { return nil }
        switch rule.frequency {
        case .daily:
            return .daily
        case .weekly:
            let days = (rule.daysOfTheWeek ?? []).map { $0.dayOfTheWeek.rawValue }
            if Set(days) == Set([2, 3, 4, 5, 6]) { return .weekdays }
            return days.count == 1 ? .weekly(weekday: days[0]) : nil
        case .monthly:
            guard let day = rule.daysOfTheMonth?.map(\.intValue).max() else { return nil }
            return .monthly(day: day)
        case .yearly:
            guard let day = rule.daysOfTheMonth?.first?.intValue, let month = rule.monthsOfTheYear?.first?.intValue else { return nil }
            return .yearly(month: month, day: day)
        @unknown default:
            return nil
        }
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
