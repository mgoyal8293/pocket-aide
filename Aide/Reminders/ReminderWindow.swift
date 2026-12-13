import Foundation

/// Which reminders the owner asked to see.
enum ReminderRange: Equatable, Sendable {
    case today
    case tomorrow
    /// One given day; the date is the start of that day on the phone.
    case day(Date)
    case overdue
    /// Today and the days after it, `days` days in all.
    case upcoming(days: Int)
    /// Every reminder in every list, including ones with no due date.
    case all

    static let defaultUpcomingDays = 7
    static let maximumUpcomingDays = 366

    /// Whether the window starts at the start of today, so reminders overdue from earlier days
    /// are worth mentioning in one extra line.
    var startsToday: Bool {
        switch self {
        case .today, .upcoming:
            return true
        case .tomorrow, .day, .overdue, .all:
            return false
        }
    }

    /// Whether the listing spans one day, so each line needs only a time.
    var isSingleDay: Bool {
        switch self {
        case .today, .tomorrow, .day:
            return true
        case .overdue, .upcoming, .all:
            return false
        }
    }
}

/// Turns a range into due-date bounds in the phone's time zone, and decides exactly which
/// reminders fall inside them. Days are counted with the calendar, so a day that gains or loses
/// an hour to daylight saving still runs from midnight to midnight.
struct ReminderWindow: Equatable {
    let range: ReminderRange
    /// Inclusive. Nil means no lower bound.
    let start: Date?
    /// Exclusive. Nil means no upper bound.
    let end: Date?
    let includeUndated: Bool
    let includeCompleted: Bool
    /// The moment the window was made; used for what counts as overdue.
    let now: Date
    let calendar: Calendar

    init(_ range: ReminderRange, includeCompleted: Bool, now: Date, calendar: Calendar) {
        self.range = range
        self.includeCompleted = includeCompleted
        self.now = now
        self.calendar = calendar

        let today = calendar.startOfDay(for: now)
        func days(_ count: Int, after day: Date) -> Date {
            calendar.date(byAdding: .day, value: count, to: day) ?? day.addingTimeInterval(Double(count) * 86_400)
        }

        switch range {
        case .today:
            start = today
            end = days(1, after: today)
            includeUndated = false
        case .tomorrow:
            start = days(1, after: today)
            end = days(2, after: today)
            includeUndated = false
        case .day(let date):
            let day = calendar.startOfDay(for: date)
            start = day
            end = days(1, after: day)
            includeUndated = false
        case .overdue:
            start = nil
            end = now
            includeUndated = false
        case .upcoming(let count):
            let clamped = min(max(count, 1), ReminderRange.maximumUpcomingDays)
            start = today
            end = days(clamped, after: today)
            includeUndated = false
        case .all:
            start = nil
            end = nil
            includeUndated = true
        }
    }

    /// The query sent to the store.
    var query: ReminderQuery {
        ReminderQuery(start: start, end: end, includeUndated: includeUndated, includeCompleted: includeCompleted)
    }

    /// Whether a reminder read from the store belongs in this listing.
    func contains(_ item: ReminderItem) -> Bool {
        if item.isCompleted && !includeCompleted {
            return false
        }
        guard let due = item.due else {
            return includeUndated
        }
        if case .overdue = range {
            return ReminderWindow.isOverdue(due, now: now, calendar: calendar)
        }
        if let start, due.date < start { return false }
        if let end, due.date >= end { return false }
        return true
    }

    /// The incomplete reminders overdue from days before today, for the one extra line.
    func earlierOverdue(in items: [ReminderItem]) -> [ReminderItem] {
        let today = calendar.startOfDay(for: now)
        return items.filter { item in
            guard !item.isCompleted, let due = item.due else { return false }
            return due.date < today
        }
    }

    /// The query for reminders overdue from earlier days.
    var earlierOverdueQuery: ReminderQuery {
        ReminderQuery(start: nil, end: calendar.startOfDay(for: now))
    }

    /// A reminder with a time is overdue once that time has passed; a date-only one once its day
    /// has passed.
    static func isOverdue(_ due: DueDate, now: Date, calendar: Calendar) -> Bool {
        if due.hasTime {
            return due.date < now
        }
        return calendar.startOfDay(for: due.date) < calendar.startOfDay(for: now)
    }
}
