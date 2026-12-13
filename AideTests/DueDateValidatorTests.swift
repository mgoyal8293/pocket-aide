import XCTest
@testable import Aide

final class DueDateValidatorTests: XCTestCase {
    private let validator = DueDateValidator(calendar: TestClock.calendar)

    func testFutureDateAndTimeIsValidInThePhonesTimeZone() {
        let check = validator.check("2026-12-18T18:00", now: TestClock.now)
        XCTAssertEqual(check, .valid(DueDate(date: TestClock.date(2026, 12, 18, 18, 0), hasTime: true)))
    }

    func testSecondsAndSpaceSeparatorAreAccepted() {
        XCTAssertEqual(validator.parse("2026-12-18T18:00:00")?.date, TestClock.date(2026, 12, 18, 18, 0))
        XCTAssertEqual(validator.parse("2026-12-18 18:00")?.date, TestClock.date(2026, 12, 18, 18, 0))
    }

    func testDateWithoutTimeIsAllDay() {
        let check = validator.check("2026-12-18", now: TestClock.now)
        XCTAssertEqual(check, .valid(DueDate(date: TestClock.date(2026, 12, 18), hasTime: false)))
    }

    func testTodayWithoutTimeIsStillValid() {
        let check = validator.check("2026-12-14", now: TestClock.now)
        XCTAssertEqual(check, .valid(DueDate(date: TestClock.date(2026, 12, 14), hasTime: false)))
    }

    func testEarlierTodayIsInThePast() {
        let check = validator.check("2026-12-14T08:00", now: TestClock.now)
        XCTAssertEqual(check, .inPast(DueDate(date: TestClock.date(2026, 12, 14, 8, 0), hasTime: true)))
    }

    func testYesterdayIsInThePast() {
        let check = validator.check("2026-12-13", now: TestClock.now)
        XCTAssertEqual(check, .inPast(DueDate(date: TestClock.date(2026, 12, 13), hasTime: false)))
    }

    func testExplicitOffsetIsTakenAsGiven() {
        // 23:00 UTC is 18:00 in Toronto in December.
        let due = validator.parse("2026-12-18T23:00:00Z")
        XCTAssertEqual(due, DueDate(date: TestClock.date(2026, 12, 18, 18, 0), hasTime: true))
    }

    func testUnreadableTextIsRejected() {
        XCTAssertEqual(validator.check("next Friday", now: TestClock.now), .unreadable)
        XCTAssertEqual(validator.check("", now: TestClock.now), .unreadable)
        XCTAssertEqual(validator.check("2026-13-40", now: TestClock.now), .unreadable)
    }

    func testSpelledOutDateNamesDayDateAndTime() {
        let due = DueDate(date: TestClock.date(2026, 12, 18, 18, 0), hasTime: true)
        let text = DueDateFormat.spelledOut(due, calendar: TestClock.calendar, locale: TestClock.locale)
        XCTAssertTrue(text.contains("Friday, December 18, 2026"), text)
        XCTAssertTrue(text.contains("6:00"), text)
        XCTAssertTrue(text.contains("PM"), text)
    }

    func testSpelledOutDateWithoutTimeHasNoTime() {
        let due = DueDate(date: TestClock.date(2026, 12, 18), hasTime: false)
        let text = DueDateFormat.spelledOut(due, calendar: TestClock.calendar, locale: TestClock.locale)
        XCTAssertEqual(text, "Friday, December 18, 2026")
    }
}
