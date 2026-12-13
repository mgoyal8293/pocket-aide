import XCTest
@testable import Aide

/// Date pinning: every date word read backwards from the day the note was said, in whole days.
/// Today is Monday 14 December 2026.
final class NoteDateReaderTests: XCTestCase {
    private let today = NoteDay(year: 2026, month: 12, day: 14)!

    private func day(_ y: Int, _ m: Int, _ d: Int) -> NoteDay { NoteDay(year: y, month: m, day: d)! }

    private func read(_ text: String) -> NoteDateReading {
        NoteDateReader.read(text, today: today)
    }

    private func span(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> NoteSpan? {
        let reading = read(text)
        XCTAssertNotNil(reading.span, "\(text) -> \(reading)", file: file, line: line)
        return reading.span
    }

    func testNoDateWordsMeansNone() {
        XCTAssertEqual(read("bought engine oil for the car"), .none)
        XCTAssertEqual(read("electricity 212 units"), .none, "A quantity is not a day")
        XCTAssertEqual(read("paid 1250 for 5.5 litres"), .none)
    }

    func testTheNthIsTheMostRecentOneThatHasBeen() {
        XCTAssertEqual(span("paid gas bill 1250 on 3rd"), NoteSpan(day: day(2026, 12, 3)))
        XCTAssertEqual(span("paid the rent on the 30th"), NoteSpan(day: day(2026, 11, 30)), "The 30th still to come this month is not it")
        XCTAssertEqual(span("paid the rent on the 14th"), NoteSpan(day: today), "Today's own date is today")
    }

    func testTheThirtyFirstStepsBackPastShortMonthsWithoutClamping() {
        // December's 31st is still to come and November has none: 31 October, never 30 November.
        XCTAssertEqual(span("paid it on the 31st"), NoteSpan(day: day(2026, 10, 31)))
    }

    func testYesterdayAndTheDayBefore() {
        XCTAssertEqual(span("paid the gas bill yesterday"), NoteSpan(day: day(2026, 12, 13)))
        XCTAssertEqual(span("day before yesterday bought oil"), NoteSpan(day: day(2026, 12, 12)))
        XCTAssertEqual(span("bought oil today"), NoteSpan(day: today))
    }

    func testWeekdaysLookBack() {
        XCTAssertEqual(span("paid the gas bill last Tuesday"), NoteSpan(day: day(2026, 12, 8)))
        XCTAssertEqual(span("paid on Friday"), NoteSpan(day: day(2026, 12, 11)))
        XCTAssertEqual(span("paid on Monday"), NoteSpan(day: today), "Today is Monday")
        XCTAssertEqual(span("paid last Monday"), NoteSpan(day: day(2026, 12, 7)), "Last Monday on a Monday is a week ago")
    }

    func testOffsetsBackwards() {
        XCTAssertEqual(span("changed the filter 3 days ago"), NoteSpan(day: day(2026, 12, 11)))
        XCTAssertEqual(span("changed the filter two weeks ago"), NoteSpan(day: day(2026, 11, 30)))
        XCTAssertEqual(span("serviced the car a month ago"), NoteSpan(first: day(2026, 11, 1), last: day(2026, 11, 30)))
    }

    func testLastMonthIsTheWholeOfThePreviousMonth() {
        XCTAssertEqual(span("electricity 212 units last month"), NoteSpan(first: day(2026, 11, 1), last: day(2026, 11, 30)))
        XCTAssertEqual(span("this month water 14 units"), NoteSpan(first: day(2026, 12, 1), last: today), "This month stops at today")
        XCTAssertEqual(span("last year"), NoteSpan.year(2025))
    }

    func testLastWeekIsTheCalendarWeekBefore() {
        // Weeks start on Sunday: this week began Sunday 13 December.
        XCTAssertEqual(span("last week"), NoteSpan(first: day(2026, 12, 6), last: day(2026, 12, 12)))
        XCTAssertEqual(NoteDateReader.read("last week", today: today, firstWeekday: 2).span,
                       NoteSpan(first: day(2026, 12, 7), last: day(2026, 12, 13)), "Weeks starting on Monday")
    }

    func testNamedDaysAndMonths() {
        XCTAssertEqual(span("paid on 3 December"), NoteSpan(day: day(2026, 12, 3)))
        XCTAssertEqual(span("paid Dec 3rd"), NoteSpan(day: day(2026, 12, 3)))
        XCTAssertEqual(span("paid on 20 December"), NoteSpan(day: day(2025, 12, 20)), "A named day still to come this year is last year's")
        XCTAssertEqual(span("paid on 3 December 2025"), NoteSpan(day: day(2025, 12, 3)))
        XCTAssertEqual(span("paid on 2026-12-03"), NoteSpan(day: day(2026, 12, 3)))
        XCTAssertEqual(span("bills in November"), NoteSpan(first: day(2026, 11, 1), last: day(2026, 11, 30)))
        XCTAssertEqual(span("bills in December"), NoteSpan(first: day(2026, 12, 1), last: today))
        XCTAssertEqual(span("bills last March"), NoteSpan(first: day(2026, 3, 1), last: day(2026, 3, 31)))
    }

    func testTwentyNinthFebruaryStepsBackToALeapYear() {
        XCTAssertEqual(span("renewed on 29 February"), NoteSpan(day: day(2024, 2, 29)))
    }

    func testImpossibleAndFutureDatesAreNotUsed() {
        XCTAssertEqual(read("paid on 31 June 2026"), .unusable(phrase: "31 June 2026"), "The words as he wrote them")
        XCTAssertEqual(read("paid on 2027-01-05"), .unusable(phrase: "2027-01-05"))
        XCTAssertEqual(read("pay the gas bill tomorrow"), .unusable(phrase: "tomorrow"))
        XCTAssertEqual(read("next week"), .unusable(phrase: "next week"))
    }

    func testDatesWithCommasAndCapitalsAreReadAndQuotedAsWritten() {
        XCTAssertEqual(read("paid on December 3, 2026"), .span(NoteSpan(day: day(2026, 12, 3)), phrase: "December 3, 2026"))
        XCTAssertEqual(read("paid on 3 December, 2025"), .span(NoteSpan(day: day(2025, 12, 3)), phrase: "3 December, 2025"))
        XCTAssertEqual(read("Paid  Last Tuesday"), .span(NoteSpan(day: day(2026, 12, 8)), phrase: "Last Tuesday"))
        let text = "paid 1250 on December 3, 2026"
        let located = NoteDateReader.locate(text, today: today)
        XCTAssertEqual(located.range.map { String(text[$0]) }, "December 3, 2026")
    }

    func testAPastDateWinsOverAFutureOneInTheSameWords() {
        XCTAssertEqual(span("paid the gas bill yesterday, next one due next month"), NoteSpan(day: day(2026, 12, 13)))
    }

    func testNoteDayRejectsDaysThatDoNotExist() {
        XCTAssertNil(NoteDay(year: 2026, month: 6, day: 31))
        XCTAssertNil(NoteDay(year: 2026, month: 2, day: 29))
        XCTAssertNotNil(NoteDay(year: 2028, month: 2, day: 29))
        XCTAssertNil(NoteDay(year: 2026, month: 13, day: 1))
    }

    func testDayArithmeticCrossesMonthsYearsAndDaylightSaving() {
        XCTAssertEqual(day(2026, 3, 1).adding(days: -1), day(2026, 2, 28))
        XCTAssertEqual(day(2027, 1, 1).adding(days: -1), day(2026, 12, 31))
        XCTAssertEqual(day(2026, 3, 9).adding(days: -1), day(2026, 3, 8), "The day clocks change is still one day")
        XCTAssertEqual(day(2026, 12, 14).days(since: day(2026, 12, 3)), 11)
    }

    func testTheDayASavedMomentFallsOnIsTheLocalDay() {
        // 23:30 on 14 December in Toronto is already 15 December in UTC.
        XCTAssertEqual(NoteDay(TestClock.date(2026, 12, 14, 23, 30), calendar: TestClock.calendar), today)
        XCTAssertEqual(NoteDay(TestClock.date(2026, 12, 14, 0, 30), calendar: TestClock.calendar), today)
    }
}
