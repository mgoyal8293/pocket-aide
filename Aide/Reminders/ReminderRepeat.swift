import Foundation

/// How a reminder repeats. Only the rules Reminders keeps as one simple series: every day, every
/// weekday, every week on one day, every month on one date, every year on one date.
enum ReminderRepeat: Equatable, Hashable, Sendable {
    case daily
    /// Monday to Friday.
    case weekdays
    /// `weekday` as `Calendar` counts: 1 is Sunday, 7 is Saturday.
    case weekly(weekday: Int)
    /// On this day of the month. On the 29th to 31st, a shorter month's last day is used.
    case monthly(day: Int)
    case yearly(month: Int, day: Int)

    /// "daily", "weekdays", "weekly:2", "monthly:30", "yearly:2-14": the scenario files' form.
    var code: String {
        switch self {
        case .daily: return "daily"
        case .weekdays: return "weekdays"
        case .weekly(let weekday): return "weekly:\(weekday)"
        case .monthly(let day): return "monthly:\(day)"
        case .yearly(let month, let day): return "yearly:\(month)-\(day)"
        }
    }

    init?(code: String) {
        let parts = code.lowercased().split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first {
        case "daily": self = .daily
        case "weekdays": self = .weekdays
        case "weekly":
            guard parts.count == 2, let day = Int(parts[1]), (1...7).contains(day) else { return nil }
            self = .weekly(weekday: day)
        case "monthly":
            guard parts.count == 2, let day = Int(parts[1]), (1...31).contains(day) else { return nil }
            self = .monthly(day: day)
        case "yearly":
            let date = parts.count == 2 ? parts[1].split(separator: "-").compactMap { Int($0) } : []
            guard date.count == 2, (1...12).contains(date[0]), (1...31).contains(date[1]) else { return nil }
            self = .yearly(month: date[0], day: date[1])
        default:
            return nil
        }
    }

    /// "every month on the 30th", said back so he hears the repeat.
    func text(locale: Locale) -> String {
        switch self {
        case .daily:
            return "every day"
        case .weekdays:
            return "every weekday (Monday to Friday)"
        case .weekly(let weekday):
            return "every \(Self.weekdayName(weekday, locale: locale))"
        case .monthly(let day):
            return "every month on the \(Self.ordinal(day))"
        case .yearly(let month, let day):
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            let name = calendar.monthSymbols[max(0, min(11, month - 1))]
            return "every year on \(day) \(name)"
        }
    }

    /// What a monthly repeat on the 29th to 31st does in a shorter month, or nil.
    var shortMonthNote: String? {
        guard case .monthly(let day) = self, day >= 29 else { return nil }
        return "In months without a \(Self.ordinal(day)), it comes on the last day of the month (28 or 29 February)."
    }

    static func weekdayName(_ weekday: Int, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        return calendar.weekdaySymbols[max(0, min(6, weekday - 1))]
    }

    /// "1st", "2nd", "30th".
    static func ordinal(_ day: Int) -> String {
        let tens = (day / 10) % 10
        let suffix: String
        if tens == 1 {
            suffix = "th"
        } else {
            switch day % 10 {
            case 1: suffix = "st"
            case 2: suffix = "nd"
            case 3: suffix = "rd"
            default: suffix = "th"
            }
        }
        return "\(day)\(suffix)"
    }
}
