import Foundation

/// Finds the reminder the owner means by words from its title ("the buy groceries one") and/or
/// its due time ("the 1pm one").
struct ReminderMatcher {
    let calendar: Calendar

    /// How far ahead "upcoming" reaches when the reminder is not in the last list shown.
    static let upcomingDays = 30

    /// Words that name no reminder in particular.
    private static let fillerWords: Set<String> = [
        "the", "a", "an", "one", "my", "reminder", "reminders", "to", "for", "about", "that", "this",
    ]

    /// The reminders that match every criterion given. With no usable criterion, nothing matches.
    func matches(title rawTitle: String?, time rawTime: String?, among items: [ReminderItem]) -> [ReminderItem] {
        let words = Self.words(rawTitle)
        let time = Self.parseTime(rawTime)
        let hasTimeText = !(rawTime?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasTimeText && time == nil {
            return []
        }
        guard !words.isEmpty || time != nil else { return [] }

        return items.filter { item in
            if !words.isEmpty {
                let title = item.title.lowercased()
                guard words.allSatisfy({ title.contains($0) }) else { return false }
            }
            if let time {
                guard let due = item.due, due.hasTime else { return false }
                let parts = calendar.dateComponents([.hour, .minute], from: due.date)
                guard parts.hour == time.hour, parts.minute == time.minute else { return false }
            }
            return true
        }
    }

    static func words(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !fillerWords.contains($0) }
    }

    /// Reads "13:00", "9:30", "1pm", "1 PM" or "1:30 pm" as an hour and minute on a 24-hour clock.
    static func parseTime(_ raw: String?) -> (hour: Int, minute: Int)? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !text.isEmpty else {
            return nil
        }
        text = text.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: " ", with: "")
        var meridiem: String?
        for suffix in ["am", "pm"] where text.hasSuffix(suffix) {
            meridiem = suffix
            text = String(text.dropLast(suffix.count))
        }
        let pieces = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(pieces.count),
              let hour = Int(pieces[0]),
              pieces.count == 1 || pieces[1].count == 2,
              let minute = pieces.count > 1 ? Int(pieces[1]) : 0
        else { return nil }
        if pieces.count == 3 {
            guard pieces[2].count == 2, Int(pieces[2]) != nil else { return nil }
        }
        guard (0...59).contains(minute) else { return nil }

        switch meridiem {
        case "am":
            guard (1...12).contains(hour) else { return nil }
            return (hour == 12 ? 0 : hour, minute)
        case "pm":
            guard (1...12).contains(hour) else { return nil }
            return (hour == 12 ? 12 : hour + 12, minute)
        default:
            guard (0...23).contains(hour), pieces.count > 1 else { return nil }
            return (hour, minute)
        }
    }

    /// "today", "tomorrow" or "Fri, Dec 18" - how each match is named in a short question.
    func label(_ item: ReminderItem, now: Date, locale: Locale) -> String {
        guard let due = item.due else { return "\"\(item.title)\" (no date)" }
        return "\"\(item.title)\" (\(ReminderChangeReply.dueText(due, calendar: calendar, locale: locale, now: now, short: true)))"
    }
}

/// Text for deletes and moves, built in code.
enum ReminderChangeReply {
    /// "1:00 PM today", "Fri, Dec 18 at 6:00 PM", "Fri, Dec 18", or the full spelled-out form.
    static func dueText(_ due: DueDate, calendar: Calendar, locale: Locale, now: Date, short: Bool) -> String {
        if !short {
            return DueDateFormat.spelledOut(due, calendar: calendar, locale: locale)
        }
        let time = due.hasTime ? DueDateFormat.timeOfDay(due.date, calendar: calendar, locale: locale) : nil
        let day: String
        if calendar.isDate(due.date, inSameDayAs: now) {
            day = "today"
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                  calendar.isDate(due.date, inSameDayAs: tomorrow) {
            day = "tomorrow"
        } else {
            day = DueDateFormat.shortDay(due.date, calendar: calendar, locale: locale)
        }
        guard let time else { return day }
        return day == "today" || day == "tomorrow" ? "\(time) \(day)" : "\(day) at \(time)"
    }

    static func dueLine(_ due: DueDate?, calendar: Calendar, locale: Locale) -> String {
        guard let due else { return "no due date" }
        return DueDateFormat.spelledOut(due, calendar: calendar, locale: locale)
    }

    static func confirmDelete(_ item: ReminderItem, calendar: Calendar, locale: Locale) -> String {
        "Delete this reminder?\n• \(item.title)\nDue: \(dueLine(item.due, calendar: calendar, locale: locale))"
    }

    static func confirmMove(_ item: ReminderItem, to due: DueDate, calendar: Calendar, locale: Locale) -> String {
        "Move this reminder?\n• \(item.title)\nNow due: \(dueLine(item.due, calendar: calendar, locale: locale))\nNew due: \(dueLine(due, calendar: calendar, locale: locale))"
    }

    static func ambiguous(_ items: [ReminderItem], matcher: ReminderMatcher, now: Date, locale: Locale) -> String {
        let names = items.prefix(5).map { matcher.label($0, now: now, locale: locale) }
        let list: String
        if names.count == 2 {
            list = "\(names[0]) or \(names[1])"
        } else {
            list = names.dropLast().joined(separator: ", ") + ", or " + (names.last ?? "")
        }
        let more = items.count > 5 ? " (and \(items.count - 5) more)" : ""
        return "Which one do you mean: \(list)\(more)?"
    }

    static func noMatch(title: String?, time: String?) -> String {
        var described: [String] = []
        if let title, !ReminderMatcher.words(title).isEmpty { described.append("\"\(title)\"") }
        if let time, !time.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { described.append("due at \(time)") }
        let what = described.isEmpty ? "" : " " + described.joined(separator: " ")
        return "I couldn't find a reminder\(what) in the list I last showed or in the next \(ReminderMatcher.upcomingDays) days. Nothing was changed."
    }

    static func accessProblem(_ access: ReminderAccess) -> String {
        switch access {
        case .granted:
            return "I couldn't reach your reminders. Nothing was changed; please try again."
        case .denied:
            return "I couldn't change your reminders: Aide is not allowed to use Reminders. You can allow it in \(ReminderListReply.settingsPath), choosing Full Access, and then ask again. Nothing was changed."
        case .restricted:
            return "I couldn't change your reminders: access to Reminders is restricted on this iPhone, for example by Screen Time. Nothing was changed."
        }
    }
}
