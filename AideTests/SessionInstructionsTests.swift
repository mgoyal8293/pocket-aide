import XCTest
@testable import Aide

final class SessionInstructionsTests: XCTestCase {
    func testInstructionsCarryDateTimeAndTimeZone() {
        let text = SessionInstructions.text(
            now: TestClock.now, timeZone: TestClock.toronto, locale: TestClock.locale)

        XCTAssertTrue(text.contains("Monday, December 14, 2026"), text)
        XCTAssertTrue(text.contains("2026-12-14T09:05"), text)
        XCTAssertTrue(text.contains("America/Toronto"), text)
        XCTAssertTrue(text.contains("UTC-05:00"), text)
        XCTAssertTrue(text.contains("createReminder"), text)
    }

    func testInstructionsSayOnlyReportWhatAToolReturnedAndOtherwiseCantDoThatYet() {
        let text = SessionInstructions.text(
            now: TestClock.now, timeZone: TestClock.toronto, locale: TestClock.locale)
        XCTAssertTrue(text.contains("Only report what a tool returned."), text)
        XCTAssertTrue(text.contains("If no tool covers what the owner asks for, say \"I can't do that yet\""), text)
        XCTAssertTrue(text.contains("name what you can do: create a reminder; list your reminders"), text)
    }

    func testInstructionsSendReminderRequestsToTheirTools() {
        let text = SessionInstructions.text(
            now: TestClock.now, timeZone: TestClock.toronto, locale: TestClock.locale)
        XCTAssertTrue(text.contains("call the listReminders tool"), text)
        XCTAssertTrue(text.contains("call the deleteReminder tool"), text)
        XCTAssertTrue(text.contains("call the moveReminder tool"), text)
        XCTAssertTrue(text.contains("Nothing is deleted or moved until the owner taps the Yes button"), text)
    }

    func testEachPromptCarriesTheMomentItWasSent() {
        // A message sent 14 minutes after the session started carries its own time, so
        // "in 2 hours" is worked out from 09:19, not from when the session began.
        let sent = TestClock.date(2026, 12, 14, 9, 19)
        let prompt = SessionInstructions.prompt(
            "remind me in 2 hours to call mom",
            sentAt: sent, timeZone: TestClock.toronto, locale: TestClock.locale)

        let lines = prompt.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2, prompt)
        XCTAssertTrue(lines[0].hasPrefix("[Sent: Monday, December 14, 2026"), prompt)
        XCTAssertTrue(lines[0].contains("2026-12-14T09:19 America/Toronto UTC-05:00]"), prompt)
        XCTAssertEqual(lines[1], "remind me in 2 hours to call mom")
    }

    func testInstructionsPointTheModelAtEachMessagesSentTime() {
        let text = SessionInstructions.text(
            now: TestClock.now, timeZone: TestClock.toronto, locale: TestClock.locale)
        XCTAssertTrue(text.contains("[Sent: ...]"), text)
    }

    func testOffsetFollowsDaylightSaving() {
        XCTAssertEqual(SessionInstructions.utcOffset(TestClock.date(2026, 7, 1, 12), timeZone: TestClock.toronto), "-04:00")
        XCTAssertEqual(SessionInstructions.utcOffset(TestClock.now, timeZone: TimeZone(identifier: "Asia/Kolkata")!), "+05:30")
    }
}
