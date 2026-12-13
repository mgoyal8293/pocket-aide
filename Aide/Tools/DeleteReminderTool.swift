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
    }

    let store: any ReminderStore
    let state: ReminderConversationState
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        await perform(title: arguments.title, time: arguments.time)
    }

    /// The tool's work, apart from the model's argument type so it can be tested directly.
    func perform(title: String?, time: String?) async -> String {
        let finder = ReminderFinder(store: store, state: state, calendar: calendar, now: now)
        switch await finder.find(title: title, time: time) {
        case .found(let item):
            state.offer(PendingReminderChange(reminder: item, kind: .delete))
            let shown = ReminderChangeReply.confirmDelete(item, calendar: calendar, locale: locale)
            board.post(shown)
            return ToolReplyText.confirmation(shown, change: "deleted")
        case .ambiguous(let items):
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

/// What a tool tells the model about a reply the owner is shown as built.
enum ToolReplyText {
    static func shown(_ text: String) -> String {
        "The owner is shown this text exactly as written below. Do not repeat, change or add to it; reply only with: OK.\n\n" + text
    }

    static func confirmation(_ text: String, change: String) -> String {
        "The owner is shown this with Yes and Cancel buttons. Nothing has been \(change); it happens only if they tap Yes. Do not say it was \(change). Reply only with: Please confirm.\n\n" + text
    }
}
