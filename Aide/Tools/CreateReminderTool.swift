import Foundation
import FoundationModels

/// Creates a reminder in the default Reminders list.
///
/// The model passes the due date as local wall-clock text; it is read in the phone's own time
/// zone and checked before anything is written. A date in the past is sent back to the model so
/// it asks the owner again instead of creating the reminder.
struct CreateReminderTool: Tool {
    let name = "createReminder"
    let description = "Creates a reminder in the owner's Reminders app. Use it whenever the owner asks to be reminded of something."

    @Generable
    struct Arguments {
        @Guide(description: "Short title for the reminder, for example: Pay the hydro bill")
        var title: String

        @Guide(description: "When it is due, in local time, as yyyy-MM-dd'T'HH:mm, or yyyy-MM-dd when no time was given. Leave empty when no date was given.")
        var due: String?

        @Guide(description: "Extra details the owner gave, if any")
        var notes: String?
    }

    let store: any ReminderStore
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date
    /// Where the outcome is left in case a built reply replaces the model's words this turn.
    var board: ToolReplyBoard?
    /// Remembers the reminder created, so "move it to 5pm" means this one.
    var state: ReminderConversationState?

    func call(arguments: Arguments) async throws -> String {
        let result = try await perform(title: arguments.title, due: arguments.due, notes: arguments.notes)
        board?.postAside(Self.ownerText(result))
        return result
    }

    /// The outcome as the owner reads it: a created reminder as is, a refusal without the part
    /// meant for the model.
    static func ownerText(_ result: String) -> String {
        guard result.hasPrefix("Not created") else { return result }
        for modelPart in [". Ask the owner", ". Call the tool"] {
            if let start = result.range(of: modelPart) {
                return String(result[..<start.lowerBound]) + "."
            }
        }
        return result
    }

    /// The tool's work, apart from the model's argument type so it can be tested directly.
    func perform(title rawTitle: String, due rawDue: String?, notes rawNotes: String?) async throws -> String {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            return "Not created: the reminder has no title. Ask the owner what to remind them about."
        }

        var dueDate: DueDate?
        if let rawDue, !rawDue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let validator = DueDateValidator(calendar: calendar)
            // A date with no time is set for 9:00 AM (the owner's rule), so the check below is of
            // the moment that will be saved.
            let checked = validator.parse(rawDue).map { localTextFor(withDefaultTime($0)) } ?? rawDue
            switch validator.check(checked, now: now()) {
            case .valid(let due):
                dueDate = due
            case .inPast(let due):
                let spelled = DueDateFormat.spelledOut(due, calendar: calendar, locale: locale)
                return "Not created: \(spelled) is already in the past. Ask the owner for a date and time that is still to come."
            case .unreadable:
                return "Not created: the due date \"\(rawDue)\" could not be read. Call the tool again with the date as yyyy-MM-dd'T'HH:mm or yyyy-MM-dd."
            }
        }

        let notes = rawNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = ReminderDraft(
            title: title,
            due: dueDate,
            notes: (notes?.isEmpty ?? true) ? nil : notes
        )

        let access = await store.requestAccess()
        guard access == .granted else {
            return "Not created: \(ReminderAccessText.reason(access))"
        }

        do {
            let saved = try await store.save(draft)
            // The reminder "move it" or "delete it" means next.
            state?.setFocus(saved)
            state?.noteCreated(saved)
            state?.noteSpoken(Self.spoken(saved, now: now(), calendar: calendar, locale: locale))
        } catch {
            return "Not created: Reminders could not save it (\(error.localizedDescription))."
        }

        if let dueDate {
            let spelled = DueDateFormat.spelledOut(dueDate, calendar: calendar, locale: locale)
            return "Created the reminder \"\(title)\" in the default Reminders list, due \(spelled)."
        }
        return "Created the reminder \"\(title)\" in the default Reminders list, with no due date."
    }

    /// When a reminder given a date but no time is due.
    static let defaultHour = 9

    /// A date with no time - or the midnight the model writes for one, when the owner's words name
    /// no midnight - becomes 9:00 AM that day. Today after 9:00 stays a date with no time, since
    /// 9:00 has passed.
    func withDefaultTime(_ due: DueDate) -> DueDate {
        let parts = calendar.dateComponents([.hour, .minute], from: due.date)
        let midnight = due.hasTime && parts.hour == 0 && parts.minute == 0
        guard !due.hasTime || (midnight && !Self.namesMidnight(state?.ownerMessage)) else { return due }
        let day = calendar.startOfDay(for: due.date)
        guard let nine = calendar.date(bySettingHour: Self.defaultHour, minute: 0, second: 0, of: day) else { return due }
        if nine > now() {
            return DueDate(date: nine, hasTime: true)
        }
        return DueDate(date: day, hasTime: false)
    }

    /// Whether the owner asked for midnight himself ("at midnight", "12 am", "00:00"). With no
    /// message known, a midnight given is taken as asked for.
    static func namesMidnight(_ message: String?) -> Bool {
        guard let message else { return true }
        let pattern = "\\bmidnight\\b|\\b12(?::00)?\\s*a\\.?\\s?m\\b|\\b0?0:00\\b|\\b24:00\\b"
        return message.lowercased().range(of: pattern, options: .regularExpression) != nil
    }

    /// The due date as the validator reads it: yyyy-MM-dd'T'HH:mm, or yyyy-MM-dd.
    private func localTextFor(_ due: DueDate) -> String {
        let stamp = DueDateFormat.localTimestamp(due.date, timeZone: calendar.timeZone)
        return due.hasTime ? stamp : String(stamp.prefix(10))
    }

    /// Read aloud for a reminder created: "buy medicine, today at 2:27 AM. Reminder set."
    static func spoken(_ item: ReminderItem, now: Date, calendar: Calendar, locale: Locale) -> String {
        guard item.due != nil else { return "\(SpokenReminder.title(item)). Reminder set, with no date." }
        return "\(SpokenReminder.line(item, now: now, calendar: calendar, locale: locale)). Reminder set."
    }
}
