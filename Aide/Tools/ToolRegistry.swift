import Foundation
import FoundationModels

/// The one place tools are registered. A later capability adds its tool file and one line here.
enum ToolRegistry {
    /// What the tools need from the phone, passed in so tests can supply their own.
    struct Dependencies: Sendable {
        var reminderStore: any ReminderStore
        var calendar: Calendar
        var locale: Locale
        var now: @Sendable () -> Date
        /// Replies a tool built in code, shown to the owner instead of the model's words.
        var replyBoard = ToolReplyBoard()
        /// The running summary of the conversation, and the change waiting for Yes or Cancel.
        var reminderState = ReminderConversationState()

        static func live() -> Dependencies {
            Dependencies(
                reminderStore: EventKitReminderStore(),
                calendar: .autoupdatingCurrent,
                locale: .autoupdatingCurrent,
                now: { Date() }
            )
        }
    }

    static func tools(_ dependencies: Dependencies) -> [any Tool] {
        [
            CreateReminderTool(
                store: dependencies.reminderStore,
                calendar: dependencies.calendar,
                locale: dependencies.locale,
                now: dependencies.now,
                board: dependencies.replyBoard,
                state: dependencies.reminderState
            ),
            ListRemindersTool(
                store: dependencies.reminderStore,
                calendar: dependencies.calendar,
                locale: dependencies.locale,
                now: dependencies.now,
                board: dependencies.replyBoard,
                state: dependencies.reminderState
            ),
            DeleteReminderTool(
                store: dependencies.reminderStore,
                state: dependencies.reminderState,
                calendar: dependencies.calendar,
                locale: dependencies.locale,
                now: dependencies.now,
                board: dependencies.replyBoard
            ),
            MoveReminderTool(
                store: dependencies.reminderStore,
                state: dependencies.reminderState,
                calendar: dependencies.calendar,
                locale: dependencies.locale,
                now: dependencies.now,
                board: dependencies.replyBoard
            ),
        ]
    }

    /// Carries out a delete or move the owner confirmed with Yes.
    static func changes(_ dependencies: Dependencies) -> ReminderChanges {
        ReminderChanges(
            store: dependencies.reminderStore,
            state: dependencies.reminderState,
            calendar: dependencies.calendar,
            locale: dependencies.locale,
            now: dependencies.now
        )
    }
}
