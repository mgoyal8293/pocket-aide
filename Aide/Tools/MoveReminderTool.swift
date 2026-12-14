import Foundation
import FoundationModels

/// Offers to move (reschedule) one reminder, found by words from its title or by its due time.
///
/// Nothing is moved here. The owner is shown the reminder with its current and new due time and
/// Yes and Cancel buttons, and only Yes moves it (`ReminderChanges.confirm`).
struct MoveReminderTool: Tool {
    let name = "moveReminder"
    let description = "Offers to move one of the owner's reminders to a new date and/or time, found by words from its title or by its due time. The owner must tap Yes before anything is moved."

    @Generable
    struct Arguments {
        @Guide(description: "Words from the reminder's title, for example: call the dentist. Leave empty if the owner named it only by time.")
        var title: String?

        @Guide(description: "The current due time the owner named it by, as HH:mm on a 24-hour clock, for example 13:00 for 1pm. Leave empty if not given.")
        var time: String?

        @Guide(description: "The new date, in local time, as yyyy-MM-dd. Leave empty to keep the same date.")
        var newDate: String?

        @Guide(description: "The new time, as HH:mm on a 24-hour clock. Leave empty to keep the same time, for example for \"tomorrow at the same time\".")
        var newTime: String?

        @Guide(description: "Only when the owner counts in the last list shown: 2 for \"the second one\". Leave empty otherwise.")
        var position: Int?
    }

    let store: any ReminderStore
    let state: ReminderConversationState
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        await perform(title: arguments.title, time: arguments.time,
                      newDate: arguments.newDate, newTime: arguments.newTime, position: arguments.position)
    }

    /// The tool's work, apart from the model's argument type so it can be tested directly.
    /// With no title, time or position, it is the reminder last talked about ("move it to 5pm").
    func perform(title: String?, time: String?, newDate: String?, newTime: String?, position: Int? = nil) async -> String {
        let finder = ReminderFinder(store: store, state: state, calendar: calendar, now: now)
        let item: ReminderItem
        switch await finder.find(title: title, time: time, position: position) {
        case .found(let found):
            item = found
        case .ambiguous(let items):
            state.setAsking(.move(newDate: newDate, newTime: newTime), items: items)
            let question = ReminderChangeReply.ambiguous(
                items, matcher: ReminderMatcher(calendar: calendar), now: now(), locale: locale)
            board.post(question)
            return ToolReplyText.shown(question)
        case .none:
            let shown = ReminderChangeReply.noMatch(title: title, time: time)
            board.post(shown)
            return ToolReplyText.shown(shown)
        case .unreadable(let shown):
            board.post(shown)
            return ToolReplyText.shown(shown)
        }

        // "move the rent reminder": found, but no new date or time - ask for it, once.
        if (newDate ?? "").trimmingCharacters(in: .whitespaces).isEmpty && (newTime ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            state.setFocus(item)
            let shown = "When should \"\(item.title)\" move to? It's due \(ReminderChangeReply.dueLine(item.due, calendar: calendar, locale: locale)) now."
            board.post(shown)
            return ToolReplyText.shown(shown)
        }
        switch MoveTarget(calendar: calendar).resolve(original: item.due, newDate: newDate, newTime: newTime, now: now()) {
        case .valid(let due):
            guard state.offer(PendingReminderChange(reminder: item, kind: .move(to: due))) else {
                let shown = ReminderChangeReply.oneAtATime(item)
                board.post(shown)
                return ToolReplyText.shown(shown)
            }
            let shown = ReminderChangeReply.confirmMove(item, to: due, calendar: calendar, locale: locale)
            board.post(shown)
            let newWhen = SpokenReminder.when(due, now: now(), calendar: calendar, locale: locale)
            state.noteSpoken("\(SpokenReminder.line(item, now: now(), calendar: calendar, locale: locale)). Move it to \(newWhen)?")
            return ToolReplyText.confirmation(shown, change: "moved")
        case .inPast(let due):
            let shown = "\(DueDateFormat.spelledOut(due, calendar: calendar, locale: locale)) is already in the past, so \"\(item.title)\" was not moved. When should it move to?"
            board.post(shown)
            let newWhen = SpokenReminder.when(due, now: now(), calendar: calendar, locale: locale)
            state.noteSpoken("\(SpokenReminder.title(item)): \(newWhen) has already passed, so it was not moved. When should it move to?")
            return ToolReplyText.shown(shown)
        case .unreadable(let message):
            return message
        }
    }
}
