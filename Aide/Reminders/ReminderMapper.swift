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

    /// Reads a reminder's due date components back as a `DueDate` in the phone's calendar.
    /// A due date with a time keeps the time zone it was saved with; a date-only one is the start
    /// of that day on the phone.
    static func dueDate(from components: DateComponents?, calendar: Calendar) -> DueDate? {
        guard let components,
              let year = components.year, let month = components.month, let day = components.day
        else { return nil }

        let hasTime = components.hour != nil
        var reading = calendar
        if hasTime, let zone = components.timeZone {
            reading.timeZone = zone
        }
        let parts = DateComponents(
            year: year, month: month, day: day,
            hour: hasTime ? components.hour : nil,
            minute: hasTime ? (components.minute ?? 0) : nil
        )
        guard let date = reading.date(from: parts) else { return nil }
        return DueDate(date: hasTime ? date : calendar.startOfDay(for: date), hasTime: hasTime)
    }

    /// Gives an existing reminder a new due date. Alerts at a set moment are replaced by one at
    /// the new time; a date-only due date gets none, as when it is created.
    static func reschedule(_ reminder: EKReminder, to due: DueDate, calendar: Calendar) {
        let fields = fields(for: ReminderDraft(title: reminder.title ?? "", due: due), calendar: calendar)
        reminder.dueDateComponents = fields.dueDateComponents
        for alarm in reminder.alarms ?? [] where alarm.absoluteDate != nil {
            reminder.removeAlarm(alarm)
        }
        if let alarmDate = fields.alarmDate {
            reminder.addAlarm(EKAlarm(absoluteDate: alarmDate))
        }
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
