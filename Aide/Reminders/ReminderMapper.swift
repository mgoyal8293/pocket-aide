import EventKit
import Foundation

/// The fields an EventKit reminder gets from a draft.
struct ReminderFields: Equatable {
    var title: String
    var notes: String?
    var dueDateComponents: DateComponents?
    /// When the notification fires. Only a reminder with a time gets one.
    var alarmDate: Date?
}

/// Maps a `ReminderDraft` to EventKit's reminder fields.
enum ReminderMapper {
    static func fields(for draft: ReminderDraft, calendar: Calendar) -> ReminderFields {
        var fields = ReminderFields(title: draft.title, notes: draft.notes)
        guard let due = draft.due else { return fields }

        let units: Set<Calendar.Component> = due.hasTime
            ? [.year, .month, .day, .hour, .minute]
            : [.year, .month, .day]
        var components = calendar.dateComponents(units, from: due.date)
        components.calendar = calendar
        components.timeZone = due.hasTime ? calendar.timeZone : nil
        fields.dueDateComponents = components
        fields.alarmDate = due.hasTime ? due.date : nil
        return fields
    }

    static func apply(_ draft: ReminderDraft, to reminder: EKReminder, calendar: Calendar) {
        let fields = fields(for: draft, calendar: calendar)
        reminder.title = fields.title
        reminder.notes = fields.notes
        reminder.dueDateComponents = fields.dueDateComponents
        if let alarmDate = fields.alarmDate {
            reminder.addAlarm(EKAlarm(absoluteDate: alarmDate))
        }
    }
}
