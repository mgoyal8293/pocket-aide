import XCTest
@testable import Aide

final class ReminderListReplyTests: XCTestCase {
    private func listing(_ range: ReminderRange, _ items: [ReminderItem], overdue: Int = 0) -> String {
        ReminderListReply.listing(
            range, items: items, earlierOverdue: overdue,
            calendar: TestClock.calendar, locale: TestClock.locale)
    }

    private func timed(_ title: String, _ date: Date, done: Bool = false) -> ReminderItem {
        ReminderItem(title: title, due: DueDate(date: date, hasTime: true), isCompleted: done)
    }

    func testListsEachReminderSortedByDueTimeWithACount() {
        let text = listing(.today, [
            timed("Call the dentist", TestClock.date(2026, 12, 14, 18, 0)),
            ReminderItem(title: "Bins out", due: DueDate(date: TestClock.date(2026, 12, 14), hasTime: false)),
            timed("Take pills", TestClock.date(2026, 12, 14, 8, 0)),
        ])
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 4, text)
        XCTAssertEqual(lines[0], "3 reminders today:")
        XCTAssertEqual(lines[1], "• All day - Bins out")
        XCTAssertTrue(lines[2].hasPrefix("• 8:00"), text)
        XCTAssertTrue(lines[2].hasSuffix(" - Take pills"), text)
        XCTAssertTrue(lines[3].hasPrefix("• 6:00"), text)
        XCTAssertTrue(lines[3].contains("PM"), text)
        XCTAssertTrue(lines[3].hasSuffix(" - Call the dentist"), text)
    }

    func testOneReminderIsSingular() {
        let text = listing(.tomorrow, [timed("Pay rent", TestClock.date(2026, 12, 15, 9, 0))])
        XCTAssertTrue(text.hasPrefix("1 reminder tomorrow:\n"), text)
    }

    func testEmptySuccessfulReadSaysNoneDue() {
        XCTAssertEqual(listing(.today, []), "No reminders due today.")
        XCTAssertEqual(listing(.overdue, []), "No overdue reminders.")
        XCTAssertEqual(listing(.upcoming(days: 7), []), "No reminders due in the next 7 days.")
        XCTAssertEqual(listing(.day(TestClock.date(2026, 12, 18)), []),
                       "No reminders due on Friday, December 18, 2026.")
    }

    func testOverdueCountSaysHowManyAreFromEarlierToday() {
        let text = ReminderListReply.listing(
            .overdue,
            items: [
                timed("Take pills", TestClock.date(2026, 12, 14, 8, 0)),
                timed("Renew licence", TestClock.date(2026, 12, 10, 10, 0)),
            ],
            earlierOverdue: 0, calendar: TestClock.calendar, locale: TestClock.locale, now: TestClock.now)
        XCTAssertTrue(text.hasPrefix("2 overdue reminders (1 from earlier today):\n"), text)
    }

    func testEarlierOverdueIsOneExtraLine() {
        let text = listing(.today, [], overdue: 2)
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2, text)
        XCTAssertTrue(lines[1].hasPrefix("Plus 2 overdue"), text)
    }

    func testRangesOverSeveralDaysShowTheDay() {
        let text = listing(.upcoming(days: 7), [
            timed("Pay the hydro bill", TestClock.date(2026, 12, 18, 18, 0)),
            ReminderItem(title: "Bins out", due: DueDate(date: TestClock.date(2026, 12, 16), hasTime: false)),
        ])
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "2 reminders in the next 7 days:")
        XCTAssertEqual(lines[1], "• Wed, Dec 16 - Bins out")
        XCTAssertTrue(lines[2].hasPrefix("• Fri, Dec 18, 6:00"), text)
    }

    func testUndatedSortLastAndCompletedAreMarked() {
        let text = listing(.all, [
            ReminderItem(title: "Someday", due: nil),
            timed("Done already", TestClock.date(2026, 12, 13, 9, 0), done: true),
        ])
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "2 reminders in all your lists:")
        XCTAssertTrue(lines[1].hasSuffix(" - Done already (done)"), text)
        XCTAssertEqual(lines[2], "• No date - Someday")
    }

    func testDeniedAccessSaysItCouldNotReadAndHowToAllowIt() {
        let text = ReminderListReply.accessProblem(.denied)
        XCTAssertTrue(text.contains("couldn't read your reminders"), text)
        XCTAssertTrue(text.contains("Settings > Privacy & Security > Reminders > Friday"), text)
        XCTAssertTrue(text.contains("Full Access"), text)
        XCTAssertFalse(text.contains("No reminders"), text)
    }

    func testRestrictedAccessSaysItCouldNotRead() {
        let text = ReminderListReply.accessProblem(.restricted)
        XCTAssertTrue(text.contains("couldn't read your reminders"), text)
        XCTAssertTrue(text.contains("restricted"), text)
        XCTAssertFalse(text.contains("No reminders"), text)
    }

    func testFailedReadSaysItCouldNotRead() {
        let text = ReminderListReply.readFailure(ReminderStoreError.readFailed)
        XCTAssertTrue(text.contains("couldn't read your reminders"), text)
        XCTAssertTrue(text.contains("Settings > Privacy & Security > Reminders > Friday"), text)
        XCTAssertFalse(text.contains("No reminders"), text)
    }
}
