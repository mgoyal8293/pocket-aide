import XCTest
@testable import Aide

final class CreateReminderToolTests: XCTestCase {
    private func makeTool(_ store: FakeReminderStore) -> CreateReminderTool {
        CreateReminderTool(
            store: store,
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now }
        )
    }

    func testCreatesReminderWithDueDateAndSpellsItOut() async throws {
        let store = FakeReminderStore()
        let reply = try await makeTool(store).perform(
            title: "Pay the hydro bill", due: "2026-12-18T18:00", notes: nil)

        XCTAssertEqual(store.saved, [
            ReminderDraft(
                title: "Pay the hydro bill",
                due: DueDate(date: TestClock.date(2026, 12, 18, 18, 0), hasTime: true),
                notes: nil),
        ])
        XCTAssertTrue(reply.hasPrefix("Created the reminder \"Pay the hydro bill\""), reply)
        XCTAssertTrue(reply.contains("Friday, December 18, 2026"), reply)
        XCTAssertTrue(reply.contains("6:00"), reply)
    }

    func testCreatesReminderWithoutDueDate() async throws {
        let store = FakeReminderStore()
        let reply = try await makeTool(store).perform(title: " Buy milk ", due: nil, notes: "  2%  ")

        XCTAssertEqual(store.saved, [ReminderDraft(title: "Buy milk", due: nil, notes: "2%")])
        XCTAssertTrue(reply.contains("with no due date"), reply)
    }

    func testEmptyDueTextMeansNoDueDate() async throws {
        let store = FakeReminderStore()
        _ = try await makeTool(store).perform(title: "Buy milk", due: "  ", notes: "")
        XCTAssertEqual(store.saved, [ReminderDraft(title: "Buy milk", due: nil, notes: nil)])
    }

    func testPastDateAsksAgainAndCreatesNothing() async throws {
        let store = FakeReminderStore()
        let reply = try await makeTool(store).perform(
            title: "Pay the hydro bill", due: "2026-12-11T18:00", notes: nil)

        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertEqual(store.accessRequests, 0, "Access is not asked for when nothing will be created")
        XCTAssertTrue(reply.hasPrefix("Not created"), reply)
        XCTAssertTrue(reply.contains("in the past"), reply)
    }

    func testUnreadableDateCreatesNothing() async throws {
        let store = FakeReminderStore()
        let reply = try await makeTool(store).perform(title: "Call mom", due: "Friday", notes: nil)
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertTrue(reply.contains("could not be read"), reply)
    }

    func testEmptyTitleCreatesNothing() async throws {
        let store = FakeReminderStore()
        let reply = try await makeTool(store).perform(title: "   ", due: nil, notes: nil)
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertTrue(reply.hasPrefix("Not created"), reply)
    }

    func testDeniedAccessSaysHowToTurnItOn() async throws {
        let store = FakeReminderStore(access: .denied)
        let reply = try await makeTool(store).perform(title: "Call mom", due: nil, notes: nil)
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertTrue(reply.contains("Settings > Privacy & Security > Reminders"), reply)
    }

    func testRestrictedAccessIsReported() async throws {
        let store = FakeReminderStore(access: .restricted)
        let reply = try await makeTool(store).perform(title: "Call mom", due: nil, notes: nil)
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertTrue(reply.contains("restricted"), reply)
    }

    func testSaveFailureIsReported() async throws {
        let store = FakeReminderStore(failure: ReminderStoreError.noDefaultList)
        let reply = try await makeTool(store).perform(title: "Call mom", due: nil, notes: nil)
        XCTAssertTrue(reply.contains("no default Reminders list"), reply)
    }

    func testOutcomeForTheOwnerDropsTheWordsMeantForTheModel() {
        XCTAssertEqual(
            CreateReminderTool.ownerText("Not created: the reminder has no title. Ask the owner what to remind them about."),
            "Not created: the reminder has no title.")
        let created = "Created the reminder \"Buy milk\" in the default Reminders list, with no due date."
        XCTAssertEqual(CreateReminderTool.ownerText(created), created)
    }

    func testRegistryHoldsTheReminderAndMedicineTools() {
        let dependencies = ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now }
        )
        let names = ToolRegistry.tools(dependencies).map { $0.name }
        XCTAssertEqual(names, [
            "createReminder", "listReminders", "deleteReminder", "moveReminder",
            "saveNote", "findNotes", "deleteNote",
            "showMedicines", "refillMedicine", "updateMedicineQuantity", "changeMedicineDosage",
            "addMedicine", "removeMedicine",
        ])
    }
}
