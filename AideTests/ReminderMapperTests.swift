import EventKit
import XCTest
@testable import Aide

final class ReminderMapperTests: XCTestCase {
    func testTimedDraftMapsToDueComponentsAndAlarm() {
        let due = DueDate(date: TestClock.date(2026, 12, 18, 18, 0), hasTime: true)
        let draft = ReminderDraft(title: "Pay the hydro bill", due: due, notes: "Account 42")
        let fields = ReminderMapper.fields(for: draft, calendar: TestClock.calendar)

        XCTAssertEqual(fields.title, "Pay the hydro bill")
        XCTAssertEqual(fields.notes, "Account 42")
        XCTAssertEqual(fields.alarmDate, due.date)
        let components = try? XCTUnwrap(fields.dueDateComponents)
        XCTAssertEqual(components?.year, 2026)
        XCTAssertEqual(components?.month, 12)
        XCTAssertEqual(components?.day, 18)
        XCTAssertEqual(components?.hour, 18)
        XCTAssertEqual(components?.minute, 0)
        XCTAssertEqual(components?.timeZone, TestClock.toronto)
    }

    func testDateOnlyDraftHasNoTimeAndNoAlarm() {
        let due = DueDate(date: TestClock.date(2026, 12, 18), hasTime: false)
        let fields = ReminderMapper.fields(
            for: ReminderDraft(title: "Bins out", due: due), calendar: TestClock.calendar)

        XCTAssertNil(fields.alarmDate)
        XCTAssertEqual(fields.dueDateComponents?.day, 18)
        XCTAssertNil(fields.dueDateComponents?.hour)
        XCTAssertNil(fields.dueDateComponents?.minute)
    }

    func testDraftWithoutDueDateHasNoDueComponents() {
        let fields = ReminderMapper.fields(
            for: ReminderDraft(title: "Buy milk"), calendar: TestClock.calendar)
        XCTAssertNil(fields.dueDateComponents)
        XCTAssertNil(fields.alarmDate)
        XCTAssertNil(fields.notes)
    }

    func testDueComponentsReadBackAsTheSameDueDate() {
        let timed = DueDate(date: TestClock.date(2026, 12, 18, 18, 0), hasTime: true)
        let timedFields = ReminderMapper.fields(for: ReminderDraft(title: "a", due: timed), calendar: TestClock.calendar)
        XCTAssertEqual(ReminderMapper.dueDate(from: timedFields.dueDateComponents, calendar: TestClock.calendar), timed)

        let allDay = DueDate(date: TestClock.date(2026, 12, 18), hasTime: false)
        let allDayFields = ReminderMapper.fields(for: ReminderDraft(title: "b", due: allDay), calendar: TestClock.calendar)
        XCTAssertEqual(ReminderMapper.dueDate(from: allDayFields.dueDateComponents, calendar: TestClock.calendar), allDay)
    }

    func testDueComponentsInAnotherTimeZoneKeepTheirMoment() {
        // 23:00 UTC is 18:00 in Toronto in December.
        let components = DateComponents(
            timeZone: TimeZone(identifier: "UTC"), year: 2026, month: 12, day: 18, hour: 23, minute: 0)
        XCTAssertEqual(
            ReminderMapper.dueDate(from: components, calendar: TestClock.calendar),
            DueDate(date: TestClock.date(2026, 12, 18, 18, 0), hasTime: true))
    }

    func testNoDueComponentsMeansNoDueDate() {
        XCTAssertNil(ReminderMapper.dueDate(from: nil, calendar: TestClock.calendar))
        XCTAssertNil(ReminderMapper.dueDate(from: DateComponents(hour: 9), calendar: TestClock.calendar))
    }

    func testApplyWritesFieldsOntoAnEventKitReminder() {
        let store = EKEventStore()
        let reminder = EKReminder(eventStore: store)
        let due = DueDate(date: TestClock.date(2026, 12, 18, 18, 0), hasTime: true)
        ReminderMapper.apply(
            ReminderDraft(title: "Pay the hydro bill", due: due, notes: "Online"),
            to: reminder,
            calendar: TestClock.calendar)

        XCTAssertEqual(reminder.title, "Pay the hydro bill")
        XCTAssertEqual(reminder.notes, "Online")
        XCTAssertEqual(reminder.dueDateComponents?.hour, 18)
        XCTAssertEqual(reminder.alarms?.count, 1)
        XCTAssertEqual(reminder.alarms?.first?.absoluteDate, due.date)
    }
}
