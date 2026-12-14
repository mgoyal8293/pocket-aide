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
        "it",
    ]

    private static let ordinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5,
        "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10,
        "1st": 1, "2nd": 2, "3rd": 3, "4th": 4, "5th": 5,
        "6th": 6, "7th": 7, "8th": 8, "9th": 9, "10th": 10,
    ]

    /// The position a single counting word names in a list of `count` ("second" is 2, "last" is
    /// `count`), or nil when the word does not count.
    static func ordinal(_ word: String, count: Int) -> Int? {
        let word = word.lowercased()
        if word == "last" { return count }
        return ordinals[word]
    }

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
                guard words.allSatisfy({ Self.titleHas(title, $0) }) else { return false }
            }
            if let time {
                guard let due = item.due, due.hasTime else { return false }
                let parts = calendar.dateComponents([.hour, .minute], from: due.date)
                // "12:00" or "1:00" with no am or pm names either half of the day: "the 12:00 one"
                // is the reminder at 12:00 AM too.
                let halfSaid = rawTime.map { $0.lowercased().contains("am") || $0.lowercased().contains("pm") } ?? false
                let sameHour = halfSaid || time.hour > 12 ? parts.hour == time.hour : (parts.hour ?? -1) % 12 == time.hour % 12
                guard sameHour, parts.minute == time.minute else { return false }
            }
            return true
        }
    }

    /// Whether a title holds the word, allowing one slip in a longer word ("electrcity").
    static func titleHas(_ title: String, _ word: String) -> Bool {
        if title.contains(word) { return true }
        guard word.count >= 5 else { return false }
        let titleWords = title.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 4 }
        return titleWords.contains { distance($0, word) <= (word.count >= 8 ? 2 : 1) }
    }

    /// Edit distance: letters added, removed or changed.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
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
        // The date is always named, so two alike can be told apart: "tomorrow, Wed, 16 Dec at 6:00 PM".
        let short = ReminderChangeReply.dueText(due, calendar: calendar, locale: locale, now: now, short: true)
        let day = DueDateFormat.shortDay(due.date, calendar: calendar, locale: locale)
        // "1:00 PM on Mon, 14 Dec - today": the time first, then the date, then which day that is.
        let relative = short.contains("today") ? "today" : "tomorrow"
        let clock = due.hasTime ? "\(DueDateFormat.timeOfDay(due.date, calendar: calendar, locale: locale)) on " : ""
        let named = short.contains(day) ? short : "\(clock)\(day) - \(relative)"
        return "\"\(item.title)\" (\(named))"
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
        var text = "Delete this reminder?\n• \(item.title)\nDue: \(dueLine(item.due, calendar: calendar, locale: locale))"
        if let repeats = item.repeats {
            text += "\nIt repeats \(repeats.text(locale: locale)): Yes deletes the whole series, not only the next one."
        }
        return text
    }

    static func confirmMove(_ item: ReminderItem, to due: DueDate, calendar: Calendar, locale: Locale) -> String {
        var text = "Move this reminder?\n• \(item.title)\nNow due: \(dueLine(item.due, calendar: calendar, locale: locale))\nNew due: \(dueLine(due, calendar: calendar, locale: locale))"
        if let repeats = item.repeats {
            text += "\nIt repeats \(repeats.text(locale: locale)): Reminders moves the whole series, not only this one."
        }
        return text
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
        "I couldn't change your reminders: \(ReminderAccessText.reason(access)) Nothing was changed."
    }

    /// Said for a second delete or move in the same message: one Yes answers one change.
    static func oneAtATime(_ item: ReminderItem) -> String {
        "One change at a time: answer the question above first, then ask me about \"\(item.title)\" again. Nothing was changed for it."
    }
}
