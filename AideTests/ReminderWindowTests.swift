import XCTest
@testable import Aide

final class ReminderWindowTests: XCTestCase {
    private func window(_ range: ReminderRange, includeCompleted: Bool = false, now: Date = TestClock.now) -> ReminderWindow {
        ReminderWindow(range, includeCompleted: includeCompleted, now: now, calendar: TestClock.calendar)
    }

    private func timed(_ title: String, _ date: Date, done: Bool = false) -> ReminderItem {
        ReminderItem(title: title, due: DueDate(date: date, hasTime: true), isCompleted: done)
    }

    private func allDay(_ title: String, _ date: Date) -> ReminderItem {
        ReminderItem(title: title, due: DueDate(date: date, hasTime: false))
    }

    func testTodayRunsFromMidnightToMidnightInThePhonesTimeZone() {
        let today = window(.today)
        XCTAssertEqual(today.start, TestClock.date(2026, 12, 14))
        XCTAssertEqual(today.end, TestClock.date(2026, 12, 15))
        XCTAssertEqual(today.query, ReminderQuery(
            start: TestClock.date(2026, 12, 14), end: TestClock.date(2026, 12, 15)))
    }

    func testTodayIncludesAReminderAlreadyPastDueEarlierToday() {
        // Now is 09:05; a reminder due at 08:00 today is still one of today's.
        XCTAssertTrue(window(.today).contains(timed("Take pills", TestClock.date(2026, 12, 14, 8, 0))))
    }

    func testTodayMidnightEdges() {
        let today = window(.today)
        XCTAssertTrue(today.contains(timed("at midnight", TestClock.date(2026, 12, 14, 0, 0))))
        XCTAssertTrue(today.contains(timed("last minute", TestClock.date(2026, 12, 14, 23, 59))))
        XCTAssertFalse(today.contains(timed("next midnight", TestClock.date(2026, 12, 15, 0, 0))))
        XCTAssertFalse(today.contains(timed("yesterday late", TestClock.date(2026, 12, 13, 23, 59))))
    }

    func testDateOnlyRemindersFallOnTheirOwnDay() {
        XCTAssertTrue(window(.today).contains(allDay("bins", TestClock.date(2026, 12, 14))))
        XCTAssertFalse(window(.today).contains(allDay("bins", TestClock.date(2026, 12, 15))))
        XCTAssertTrue(window(.tomorrow).contains(allDay("bins", TestClock.date(2026, 12, 15))))
    }

    func testTomorrowStartsAtTheNextMidnight() {
        let tomorrow = window(.tomorrow)
        XCTAssertEqual(tomorrow.start, TestClock.date(2026, 12, 15))
        XCTAssertEqual(tomorrow.end, TestClock.date(2026, 12, 16))
        XCTAssertTrue(tomorrow.contains(timed("next midnight", TestClock.date(2026, 12, 15, 0, 0))))
        XCTAssertFalse(tomorrow.contains(timed("day after", TestClock.date(2026, 12, 16, 0, 0))))
    }

    func testTodayLateAtNightStillMeansTheSameDay() {
        let lateNight = window(.today, now: TestClock.date(2026, 12, 14, 23, 59))
        XCTAssertEqual(lateNight.start, TestClock.date(2026, 12, 14))
        XCTAssertEqual(lateNight.end, TestClock.date(2026, 12, 15))
    }

    func testADayThatEndsDaylightSavingIsStillMidnightToMidnight() {
        // Clocks go back on Sunday 1 November 2026 in Toronto, so that day has 25 hours.
        let day = window(.today, now: TestClock.date(2026, 11, 1, 12, 0))
        XCTAssertEqual(day.start, TestClock.date(2026, 11, 1))
        XCTAssertEqual(day.end, TestClock.date(2026, 11, 2))
        XCTAssertEqual(day.end!.timeIntervalSince(day.start!), 25 * 3600)
    }

    func testAGivenDay() {
        let friday = window(.day(TestClock.date(2026, 12, 18, 15, 30)))
        XCTAssertEqual(friday.start, TestClock.date(2026, 12, 18))
        XCTAssertEqual(friday.end, TestClock.date(2026, 12, 19))
    }

    func testUpcomingDefaultsToSevenDaysCountingToday() {
        let week = window(.upcoming(days: ReminderRange.defaultUpcomingDays))
        XCTAssertEqual(week.start, TestClock.date(2026, 12, 14))
        XCTAssertEqual(week.end, TestClock.date(2026, 12, 21))
        XCTAssertTrue(week.contains(timed("Sunday night", TestClock.date(2026, 12, 20, 23, 59))))
        XCTAssertFalse(week.contains(timed("next Monday", TestClock.date(2026, 12, 21, 0, 0))))
    }

    func testUpcomingNeverShorterThanOneDay() {
        let none = window(.upcoming(days: 0))
        XCTAssertEqual(none.end, TestClock.date(2026, 12, 15))
    }

    func testOverdueMeansPastItsTimeOrPastItsDay() {
        let overdue = window(.overdue)
        XCTAssertNil(overdue.start)
        XCTAssertEqual(overdue.end, TestClock.now)
        XCTAssertTrue(overdue.contains(timed("08:00 today", TestClock.date(2026, 12, 14, 8, 0))))
        XCTAssertFalse(overdue.contains(timed("10:00 today", TestClock.date(2026, 12, 14, 10, 0))))
        XCTAssertFalse(overdue.contains(allDay("today, no time", TestClock.date(2026, 12, 14))))
        XCTAssertTrue(overdue.contains(allDay("yesterday", TestClock.date(2026, 12, 13))))
        XCTAssertFalse(overdue.contains(ReminderItem(title: "no date", due: nil)))
    }

    func testOnlyAllIncludesUndatedReminders() {
        let undated = ReminderItem(title: "someday", due: nil)
        XCTAssertTrue(window(.all).contains(undated))
        XCTAssertTrue(window(.all).query.includeUndated)
        XCTAssertNil(window(.all).query.start)
        XCTAssertNil(window(.all).query.end)
        XCTAssertFalse(window(.today).contains(undated))
        XCTAssertFalse(window(.upcoming(days: 7)).contains(undated))
    }

    func testCompletedRemindersOnlyWhenAsked() {
        let done = timed("done", TestClock.date(2026, 12, 14, 10, 0), done: true)
        XCTAssertFalse(window(.today).contains(done))
        XCTAssertTrue(window(.today, includeCompleted: true).contains(done))
        XCTAssertTrue(window(.today, includeCompleted: true).query.includeCompleted)
    }

    func testEarlierOverdueCountsOnlyDaysBeforeToday() {
        let today = window(.today)
        XCTAssertEqual(today.earlierOverdueQuery, ReminderQuery(start: nil, end: TestClock.date(2026, 12, 14)))
        let items = [
            timed("earlier today", TestClock.date(2026, 12, 14, 8, 0)),
            timed("yesterday", TestClock.date(2026, 12, 13, 18, 0)),
            allDay("last week", TestClock.date(2026, 12, 7)),
            timed("done last week", TestClock.date(2026, 12, 7, 9, 0), done: true),
            ReminderItem(title: "no date", due: nil),
        ]
        XCTAssertEqual(today.earlierOverdue(in: items).map(\.title), ["yesterday", "last week"])
    }
}
