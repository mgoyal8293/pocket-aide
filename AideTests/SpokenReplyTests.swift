import XCTest
@testable import Aide

final class SpokenReplyTests: XCTestCase {
    func testShortReplyIsSpokenInFull() {
        XCTAssertEqual(SpokenReply.line(for: "Done. I'll remind you to pay the hydro bill on Friday at 6:00 PM."),
                       "Done. I'll remind you to pay the hydro bill on Friday at 6:00 PM.")
        XCTAssertEqual(SpokenReply.line(for: "Cancelled. Nothing was changed."), "Cancelled. Nothing was changed.")
    }

    func testListSpeaksOnlyItsCount() {
        let list = ReminderListReply.listing(
            .today,
            items: [
                ReminderItem(id: "1", title: "Call mom", due: DueDate(date: TestClock.date(2026, 12, 14, 10), hasTime: true), isCompleted: false),
                ReminderItem(id: "2", title: "Pay hydro", due: DueDate(date: TestClock.date(2026, 12, 14, 18), hasTime: true), isCompleted: false),
                ReminderItem(id: "3", title: "Gym", due: DueDate(date: TestClock.date(2026, 12, 14, 19), hasTime: true), isCompleted: false),
            ],
            earlierOverdue: 1, calendar: TestClock.calendar, locale: TestClock.locale)
        XCTAssertEqual(SpokenReply.line(for: list), "You have 3 reminders today.")
    }

    func testListAfterAnAsideStillSpeaksOnlyTheCount() {
        let reply = "Created \"Gym\" for today at 7:00 PM.\n\n2 reminders today:\n• 10:00 AM - Call mom\n• 7:00 PM - Gym"
        XCTAssertEqual(SpokenReply.line(for: reply), "You have 2 reminders today.")
    }

    func testOverdueCountDropsTheBracket() {
        let reply = "3 overdue reminders (1 from earlier today):\n• Dec 12 - A\n• Dec 13 - B\n• 8:00 AM - C"
        XCTAssertEqual(SpokenReply.line(for: reply), "You have 3 overdue reminders.")
    }

    func testQuestionBackIsSpokenWithoutTheBullet() {
        let reply = "Delete this reminder?\n• Call mom\nDue: Monday, December 14, 2026 at 10:00 AM"
        // The year is never read aloud; the screen keeps it.
        XCTAssertEqual(SpokenReply.line(for: reply), "Delete this reminder? Call mom. Due: Monday, December 14 at 10:00 AM.")
    }

    func testEmptyReplySpeaksNothing() {
        XCTAssertNil(SpokenReply.line(for: ""))
        XCTAssertNil(SpokenReply.line(for: "  \n "))
    }

    func testLongReplyIsShownOnly() {
        XCTAssertNil(SpokenReply.line(for: String(repeating: "word ", count: 120)))
    }

    // MARK: The on/off setting

    @MainActor
    func testSpokenRepliesAreOnByDefaultAndRemembered() {
        let suite = "SpokenReplyTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(Preferences(defaults: defaults).speaksReplies)

        Preferences(defaults: defaults).setSpeaksReplies(false)
        XCTAssertFalse(Preferences(defaults: defaults).speaksReplies)

        Preferences(defaults: defaults).setSpeaksReplies(true)
        XCTAssertTrue(Preferences(defaults: defaults).speaksReplies)
    }
}
