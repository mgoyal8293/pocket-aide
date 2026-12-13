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
                now: dependencies.now
            ),
        ]
    }
}
