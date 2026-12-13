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
        /// The owner's medicines, kept on the phone.
        var medicineStore: any MedicineStore = InMemoryMedicineStore()
        /// Local notifications for medicines about to run out.
        var medicineNotifier: any MedicineNotifier = SilentMedicineNotifier()
        /// The medicine last talked about, the question waiting for an answer, the removal
        /// waiting for Yes.
        var medicineState = MedicineConversationState()

        static func live() -> Dependencies {
            Dependencies(
                reminderStore: EventKitReminderStore(),
                calendar: .autoupdatingCurrent,
                locale: .autoupdatingCurrent,
                now: { Date() },
                medicineStore: FileMedicineStore(),
                medicineNotifier: LocalMedicineNotifier()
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
            ShowMedicinesTool(desk: medicines(dependencies), board: dependencies.replyBoard),
            RefillMedicineTool(desk: medicines(dependencies), board: dependencies.replyBoard),
            UpdateMedicineQuantityTool(desk: medicines(dependencies), board: dependencies.replyBoard),
            ChangeMedicineDosageTool(desk: medicines(dependencies), board: dependencies.replyBoard),
            AddMedicineTool(desk: medicines(dependencies), board: dependencies.replyBoard),
            RemoveMedicineTool(desk: medicines(dependencies), board: dependencies.replyBoard),
        ]
    }

    /// The medicine planner, over the phone's store and notifications.
    static func medicines(_ dependencies: Dependencies) -> MedicineDesk {
        MedicineDesk(
            store: dependencies.medicineStore,
            notifier: dependencies.medicineNotifier,
            state: dependencies.medicineState,
            calendar: dependencies.calendar,
            locale: dependencies.locale,
            now: dependencies.now
        )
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
