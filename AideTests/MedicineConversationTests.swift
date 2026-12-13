import XCTest
@testable import Aide

/// Medicines inside the running conversation: the owner's words and the buttons reach the planner
/// without the model, "it" carries over, Yes and Cancel reach a removal, and starting over forgets.
/// Now is Monday 14 December 2026, 09:05 in Toronto.
final class MedicineConversationTests: XCTestCase {
    private let reminderState = ReminderConversationState()
    private let medicineState = MedicineConversationState()
    private let store = InMemoryMedicineStore([
        MedicineFixture.medicine("Metformin", 30, MedicineFixture.twiceADay, setOn: TestClock.date(2026, 12, 10)),
        MedicineFixture.medicine("Aspirin", 60, DoseSlots(morning: 1)),
    ])
    private let notifier = FakeMedicineNotifier()

    @MainActor
    private func makeSession() -> AideSession {
        AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            reminderState: reminderState,
            medicineStore: store,
            medicineNotifier: notifier,
            medicineState: medicineState
        ))
    }

    private func metformin() throws -> Medicine {
        try XCTUnwrap(try store.all().first { $0.name == "Metformin" })
    }

    @MainActor
    func testMedicinesListsThemInCodeWithAButtonEach() async {
        let reply = await makeSession().reply(to: "medicines")
        XCTAssertTrue(reply.text.hasPrefix("2 medicines:\n• Metformin - 11 days left\n• Aspirin - 60 days left"), reply.text)
        XCTAssertEqual(reply.actions.map(\.title), ["Metformin", "Aspirin"])
        XCTAssertEqual(reminderState.topic, "medicines")
    }

    @MainActor
    func testTappingThroughOpenThenRefillThenANumberAdds() async throws {
        let session = makeSession()
        let list = await session.reply(to: "refill")
        let open = try XCTUnwrap(list.actions.first { $0.title == "Metformin" })

        let shown = await session.tap(open)
        XCTAssertEqual(shown.actions.map(\.title), ["Refill", "Change dosage", "Update quantity"])
        let refill = try XCTUnwrap(shown.actions.first { $0.title == "Refill" })

        let asked = await session.tap(refill)
        XCTAssertTrue(asked.text.hasPrefix("How many tablets of Metformin are you adding?"), asked.text)
        let done = await session.reply(to: "30")
        XCTAssertTrue(done.text.hasPrefix("Refilled Metformin: 22 left + 30 added = 52 tablets."), done.text)
        XCTAssertEqual(try metformin().quantity, 52)
    }

    @MainActor
    func testRefillItWith30AfterOpeningOneUsesTheConversation() async throws {
        let session = makeSession()
        let list = await session.reply(to: "medicines")
        _ = await session.tap(try XCTUnwrap(list.actions.first { $0.title == "Metformin" }))

        let summary = ConversationSummary.text(
            reminderState, now: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale,
            medicines: medicineState) ?? ""
        XCTAssertTrue(summary.contains("Topic: medicines."), summary)
        XCTAssertTrue(summary.contains("The medicine last talked about (\"it\" while the topic is medicines): Metformin."), summary)

        _ = await session.reply(to: "refill it with 30")
        XCTAssertEqual(try metformin().quantity, 52)
        XCTAssertEqual(try store.all().first { $0.name == "Aspirin" }?.quantity, 60)
    }

    @MainActor
    func testYesAndCancelReachAMedicineRemoval() async throws {
        let session = makeSession()
        let desk = MedicineDesk(store: store, notifier: notifier, state: medicineState,
                                calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now })
        let first = try XCTUnwrap(desk.offerRemoval(name: "Aspirin").confirmation)
        let cancelled = session.cancel(first)
        XCTAssertEqual(cancelled, "Cancelled. Aspirin is still in your medicines.")

        let second = try XCTUnwrap(desk.offerRemoval(name: "Aspirin").confirmation)
        let removed = await session.confirm(second)
        XCTAssertEqual(removed, "Removed Aspirin from your medicines.")
        XCTAssertEqual(try store.all().map(\.name), ["Metformin"])
    }

    @MainActor
    func testStartingOverForgetsTheMedicineAndAnyQuestion() async throws {
        let session = makeSession()
        _ = await session.tap(ChatAction(title: "Refill", kind: .refill(try metformin().id)))
        XCTAssertNotNil(medicineState.prompt)
        session.startOver()
        XCTAssertNil(medicineState.prompt)
        XCTAssertNil(medicineState.focus)
    }

    func testMedicineWordsRouteToTheMedicineToolsOnly() {
        XCTAssertEqual(ToolRouter.domains(for: "refill metformin with 30 tablets"), [.medicines])
        XCTAssertEqual(ToolRouter.domains(for: "change the dosage of aspirin"), [.medicines])
        XCTAssertEqual(ToolRouter.domains(for: "remind me to take my tablets at 9pm"), ToolDomain.all,
                       "Two areas named: every tool")
        XCTAssertEqual(ToolRouter.domains(for: "show metformin"), ToolDomain.all)
    }

    @MainActor
    func testMedicineCommandsWorkWithoutTheModel() async throws {
        let session = makeSession()
        XCTAssertTrue(session.answersWithoutModel("medicines"))
        XCTAssertFalse(session.answersWithoutModel("refill it with 30"), "Nothing is open yet")
        _ = await session.tap(ChatAction(title: "Metformin", kind: .openMedicine(try metformin().id)))
        XCTAssertTrue(session.answersWithoutModel("refill it with 30"))
        XCTAssertFalse(session.answersWithoutModel("what's the weather"))
    }

    func testTheInstructionsKeepRefillAndUpdateApart() {
        let text = SessionInstructions.text(now: TestClock.now, timeZone: TestClock.toronto, locale: TestClock.locale)
        XCTAssertTrue(text.contains("call refillMedicine, which ADDS them to what is left"), text)
        XCTAssertTrue(text.contains("call updateMedicineQuantity, which REPLACES the stock"), text)
    }
}
