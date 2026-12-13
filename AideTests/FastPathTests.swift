import XCTest
@testable import Aide

/// The commands read by code before the model. Now is Monday 14 December 2026, 09:05 in Toronto.
final class FastPathTests: XCTestCase {
    private func parse(_ text: String) -> FastCommand? {
        FastPath.parse(text, now: TestClock.now, calendar: TestClock.calendar)
    }

    // MARK: Notes

    func testNoteKeywordsSaveTheRestAsWritten() {
        XCTAssertEqual(parse("Note: paid gas bill 1250 on 3rd"), .note("paid gas bill 1250 on 3rd"))
        XCTAssertEqual(parse("note paid the gas bill"), .note("paid the gas bill"))
        XCTAssertEqual(parse("Note down the meter reading 4521"), .note("the meter reading 4521"))
        XCTAssertEqual(parse("note - took my medicine today"), .note("took my medicine today"))
        XCTAssertEqual(parse("Remember that the plumber is Ravi"), .note("the plumber is Ravi"))
        XCTAssertEqual(parse("Note to self: renew the passport"), .note("renew the passport"))
    }

    func testWordsThatOnlyStartLikeANoteAreNotOne() {
        XCTAssertNil(parse("notebook is on the desk"))
        XCTAssertNil(parse("noted, thanks"))
        XCTAssertNil(parse("note"))
        XCTAssertNil(parse("remember to call mom"), "Remember to ... is a reminder for the model, not a note")
    }

    // MARK: Reminders

    func testRemindMeToXAtY() {
        XCTAssertEqual(parse("remind me to call mom at 6pm"), .remind(title: "call mom", due: "2026-12-14T18:00"))
        XCTAssertEqual(parse("Remind me to call mom at 6:30 pm."), .remind(title: "call mom", due: "2026-12-14T18:30"))
        XCTAssertEqual(parse("remind me to pay the hydro bill Friday at 6pm"),
                       .remind(title: "pay the hydro bill", due: "2026-12-18T18:00"))
        XCTAssertEqual(parse("remind me to call the plumber tomorrow at 7pm"),
                       .remind(title: "call the plumber", due: "2026-12-15T19:00"))
        XCTAssertEqual(parse("Remind me tomorrow at 7:30 pm to call the plumber"),
                       .remind(title: "call the plumber", due: "2026-12-15T19:30"))
        XCTAssertEqual(parse("remind me to look at the car tomorrow"), .remind(title: "look at the car", due: "2026-12-15"))
        XCTAssertEqual(parse("remind me to take the bins out tonight"), .remind(title: "take the bins out", due: "2026-12-14T20:00"))
        XCTAssertEqual(parse("remind me to call mom at 18:15"), .remind(title: "call mom", due: "2026-12-14T18:15"))
    }

    func testAnythingUncertainGoesToTheModel() {
        XCTAssertNil(parse("remind me to call mom at 8am"), "8am today has passed; the model asks")
        XCTAssertNil(parse("remind me to call mom tomorrow morning"))
        XCTAssertNil(parse("remind me to call mom at 7"), "7 with no am or pm")
        XCTAssertNil(parse("remind me to call mom in 2 hours"))
        XCTAssertNil(parse("remind me to call mom on Monday at 6pm"), "Today is Monday: today or a week on?")
        XCTAssertNil(parse("remind me to call mom"))
        XCTAssertNil(parse("remind me about the dentist next week"))
    }

    func testTodaysReminders() {
        XCTAssertEqual(parse("show today's reminders"), .todaysReminders)
        XCTAssertEqual(parse("Show me today\u{2019}s reminders."), .todaysReminders)
        XCTAssertEqual(parse("what's due today?"), .todaysReminders)
        XCTAssertEqual(parse("reminders for today"), .todaysReminders)
        XCTAssertNil(parse("show me tomorrow's reminders"))
        XCTAssertNil(parse("show today's reminders and delete the first one"))
    }

    // MARK: Questions about notes

    func testWhenDidILastAndWhenWasThat() {
        XCTAssertEqual(parse("When did I last buy oil?"), .lastTime(subject: "buy oil"))
        XCTAssertEqual(parse("when did we last pay the gas bill"), .lastTime(subject: "pay the gas bill"))
        XCTAssertEqual(parse("when was the last time I changed the filter"), .lastTime(subject: "changed the filter"))
        XCTAssertEqual(parse("When was that?"), .whenWasThat)
        XCTAssertEqual(parse("what day was it again"), .whenWasThat)
        XCTAssertNil(parse("when is it?"), "The present tense is about a reminder to come; the model answers it")
        XCTAssertEqual(parse("export my notes"), .exportNotes)
        XCTAssertEqual(parse("Back up my notes now"), .exportNotes)
        XCTAssertNil(parse("what's the weather like"))
        XCTAssertNil(parse("when did I last"), "Nothing named to look for")
    }

    // MARK: Routing what the fast path leaves

    func testTheRouterNarrowsOnlyWhenTheMessageIsPlainlyOneArea() {
        XCTAssertEqual(ToolRouter.domains(for: "when did I last pay the gas bill"), [.notes])
        XCTAssertEqual(ToolRouter.domains(for: "what was the electricity consumption last month"), ToolDomain.all,
                       "A general question is not narrowed")
        XCTAssertEqual(ToolRouter.domains(for: "did I already add the dentist?"), ToolDomain.all)
        XCTAssertEqual(ToolRouter.domains(for: "what did I have on Friday?"), ToolDomain.all)
        XCTAssertEqual(ToolRouter.domains(for: "delete the gas bill note"), [.notes])
        XCTAssertEqual(ToolRouter.domains(for: "move the dentist one to 5pm"), [.reminders])
        XCTAssertEqual(ToolRouter.domains(for: "what's due on Friday"), [.reminders])
        XCTAssertEqual(ToolRouter.domains(for: "delete it"), ToolDomain.all)
        XCTAssertEqual(ToolRouter.domains(for: "what was due yesterday"), [.reminders])
        XCTAssertEqual(ToolRouter.domains(for: "delete the note about the dentist reminder"), ToolDomain.all)
    }

    func testTheRegistryHoldsTheToolsForEachArea() {
        let dependencies = ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(), calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now })
        XCTAssertEqual(ToolRegistry.tools(dependencies, domains: [.notes]).map { $0.name }, ["saveNote", "findNotes", "deleteNote"])
        XCTAssertEqual(ToolRegistry.tools(dependencies, domains: [.reminders]).map { $0.name },
                       ["createReminder", "listReminders", "deleteReminder", "moveReminder"])
    }
}
