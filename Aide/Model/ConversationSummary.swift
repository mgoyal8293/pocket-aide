import Foundation

/// The running summary of the conversation, written in code from `ReminderConversationState` and
/// put into every new session's instructions, so a follow-up ("what about tomorrow?", "move it to
/// 5pm", "delete the second one") is understood without the owner repeating the subject.
///
/// It has to fit the on-device model's small window (about 4,096 tokens on iOS 26, shared by the
/// instructions, the tool definitions, the message, any tool result and the reply), so it is held
/// to `characterBudget`. The reminders last shown and the one last talked about are always kept;
/// the turns go first, oldest first.
enum ConversationSummary {
    /// About 400 tokens at roughly four characters a token.
    static let characterBudget = 1_600
    /// Lines of the last list written out; the rest are counted, and still resolve by position in code.
    static let maximumListedLines = 10
    /// Each title and each side of a turn is cut to this many characters.
    static let titleLength = 48
    static let turnLength = 100

    /// The summary, or nil when there is nothing to carry yet.
    static func text(_ state: ReminderConversationState, now: Date, calendar: Calendar, locale: Locale,
                     medicines: MedicineConversationState? = nil,
                     contacts: ContactConversationState? = nil,
                     messages: MessageConversationState? = nil,
                     photos: PhotoConversationState? = nil) -> String? {
        let fixed = fixedLines(state, now: now, calendar: calendar, locale: locale)
            + (medicines.map(medicineLines) ?? [])
            + (contacts.map(contactLines) ?? [])
            + (messages.map(messageLines) ?? [])
            + (photos.map(photoLines) ?? [])
        var turns = state.turns
        guard !fixed.isEmpty || !turns.isEmpty else { return nil }

        while true {
            let text = render(fixed: fixed, turns: turns)
            if text.count <= characterBudget || turns.isEmpty {
                return text
            }
            turns.removeFirst()
        }
    }

    private static func render(fixed: [String], turns: [ConversationTurn]) -> String {
        var lines = ["What has been said so far, kept by the app:"]
        lines += fixed
        if !turns.isEmpty {
            lines.append("Recent turns, oldest first:")
            for turn in turns {
                lines.append("Owner: \(short(turn.owner, turnLength))")
                lines.append("Friday: \(short(turn.reply, turnLength))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The lines never trimmed: topic, last request, the last list and the reminder last talked about.
    private static func fixedLines(_ state: ReminderConversationState, now: Date, calendar: Calendar, locale: Locale) -> [String] {
        var lines: [String] = []
        if let topic = state.topic {
            lines.append("Topic: \(topic).")
        }
        if let request = state.lastRequest {
            let completed = request.includeCompleted ? ", includeCompleted true" : ""
            lines.append("Last request: listReminders with \(rangeArguments(request.range, calendar: calendar))\(completed) (\(rangeWords(request.range, calendar: calendar, locale: locale))).")
        }
        let shown = state.shownPositions
        if !shown.isEmpty {
            lines.append("Reminders last shown, by position:")
            for (index, entry) in shown.prefix(maximumListedLines).enumerated() {
                let title = short(entry.item.title, titleLength)
                if entry.deleted {
                    lines.append("\(index + 1). (deleted since) \(title)")
                } else {
                    lines.append("\(index + 1). \(due(entry.item, now: now, calendar: calendar, locale: locale)) - \(title)")
                }
            }
            if shown.count > maximumListedLines {
                lines.append("...and \(shown.count - maximumListedLines) more, up to position \(shown.count).")
            }
        }
        if let focus = state.focus {
            // The 24-hour time too, as the tools take it, so "12:00 AM" is never passed as "12:00".
            var clock = ""
            if let due = focus.due, due.hasTime {
                let parts = calendar.dateComponents([.hour, .minute], from: due.date)
                clock = String(format: " (%02d:%02d on a 24-hour clock)", parts.hour ?? 0, parts.minute ?? 0)
            }
            lines.append("The reminder last talked about (\"it\", \"its\", \"this\" or \"that\"): \(short(focus.title, titleLength)), \(due(focus, now: now, calendar: calendar, locale: locale))\(clock).")
        }
        return lines
    }

    /// The medicines last listed and the one last talked about, by name.
    static func medicineLines(_ medicines: MedicineConversationState) -> [String] {
        var lines: [String] = []
        let listed = medicines.listed
        if !listed.isEmpty {
            let names = listed.prefix(maximumListedLines).enumerated()
                .map { "\($0.offset + 1). \(short($0.element.name, titleLength))" }
                .joined(separator: "; ")
            lines.append("Medicines last shown, by position: \(names).")
        }
        if let focus = medicines.focus {
            lines.append("The medicine last talked about (\"it\" while the topic is medicines): \(short(focus.name, titleLength)).")
        }
        return lines
    }

    /// The contact last talked about, by name only: his own words supply any new detail.
    static func contactLines(_ contacts: ContactConversationState) -> [String] {
        guard let focus = contacts.focus else { return [] }
        return ["The contact last talked about (\"he\", \"she\", \"his\", \"her\" while the topic is contacts): \(short(focus.name, titleLength))."]
    }

    /// The message last opened, so "send it to Priya too" is understood. His words are kept as
    /// said; code, not the model, sends them again.
    static func messageLines(_ messages: MessageConversationState) -> [String] {
        guard let last = messages.last else { return [] }
        return ["The message last opened (\"it\" while the topic is messages): \(last.channel.appName) to \(short(last.name, titleLength)): \"\(short(last.text, turnLength))\"."]
    }

    /// The photos last shown or sorted, so "add those to Family too" is understood.
    static func photoLines(_ photos: PhotoConversationState) -> [String] {
        guard let selection = photos.selection else { return [] }
        return ["The photos last talked about (\"those\", \"them\" while the topic is photos): \(short(selection.description, titleLength))."]
    }

    private static func due(_ item: ReminderItem, now: Date, calendar: Calendar, locale: Locale) -> String {
        guard let due = item.due else { return "no date" }
        return ReminderChangeReply.dueText(due, calendar: calendar, locale: locale, now: now, short: true)
    }

    /// The listReminders arguments that asked for this range.
    static func rangeArguments(_ range: ReminderRange, calendar: Calendar) -> String {
        switch range {
        case .today: return "range today"
        case .tomorrow: return "range tomorrow"
        case .day(let date):
            let ymd = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "range date, date %04d-%02d-%02d", ymd.year ?? 0, ymd.month ?? 0, ymd.day ?? 0)
        case .overdue: return "range overdue"
        case .upcoming(let days): return "range upcoming, days \(days)"
        case .all: return "range all"
        }
    }

    private static func rangeWords(_ range: ReminderRange, calendar: Calendar, locale: Locale) -> String {
        switch range {
        case .today: return "due today"
        case .tomorrow: return "due tomorrow"
        case .day(let date):
            return "due on " + DueDateFormat.spelledOut(DueDate(date: date, hasTime: false), calendar: calendar, locale: locale)
        case .overdue: return "overdue"
        case .upcoming(let days): return "due in the next \(days) days"
        case .all: return "all of them"
        }
    }

    /// One line, cut to `limit` characters.
    static func short(_ text: String, _ limit: Int) -> String {
        let line = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
        guard line.count > limit else { return line }
        return String(line.prefix(limit - 3)) + "..."
    }
}
