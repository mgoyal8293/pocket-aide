import XCTest
@testable import Aide

/// The medicine conversation: the list, one medicine, refill adds, update quantity replaces,
/// change dosage leaves the stock, add and remove, the notices and the line on opening.
/// Now is Monday 14 December 2026, 09:05 in Toronto.
final class MedicineDeskTests: XCTestCase {
    private let state = MedicineConversationState()
    private let board = ToolReplyBoard()

    private func makeDesk(_ store: InMemoryMedicineStore, notifier: FakeMedicineNotifier = FakeMedicineNotifier(),
                      now: Date = TestClock.now) -> MedicineDesk {
        MedicineDesk(store: store, notifier: notifier, state: state, calendar: TestClock.calendar,
                     locale: TestClock.locale, now: { now })
    }

    private func stored(_ store: InMemoryMedicineStore, _ name: String) throws -> Medicine {
        try XCTUnwrap(try store.all().first { $0.name == name })
    }

    /// 30 tablets set on 10 December at 2 a day: 22 left today.
    private func metforminStore() -> InMemoryMedicineStore {
        InMemoryMedicineStore([
            MedicineFixture.medicine("Metformin", 30, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 10)),
        ])
    }

    private func remaining(_ medicine: Medicine, now: Date = TestClock.now) -> Double {
        MedicineMaths.outlook(medicine, now: now, calendar: TestClock.calendar).remaining
    }

    // MARK: The list and one medicine

    func testTheListShowsDaysLeftSoonestFirstWithAButtonForEach() {
        let store = InMemoryMedicineStore([
            MedicineFixture.medicine("Aspirin", 60, DoseSlots(morning: 1)),
            MedicineFixture.medicine("Vitamin D", 30, .none),
            MedicineFixture.medicine("Metformin", 16, MedicineFixture.twiceADay),
            MedicineFixture.medicine("Zinc", 5, DoseSlots(dinner: 1)),
        ])
        let output = makeDesk(store).list()
        XCTAssertEqual(output.text, """
            4 medicines:
            • Zinc - 5 days left
            • Metformin - 8 days left
            • Aspirin - 60 days left
            • Vitamin D - no dose set
            Tap one to see it, or name it.
            """)
        XCTAssertEqual(output.actions.map(\.title), ["Zinc", "Metformin", "Aspirin", "Vitamin D"])
        XCTAssertEqual(SpokenReply.line(for: output.text), "You have 4 medicines.")
    }

    func testTheOwnersWordsForTheListAreRecognised() {
        for text in ["medicines", "Refill", "medicine list", "Show my medicines", "show me all my medicines.", "medicines refill"] {
            XCTAssertTrue(MedicineWords.isListRequest(text), text)
        }
        for text in ["refill it with 30", "remind me to buy medicines", "add a medicine"] {
            XCTAssertFalse(MedicineWords.isListRequest(text), text)
        }
    }

    func testOpeningOneShowsQuantityDailyDosageAndDaysLeftWithItsThreeButtons() throws {
        let store = InMemoryMedicineStore([MedicineFixture.medicine("Metformin", 16, MedicineFixture.twiceADay)])
        let output = makeDesk(store).show(name: "metformin")
        XCTAssertEqual(output.text, """
            Metformin
            Quantity: 16 tablets
            Daily dosage: 2 tablets a day (morning 1, dinner 1)
            Days left: 8 - runs out on Tuesday, December 22.
            """)
        XCTAssertEqual(output.actions.map(\.title), ["Refill", "Change dosage", "Update quantity"])
        XCTAssertEqual(state.focus?.name, "Metformin")
    }

    func testTappingANameInTheListOpensIt() async throws {
        let store = metforminStore()
        let medicine = try stored(store, "Metformin")
        let output = await makeDesk(store).tap(.openMedicine(medicine.id))
        XCTAssertTrue(output.text.hasPrefix("Metformin\nQuantity: 22 tablets"), output.text)
    }

    // MARK: Refill adds, update quantity replaces

    func testRefillButtonAsksThenAddsTheTabletsToWhatIsLeft() async throws {
        let store = metforminStore()
        let desk = makeDesk(store)
        let medicine = try stored(store, "Metformin")

        let asked = await desk.tap(.refill(medicine.id))
        XCTAssertEqual(asked.text, "How many tablets of Metformin are you adding? They are added to the 22 left.")
        XCTAssertEqual(try stored(store, "Metformin"), medicine, "Nothing changes until he answers")

        let done = await desk.direct("30")
        XCTAssertTrue(done?.text.hasPrefix("Refilled Metformin: 22 left + 30 added = 52 tablets.") ?? false, done?.text ?? "")
        let refilled = try stored(store, "Metformin")
        XCTAssertEqual(refilled.quantity, 52)
        XCTAssertEqual(remaining(refilled), 52)
        XCTAssertNil(state.prompt)
    }

    func testUpdateQuantityButtonAsksThenReplacesTheTotal() async throws {
        let store = metforminStore()
        let desk = makeDesk(store)
        let medicine = try stored(store, "Metformin")

        let asked = await desk.tap(.updateQuantity(medicine.id))
        XCTAssertEqual(asked.text, "How many tablets of Metformin do you have in total? This replaces the 22 I have now.")
        _ = await desk.direct("30 tablets")
        let updated = try stored(store, "Metformin")
        XCTAssertEqual(remaining(updated), 30, "Replaced, not 22 + 30")
    }

    func testRefillAndUpdateToolsAreNotTheSameWayRound() async throws {
        let refillStore = metforminStore()
        _ = await RefillMedicineTool(desk: makeDesk(refillStore), board: board).perform(name: "Metformin", tablets: 30)
        XCTAssertEqual(remaining(try stored(refillStore, "Metformin")), 52)

        let updateStore = metforminStore()
        _ = await UpdateMedicineQuantityTool(desk: makeDesk(updateStore), board: board).perform(name: "Metformin", total: 30)
        XCTAssertEqual(remaining(try stored(updateStore, "Metformin")), 30)
    }

    func testRefillItWith30AfterOpeningOneMeansThatOne() async throws {
        let store = InMemoryMedicineStore([
            MedicineFixture.medicine("Metformin", 30, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 10)),
            MedicineFixture.medicine("Aspirin", 10, DoseSlots(morning: 1)),
        ])
        let desk = makeDesk(store)
        _ = desk.show(name: "Metformin")

        let output = await desk.direct("refill it with 30")
        XCTAssertNotNil(output)
        XCTAssertEqual(try stored(store, "Metformin").quantity, 52)
        XCTAssertEqual(try stored(store, "Aspirin").quantity, 10)

        // Through the model's tool, the name left empty means the same one.
        _ = await RefillMedicineTool(desk: desk, board: board).perform(name: nil, tablets: 8)
        XCTAssertEqual(try stored(store, "Metformin").quantity, 60)

        _ = await desk.direct("update quantity to 40")
        XCTAssertEqual(try stored(store, "Metformin").quantity, 40)
    }

    func testRefillItWithNothingOpenGoesToTheModel() async {
        let output = await makeDesk(metforminStore()).direct("refill it with 30")
        XCTAssertNil(output)
    }

    // MARK: Change dosage

    func testChangeDosageAsksEachSlotAndLeavesTheStockAlone() async throws {
        let store = metforminStore()
        let desk = makeDesk(store)
        let medicine = try stored(store, "Metformin")

        let first = await desk.tap(.changeDosage(medicine.id))
        XCTAssertTrue(first.text.contains("how many tablets at morning?"), first.text)
        let second = await desk.direct("1")
        XCTAssertTrue(second?.text.contains("at afternoon?") ?? false)
        let third = await desk.direct("none")
        XCTAssertTrue(third?.text.contains("at lunch?") ?? false)
        let fourth = await desk.direct("half")
        XCTAssertTrue(fourth?.text.contains("at dinner?") ?? false)
        let done = await desk.direct("1")
        XCTAssertTrue(done?.text.contains("The stock is unchanged at 22 tablets.") ?? false, done?.text ?? "")

        let changed = try stored(store, "Metformin")
        XCTAssertEqual(changed.doses, DoseSlots(morning: 1, afternoon: 0, lunch: 0.5, dinner: 1))
        XCTAssertEqual(remaining(changed), 22, "Same tablets in hand as before")
        XCTAssertEqual(MedicineMaths.outlook(changed, now: TestClock.now, calendar: TestClock.calendar).daysRemaining, 22 / 2.5)
    }

    func testChangeDosageToolWithSomeSlotsSetsTheOthersToZero() async throws {
        let store = metforminStore()
        _ = await ChangeMedicineDosageTool(desk: makeDesk(store), board: board)
            .perform(name: "metformin", slots: [nil, nil, nil, 1])
        let changed = try stored(store, "Metformin")
        XCTAssertEqual(changed.doses, DoseSlots(dinner: 1))
        XCTAssertEqual(remaining(changed), 22)
    }

    func testCancelDuringAQuestionChangesNothing() async throws {
        let store = metforminStore()
        let desk = makeDesk(store)
        let medicine = try stored(store, "Metformin")
        _ = await desk.tap(.refill(medicine.id))
        let output = await desk.direct("cancel")
        XCTAssertEqual(output?.text, "Cancelled. Nothing was changed.")
        XCTAssertEqual(try stored(store, "Metformin"), medicine)
    }

    // MARK: Add and remove

    func testAddingAsksForWhatIsMissing() async throws {
        let store = InMemoryMedicineStore()
        let desk = makeDesk(store)
        let name = await desk.add(name: nil, quantity: nil, slots: [nil, nil, nil, nil])
        XCTAssertEqual(name.text, "What is the medicine called?")
        let quantity = await desk.direct("Metformin")
        XCTAssertEqual(quantity?.text, "How many tablets of Metformin do you have now?")
        _ = await desk.direct("40")
        _ = await desk.direct("1")
        _ = await desk.direct("0")
        _ = await desk.direct("0")
        let added = await desk.direct("1")
        XCTAssertTrue(added?.text.hasPrefix("Added Metformin.") ?? false, added?.text ?? "")
        let medicine = try stored(store, "Metformin")
        XCTAssertEqual(medicine.quantity, 40)
        XCTAssertEqual(medicine.doses, MedicineFixture.twiceADay)
        XCTAssertEqual(medicine.quantitySetOn, TestClock.date(2026, 12, 14))
    }

    func testAChangeOfMindWhileAskedForANameIsNotTakenAsTheName() async throws {
        let store = metforminStore()
        let desk = makeDesk(store)
        _ = await desk.add(name: nil, quantity: nil, slots: [nil, nil, nil, nil])
        let listed = await desk.direct("medicines")
        XCTAssertTrue(listed?.text.hasPrefix("1 medicine:") ?? false, listed?.text ?? "")
        XCTAssertNil(state.prompt)

        _ = await desk.add(name: nil, quantity: nil, slots: [nil, nil, nil, nil])
        let reminder = await desk.direct("remind me to call the pharmacy at 5pm")
        XCTAssertNil(reminder, "Goes on to the model")
        XCTAssertNil(state.prompt)
        XCTAssertEqual(try store.all().count, 1)
    }

    func testAddingOneAlreadyThereSaysSoAndAddsNothing() async throws {
        let store = metforminStore()
        let output = await AddMedicineTool(desk: makeDesk(store), board: board)
            .perform(name: "metformin", quantity: 10, slots: [1, nil, nil, nil])
        XCTAssertTrue(output.contains("You already have Metformin."), output)
        XCTAssertEqual(try store.all().count, 1)
    }

    func testRemovingWaitsForYes() async throws {
        let store = metforminStore()
        let notifier = FakeMedicineNotifier()
        let desk = makeDesk(store, notifier: notifier)
        let medicine = try stored(store, "Metformin")

        let offered = desk.offerRemoval(name: "Metformin")
        let id = try XCTUnwrap(offered.confirmation)
        XCTAssertTrue(offered.text.hasPrefix("Remove Metformin (22 tablets left"), offered.text)
        XCTAssertEqual(try store.all().count, 1, "Nothing removed before Yes")

        let removed = await desk.confirmRemoval(id)
        XCTAssertEqual(removed, "Removed Metformin from your medicines.")
        XCTAssertTrue(try store.all().isEmpty)
        XCTAssertEqual(notifier.cancelled, [medicine.id])
        XCTAssertNil(state.focus)
    }

    func testCancellingARemovalKeepsIt() async throws {
        let store = metforminStore()
        let desk = makeDesk(store)
        let id = try XCTUnwrap(desk.offerRemoval(name: "Metformin").confirmation)
        XCTAssertEqual(desk.cancelRemoval(id), "Cancelled. Metformin is still in your medicines.")
        XCTAssertEqual(try store.all().count, 1)
        let late = await desk.confirmRemoval(id)
        XCTAssertNil(late, "An answered removal cannot be confirmed afterwards")
        XCTAssertEqual(try store.all().count, 1)
    }

    // MARK: The refill notice

    func testTheNoticeIsScheduledFromTheRunOutDateAndMovedWhenTheStockOrDoseChanges() async throws {
        let store = InMemoryMedicineStore()
        let notifier = FakeMedicineNotifier()
        let desk = makeDesk(store, notifier: notifier)

        // 40 at 2 a day runs out on 3 January: the notice is 9am on 24 December.
        _ = await desk.add(name: "Metformin", quantity: 40, slots: [1, 0, 0, 1])
        let medicine = try stored(store, "Metformin")
        let first = try XCTUnwrap(notifier.scheduled[medicine.id])
        XCTAssertEqual(first.fireDate, TestClock.date(2026, 12, 24, 9))
        XCTAssertEqual(first.title, "Refill Metformin")
        XCTAssertEqual(first.body, "About 20 tablets left - runs out in 10 days.")
        XCTAssertEqual(first.identifier, "medicine-refill-" + medicine.id.uuidString)

        // A refill of 20 moves run-out to 13 January, so the notice moves to 3 January.
        _ = await desk.refill(name: "Metformin", tablets: 20)
        XCTAssertEqual(notifier.scheduled[medicine.id]?.fireDate, TestClock.date(2027, 1, 3, 9))
        XCTAssertEqual(notifier.scheduled.count, 1, "Replaced, never a second one")

        // Half a tablet a day: 60 last 120 days, to 13 April; the notice is 3 April.
        _ = await desk.changeDosage(name: "Metformin", slots: [0.5, nil, nil, nil])
        XCTAssertEqual(notifier.scheduled[medicine.id]?.fireDate, TestClock.date(2027, 4, 3, 9))

        // Update quantity to 10: 20 days, to 3 January; the notice is 24 December.
        _ = await desk.updateQuantity(name: "Metformin", total: 10)
        XCTAssertEqual(notifier.scheduled[medicine.id]?.fireDate, TestClock.date(2026, 12, 24, 9))

        // No dose: nothing runs out, so there is no notice.
        _ = await desk.changeDosage(name: "Metformin", slots: [0, 0, 0, 0])
        XCTAssertNil(notifier.scheduled[medicine.id])
    }

    func testANoticeAlreadyDueComesInAMinuteNotInThePast() async throws {
        let afternoon = TestClock.date(2026, 12, 14, 15)
        let store = InMemoryMedicineStore()
        let notifier = FakeMedicineNotifier()
        _ = await makeDesk(store, notifier: notifier, now: afternoon).add(name: "Metformin", quantity: 16, slots: [1, 0, 0, 1])
        let medicine = try stored(store, "Metformin")
        XCTAssertEqual(notifier.scheduled[medicine.id]?.fireDate, afternoon.addingTimeInterval(60))
    }

    // MARK: Asking for notifications, and the line on opening

    func testPermissionIsAskedTheFirstTimeAMedicineIsAddedWithOneSentenceWhy() async throws {
        let notifier = FakeMedicineNotifier(permission: .notDetermined)
        let desk = makeDesk(InMemoryMedicineStore(), notifier: notifier)

        let first = await desk.add(name: "Metformin", quantity: 40, slots: [1, 0, 0, 1])
        XCTAssertTrue(first.asksNotificationPermission)
        XCTAssertTrue(first.text.hasSuffix(MedicineReply.permissionWhy), first.text)
        XCTAssertEqual(notifier.permissionRequests, 0, "iOS is asked only after the reply is shown")

        await desk.requestNotificationPermission()
        XCTAssertEqual(notifier.permissionRequests, 1)

        let second = await desk.add(name: "Aspirin", quantity: 30, slots: [1, 0, 0, 0])
        XCTAssertFalse(second.asksNotificationPermission)
        XCTAssertFalse(second.text.contains(MedicineReply.permissionWhy))
    }

    func testTheLineOnOpeningWorksWithNotificationsDeclined() async throws {
        let store = InMemoryMedicineStore([
            MedicineFixture.medicine("Metformin", 16, MedicineFixture.twiceADay),
            MedicineFixture.medicine("Aspirin", 60, DoseSlots(morning: 1)),
            MedicineFixture.medicine("Zinc", 4, DoseSlots(dinner: 1), setOn: TestClock.date(2026, 12, 1)),
        ])
        let notifier = FakeMedicineNotifier(permission: .notDetermined, grants: false)
        let desk = makeDesk(store, notifier: notifier)
        await desk.requestNotificationPermission()
        let permission = await notifier.permission()
        XCTAssertEqual(permission, .denied)

        XCTAssertEqual(desk.lowStockLine(), "Zinc has run out. Metformin runs out in 8 days.")
    }

    func testNoLineWhenNothingIsAtItsLead() {
        let store = InMemoryMedicineStore([MedicineFixture.medicine("Aspirin", 60, DoseSlots(morning: 1))])
        XCTAssertNil(makeDesk(store).lowStockLine())
    }

    // MARK: Numbers as he types them

    func testAmountsAreReadAsTyped() {
        XCTAssertEqual(MedicineWords.amount("30"), 30)
        XCTAssertEqual(MedicineWords.amount("30 tablets"), 30)
        XCTAssertEqual(MedicineWords.amount("0.5"), 0.5)
        XCTAssertEqual(MedicineWords.amount("1/2"), 0.5)
        XCTAssertEqual(MedicineWords.amount("half"), 0.5)
        XCTAssertEqual(MedicineWords.amount("none"), 0)
        XCTAssertEqual(MedicineWords.amount("two"), 2)
        XCTAssertNil(MedicineWords.amount("Metformin"))
        XCTAssertNil(MedicineWords.amount("-3"))
        XCTAssertEqual(MedicineReply.number(0.5), "0.5")
        XCTAssertEqual(MedicineReply.number(52), "52")
    }
}
