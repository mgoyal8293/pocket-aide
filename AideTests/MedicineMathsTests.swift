import XCTest
@testable import Aide

/// The planner's arithmetic, copied from Aegis, and the three defects Aegis's copy has that this
/// one must not. Now is Monday 14 December 2026, 09:05 in Toronto.
final class MedicineMathsTests: XCTestCase {
    private let calendar = TestClock.calendar

    private func medicine(_ quantity: Double, _ doses: DoseSlots, setOn: Date = TestClock.now) -> Medicine {
        MedicineFixture.medicine("Metformin", quantity, doses, setOn: setOn)
    }

    private func outlookOf(_ medicine: Medicine, now: Date = TestClock.now) -> MedicineMaths.Outlook {
        MedicineMaths.outlook(medicine, now: now, calendar: calendar)
    }

    // MARK: Daily dose, days elapsed, what is left

    func testTheDailyDoseIsTheFourSlotsAddedIncludingFractions() {
        let doses = DoseSlots(morning: 1, afternoon: 0.5, lunch: 0.25, dinner: 1)
        XCTAssertEqual(MedicineMaths.dailyDose(doses), 2.75)
        XCTAssertEqual(MedicineMaths.dailyDose(.none), 0)
    }

    func testDaysElapsedAreWholeDaysRoundedDownAndNeverNegative() {
        XCTAssertEqual(MedicineMaths.daysElapsed(since: TestClock.date(2026, 12, 10, 18), now: TestClock.now, calendar: calendar), 4)
        XCTAssertEqual(MedicineMaths.daysElapsed(since: TestClock.date(2026, 12, 14), now: TestClock.date(2026, 12, 14, 23, 59), calendar: calendar), 0,
                       "A day counts only once it is over")
        XCTAssertEqual(MedicineMaths.daysElapsed(since: TestClock.date(2026, 12, 20), now: TestClock.now, calendar: calendar), 0,
                       "A set date in the future reads as freshly set")
    }

    func testWhatIsLeftIsQuantityLessElapsedDaysTimesTheDailyDose() {
        let outlook = outlookOf(medicine(30, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 10)))
        XCTAssertEqual(outlook.daysElapsed, 4)
        XCTAssertEqual(outlook.remaining, 22)
        XCTAssertEqual(outlook.daysRemaining, 11)
    }

    func testWhatIsLeftIsNeverBelowZero() {
        let outlook = outlookOf(medicine(5, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 1)))
        XCTAssertEqual(outlook.remaining, 0)
        XCTAssertEqual(outlook.daysRemaining, 0)
    }

    func testDaysRemainingIsAFractionNotRounded() throws {
        let outlook = outlookOf(medicine(10, DoseSlots(morning: 1, lunch: 1, dinner: 1)))
        XCTAssertEqual(try XCTUnwrap(outlook.daysRemaining), 10.0 / 3.0, accuracy: 1e-9)
        let half = outlookOf(medicine(7, DoseSlots(morning: 0.5)))
        XCTAssertEqual(half.daysRemaining, 14)
    }

    // MARK: Run-out date

    func testTheRunOutDateCanFallPartWayThroughADay() {
        // 15 tablets at 2 a day from the start of 14 December: 7.5 days.
        let runOut = MedicineMaths.runOut(medicine(15, MedicineFixture.twiceADay), calendar: calendar)
        XCTAssertEqual(runOut, TestClock.date(2026, 12, 21, 12))
    }

    // MARK: The refill notice, ten days before

    func testTheRefillLeadIsTenDays() {
        XCTAssertEqual(MedicineMaths.refillLeadDays, 10)
    }

    func testTheNoticeIsTenDaysBeforeRunOutAt9am() {
        // 40 at 2 a day runs out at the start of 3 January; ten days before is 24 December.
        XCTAssertEqual(MedicineMaths.refillNotice(medicine(40, MedicineFixture.twiceADay), now: TestClock.now, calendar: calendar),
                       TestClock.date(2026, 12, 24, 9))
        // 45 runs out at noon on 5 January; the notice is 9am on 26 December.
        XCTAssertEqual(MedicineMaths.refillNotice(medicine(45, MedicineFixture.twiceADay), now: TestClock.now, calendar: calendar),
                       TestClock.date(2026, 12, 26, 9))
    }

    func testNoNoticeWithNoStockOrNoDose() {
        XCTAssertNil(MedicineMaths.refillNotice(medicine(0, MedicineFixture.twiceADay), now: TestClock.now, calendar: calendar))
        XCTAssertNil(MedicineMaths.refillNotice(medicine(30, .none), now: TestClock.now, calendar: calendar))
    }

    func testTheLeadIsReachedOnTheDayOfTheNotice() {
        // 20 at 2 a day runs out on 24 December: the lead is reached today, 14 December.
        XCTAssertTrue(MedicineMaths.isDueForRefill(medicine(20, MedicineFixture.twiceADay), now: TestClock.now, calendar: calendar))
        // 22 runs out on 25 December: not yet.
        XCTAssertFalse(MedicineMaths.isDueForRefill(medicine(22, MedicineFixture.twiceADay), now: TestClock.now, calendar: calendar))
        XCTAssertFalse(MedicineMaths.isDueForRefill(medicine(5, .none), now: TestClock.now, calendar: calendar))
    }

    // MARK: Aegis defect 1 - "never in the past" was in the past after 9am

    func testANoticeScheduledAfter9amIsNeverInThePast() throws {
        // Saved at 3pm, run-out already passed: Aegis moved the clamped time back to 9am today.
        let threePM = TestClock.date(2026, 12, 14, 15)
        let ranOut = medicine(10, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 1))
        let notice = try XCTUnwrap(MedicineMaths.refillNotice(ranOut, now: threePM, calendar: calendar))
        XCTAssertGreaterThan(notice, threePM)
        XCTAssertNotEqual(notice, TestClock.date(2026, 12, 14, 9), "Aegis's answer, six hours in the past")
        XCTAssertEqual(notice, threePM.addingTimeInterval(60))
    }

    // MARK: Aegis defect 2 - the one-minute margin was dead code

    func testTheOneMinuteMarginHolds() throws {
        // Lead day is today; it is 08:59:30, so 9:00 is only 30 seconds away.
        let now = TestClock.date(2026, 12, 14, 8, 59).addingTimeInterval(30)
        let dueToday = medicine(20, MedicineFixture.twiceADay)
        let notice = try XCTUnwrap(MedicineMaths.refillNotice(dueToday, now: now, calendar: calendar))
        XCTAssertEqual(notice, now.addingTimeInterval(60))
        XCTAssertGreaterThanOrEqual(notice.timeIntervalSince(now), MedicineMaths.minimumNoticeDelay)

        // An hour earlier, 9:00 is far enough away and is kept.
        let early = TestClock.date(2026, 12, 14, 8)
        XCTAssertEqual(MedicineMaths.refillNotice(dueToday, now: early, calendar: calendar), TestClock.date(2026, 12, 14, 9))
    }

    func testEveryNoticeIsAtLeastAMinuteAwayAcrossTheDay() throws {
        let ranOut = medicine(10, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 1))
        for minutes in stride(from: 0, to: 24 * 60, by: 7) {
            let now = TestClock.date(2026, 12, 14).addingTimeInterval(TimeInterval(minutes * 60))
            let notice = try XCTUnwrap(MedicineMaths.refillNotice(ranOut, now: now, calendar: calendar))
            XCTAssertGreaterThanOrEqual(notice.timeIntervalSince(now), 60, "at minute \(minutes)")
        }
    }

    // MARK: Aegis defect 3 - no dose gave infinity, which JSON cannot hold

    func testWithNoDoseThereIsNoDaysRemainingNumberAndItStillEncodes() throws {
        let stopped = medicine(30, .none, setOn: TestClock.date(2026, 11, 1))
        let outlook = outlookOf(stopped)
        XCTAssertNil(outlook.daysRemaining)
        XCTAssertNil(outlook.runOut)
        XCTAssertEqual(outlook.remaining, 30, "With no dose the stock does not run down")
        let data = try JSONEncoder().encode(outlook)
        XCTAssertEqual(try JSONDecoder().decode(MedicineMaths.Outlook.self, from: data), outlook)
        XCTAssertEqual(MedicineReply.daysLeft(outlook), "no dose set")
    }

    // MARK: Refill adds, update replaces, change dosage leaves the stock

    func testRefillAddsToWhatIsLeftAsAtToday() {
        let start = medicine(30, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 10))
        let refilled = MedicineMaths.refilled(start, adding: 30, now: TestClock.now, calendar: calendar)
        XCTAssertEqual(refilled.quantity, 52, "22 left + 30 added")
        XCTAssertEqual(refilled.quantitySetOn, TestClock.date(2026, 12, 14))
        XCTAssertEqual(outlookOf(refilled).remaining, 52)
        XCTAssertEqual(outlookOf(refilled, now: TestClock.date(2026, 12, 15, 9)).remaining, 50, "Runs down from today")
    }

    func testUpdateQuantityReplacesTheStock() {
        let start = medicine(30, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 10))
        let updated = MedicineMaths.updated(start, total: 30, now: TestClock.now, calendar: calendar)
        XCTAssertEqual(updated.quantity, 30, "The stated total, not 22 + 30")
        XCTAssertEqual(updated.quantitySetOn, TestClock.date(2026, 12, 14))
        XCTAssertEqual(outlookOf(updated).remaining, 30)
    }

    func testChangeDosageLeavesTheStockAlone() {
        let start = medicine(30, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 10))
        let before = outlookOf(start).remaining
        let redosed = MedicineMaths.redosed(start, to: DoseSlots(morning: 0.5), now: TestClock.now, calendar: calendar)
        XCTAssertEqual(outlookOf(redosed).remaining, before, "Same tablets in hand")
        XCTAssertEqual(redosed.doses, DoseSlots(morning: 0.5))
        XCTAssertEqual(outlookOf(redosed).daysRemaining, 44, "22 at half a day")
        // Days already gone are not recounted at the new dose.
        XCTAssertEqual(outlookOf(redosed, now: TestClock.date(2026, 12, 16, 9)).remaining, 21)
    }

    // MARK: List order

    func testSoonestToRunOutFirstAndNoDoseLast() {
        let aspirin = MedicineFixture.medicine("Aspirin", 60, DoseSlots(morning: 1))
        let vitamin = MedicineFixture.medicine("Vitamin D", 30, .none)
        let metformin = MedicineFixture.medicine("Metformin", 16, MedicineFixture.twiceADay)
        let zinc = MedicineFixture.medicine("Zinc", 5, DoseSlots(dinner: 1))
        let sorted = MedicineMaths.sortedByRunOut([aspirin, vitamin, metformin, zinc], calendar: calendar)
        XCTAssertEqual(sorted.map(\.name), ["Zinc", "Metformin", "Aspirin", "Vitamin D"])
    }
}
