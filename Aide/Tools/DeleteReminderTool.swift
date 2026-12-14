import Foundation
import FoundationModels

/// Offers to delete one reminder, found by words from its title or by its due time.
///
/// Nothing is deleted here. The owner is shown the reminder with Yes and Cancel buttons, and only
/// Yes deletes it (`ReminderChanges.confirm`).
struct DeleteReminderTool: Tool {
    let name = "deleteReminder"
    let description = "Offers to delete one of the owner's reminders, found by words from its title or by its due time. The owner must tap Yes before anything is deleted."

    @Generable
    struct Arguments {
        @Guide(description: "Words from the reminder's title, for example: buy groceries. Leave empty if the owner named it only by time.")
        var title: String?

        @Guide(description: "The due time the owner named it by, as HH:mm on a 24-hour clock, for example 13:00 for 1pm. Leave empty if not given.")
        var time: String?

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
        await perform(title: arguments.title, time: arguments.time, position: arguments.position)
    }

    /// The tool's work, apart from the model's argument type so it can be tested directly.
    /// With no title, time or position, it is the reminder last talked about ("delete it").
    func perform(title: String?, time: String?, position: Int? = nil) async -> String {
        let finder = ReminderFinder(store: store, state: state, calendar: calendar, now: now)
        switch await finder.find(title: title, time: time, position: position) {
        case .found(let item):
            guard state.offer(PendingReminderChange(reminder: item, kind: .delete)) else {
                let shown = ReminderChangeReply.oneAtATime(item)
                board.post(shown)
                return ToolReplyText.shown(shown)
            }
            let shown = ReminderChangeReply.confirmDelete(item, calendar: calendar, locale: locale)
            board.post(shown)
            state.noteSpoken("\(SpokenReminder.line(item, now: now(), calendar: calendar, locale: locale)). Delete it?")
            return ToolReplyText.confirmation(shown, change: "deleted")
        case .ambiguous(let items):
            state.setAsking(.delete, items: items)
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
    }
}
