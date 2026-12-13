import Foundation

/// The reply the owner sees for a reminder listing. It is built here, in code, from exactly what
/// the store returned - the model never writes it.
enum ReminderListReply {
    static let settingsPath = "Settings > Privacy & Security > Reminders > Aide"

    /// "3 reminders today:" and one line per reminder, sorted by due time, or "No reminders due
    /// today." when the read succeeded and found none. `earlierOverdue` adds one extra line.
    static func listing(
        _ range: ReminderRange,
        items: [ReminderItem],
        earlierOverdue: Int,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        var lines: [String] = []
        if items.isEmpty {
            lines.append(emptyLine(range, calendar: calendar, locale: locale))
        } else {
            lines.append(countLine(range, count: items.count, calendar: calendar, locale: locale))
            for item in sorted(items) {
                lines.append(line(for: item, range: range, calendar: calendar, locale: locale))
            }
        }
        if earlierOverdue > 0 {
            lines.append("Plus \(earlierOverdue) overdue from earlier days - ask for overdue reminders to see them.")
        }
        return lines.joined(separator: "\n")
    }

    /// Said when Reminders could not be read because access is off. Never says "none".
    static func accessProblem(_ access: ReminderAccess) -> String {
        switch access {
        case .granted:
            return "I couldn't read your reminders. Please try again."
        case .denied:
            return "I couldn't read your reminders: Aide is not allowed to use Reminders. You can allow it in \(settingsPath), choosing Full Access, and then ask again."
        case .restricted:
            return "I couldn't read your reminders: access to Reminders is restricted on this iPhone, for example by Screen Time. It can be allowed in \(settingsPath) if Screen Time permits it."
        }
    }

    /// Said when the read itself failed. Never says "none".
    static func readFailure(_ error: Error) -> String {
        "I couldn't read your reminders (\(error.localizedDescription)). If it keeps happening, check that Aide has Full Access in \(settingsPath), then ask again."
    }

    /// By due time, undated ones last; same time by title.
    static func sorted(_ items: [ReminderItem]) -> [ReminderItem] {
        items.sorted { a, b in
            switch (a.due, b.due) {
            case let (x?, y?):
                if x.date != y.date { return x.date < y.date }
                if x.hasTime != y.hasTime { return !x.hasTime }
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            case (nil, nil):
                break
            }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    static func line(for item: ReminderItem, range: ReminderRange, calendar: Calendar, locale: Locale) -> String {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let shownTitle = title.isEmpty ? "(no title)" : title
        let done = item.isCompleted ? " (done)" : ""
        return "• \(when(item.due, range: range, calendar: calendar, locale: locale)) - \(shownTitle)\(done)"
    }

    private static func when(_ due: DueDate?, range: ReminderRange, calendar: Calendar, locale: Locale) -> String {
        guard let due else { return "No date" }
        let time = due.hasTime ? DueDateFormat.timeOfDay(due.date, calendar: calendar, locale: locale) : nil
        if range.isSingleDay {
            return time ?? "All day"
        }
        let day = DueDateFormat.shortDay(due.date, calendar: calendar, locale: locale)
        if let time {
            return "\(day), \(time)"
        }
        return day
    }

    private static func countLine(_ range: ReminderRange, count: Int, calendar: Calendar, locale: Locale) -> String {
        let noun = count == 1 ? "reminder" : "reminders"
        switch range {
        case .today:
            return "\(count) \(noun) today:"
        case .tomorrow:
            return "\(count) \(noun) tomorrow:"
        case .day(let date):
            return "\(count) \(noun) on \(spelledDay(date, calendar: calendar, locale: locale)):"
        case .overdue:
            return "\(count) overdue \(noun):"
        case .upcoming(let days):
            return "\(count) \(noun) in the next \(dayCount(days)):"
        case .all:
            return "\(count) \(noun) in all your lists:"
        }
    }

    private static func emptyLine(_ range: ReminderRange, calendar: Calendar, locale: Locale) -> String {
        switch range {
        case .today:
            return "No reminders due today."
        case .tomorrow:
            return "No reminders due tomorrow."
        case .day(let date):
            return "No reminders due on \(spelledDay(date, calendar: calendar, locale: locale))."
        case .overdue:
            return "No overdue reminders."
        case .upcoming(let days):
            return "No reminders due in the next \(dayCount(days))."
        case .all:
            return "No reminders in any of your lists."
        }
    }

    private static func spelledDay(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        DueDateFormat.spelledOut(DueDate(date: date, hasTime: false), calendar: calendar, locale: locale)
    }

    private static func dayCount(_ days: Int) -> String {
        let clamped = min(max(days, 1), ReminderRange.maximumUpcomingDays)
        return clamped == 1 ? "day" : "\(clamped) days"
    }
}
