import XCTest
@testable import Aide

/// Records what the chat would read aloud instead of speaking.
@MainActor
final class RecordingSpeaker: ReplySpeaking {
    private(set) var spoken: [String] = []
    func speak(_ text: String, language: String) { spoken.append(text) }
    func stop() {}
}

/// "Ask Friday" from the Action Button: one shared request path with the chat, what is shown and
/// said, the hand-off to the app for Yes or Cancel, and the exchange kept for the chat.
@MainActor
final class AskFridayTests: XCTestCase {
    private let notes = MemoryNoteStore()
    private let reminders = FakeReminderStore()
    private var suite = ""

    override func setUp() async throws {
        suite = "AskFridayTests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private func chat(inbox: MemoryChatInbox? = nil, speaker: RecordingSpeaker? = nil) -> ChatViewModel {
        let inbox = inbox ?? MemoryChatInbox()
        let speaker = speaker ?? RecordingSpeaker()
        let session = AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: reminders,
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            noteStore: notes
        ))
        return ChatViewModel(session: session, preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                             speaker: speaker, inbox: inbox)
    }

    // MARK: The shared request path

    func testARequestFromTheButtonRunsThroughTheChatAndJoinsIt() async throws {
        let inbox = MemoryChatInbox()
        let speaker = RecordingSpeaker()
        let model = chat(inbox: inbox, speaker: speaker)

        let outcome = await model.ask("Note: paid gas bill 1250 on 3rd")

        let expected = "Saved your note, dated Thursday, December 3, 2026 (from \"on 3rd\"):\n\"paid gas bill 1250 on 3rd\""
        // The same reply the chat gives when it is typed: the session and its tools did the work.
        XCTAssertEqual(try notes.all().map(\.text), ["paid gas bill 1250 on 3rd"])
        XCTAssertEqual(model.messages.map(\.role), [.owner, .aide])
        XCTAssertEqual(model.messages.map(\.text), ["Note: paid gas bill 1250 on 3rd", expected])
        XCTAssertNotNil(model.messages.last?.undo, "Undo is there in the chat, as for a typed note")
        guard case .answered(let shown, let spoken) = outcome else {
            return XCTFail("Expected an answer, got \(outcome)")
        }
        XCTAssertEqual(shown, expected)
        XCTAssertEqual(spoken, SpokenReply.line(for: expected))
        // The system speaks the intent's dialog; the chat's own voice stays quiet.
        XCTAssertTrue(speaker.spoken.isEmpty)
        // Kept for the chat in case iOS ends the app before it is opened.
        XCTAssertEqual(inbox.lines(), [
            InboxLine(role: .owner, text: "Note: paid gas bill 1250 on 3rd"),
            InboxLine(role: .aide, text: expected),
        ])
    }

    func testAskLeavesWhatWasTypedInTheBox() async {
        let model = chat()
        model.draft = "remind me to"
        _ = await model.ask("note bought engine oil")
        XCTAssertEqual(model.draft, "remind me to")
        XCTAssertEqual(model.messages.first?.text, "note bought engine oil")
    }

    func testTheChatStillSpeaksItsOwnRepliesAfterAButtonRequest() async {
        let speaker = RecordingSpeaker()
        let model = chat(speaker: speaker)
        _ = await model.ask("note bought engine oil")
        XCTAssertTrue(speaker.spoken.isEmpty)

        model.draft = "note paid the plumber"
        await model.send()
        XCTAssertEqual(speaker.spoken.count, 1, "A typed message is read aloud as before")
    }

    func testFollowUpsShareTheConversation() async {
        let model = chat()
        _ = await model.ask("note paid gas bill 1250 on 3rd")
        model.draft = "when did I last pay the gas bill?"
        await model.send()
        XCTAssertEqual(model.messages.last?.text,
                       "Last time: Thursday, December 3, 2026\n\"paid gas bill 1250 on 3rd\"\nAmount in the note: 1250")
    }

    // MARK: The exchange kept for the chat

    func testExchangesKeptFromAnEndedAppAreRestoredAndClearedOnceSeen() {
        let inbox = MemoryChatInbox([
            InboxLine(role: .owner, text: "news"),
            InboxLine(role: .aide, text: "Here are 6 stories."),
        ])
        let model = chat(inbox: inbox)
        XCTAssertEqual(model.messages.map(\.text), ["news", "Here are 6 stories."])
        XCTAssertEqual(model.messages.map(\.role), [.owner, .aide])

        model.becameActive()
        XCTAssertTrue(inbox.lines().isEmpty)
        XCTAssertEqual(model.messages.count, 2, "Still on screen")
    }

    func testTheFileInboxKeepsLinesAcrossLaunches() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        FileChatInbox(url: url).append([InboxLine(role: .owner, text: "news")])
        FileChatInbox(url: url).append([InboxLine(role: .aide, text: "Here are 6 stories.")])
        XCTAssertEqual(FileChatInbox(url: url).lines().map(\.text), ["news", "Here are 6 stories."])
        FileChatInbox(url: url).clear()
        XCTAssertTrue(FileChatInbox(url: url).lines().isEmpty)
    }

    // MARK: The confirm hand-off

    func testAReplyWaitingForYesOpensTheAppAndDoesNothing() {
        let question = "Delete \"Buy groceries\" (today at 1:00 PM)?"
        let added = [
            ChatMessage(role: .owner, text: "delete the buy groceries one"),
            ChatMessage(role: .aide, text: question, confirmation: .init(changeID: UUID())),
        ]
        let outcome = AskOutcome(added: added)
        XCTAssertEqual(outcome, .needsConfirm(question: question))
        XCTAssertEqual(AskFridayPlan.step(for: outcome),
                       .openForConfirm(dialog: question + " Answer Yes or Cancel in Friday.", shown: question))
    }

    func testAnAnsweredOrExpiredQuestionIsAnOrdinaryReply() {
        var answered = ChatMessage(role: .aide, text: "Remove Metformin?", confirmation: .init(changeID: UUID()))
        answered.confirmation?.state = .expired
        guard case .answered = AskOutcome(added: [answered]) else {
            return XCTFail("Only a question still waiting opens the app")
        }
    }

    func testAReminderDeleteWaitingForYesChangesNothingAndOpensTheApp() async throws {
        // A reminder delete offered by its tool and left waiting: the intent opens the app on it,
        // and the reminder is still there. (Offering it through `ask` needs the on-device model,
        // which the CI simulator does not have.)
        let store = FakeReminderStore(items: [
            ReminderItem(id: "g", title: "Buy groceries", due: DueDate(date: TestClock.date(2026, 12, 14, 13, 0), hasTime: true)),
        ])
        let state = ReminderConversationState()
        let tool = DeleteReminderTool(store: store, state: state, calendar: TestClock.calendar, locale: TestClock.locale,
                                      now: { TestClock.now }, board: ToolReplyBoard())
        _ = await tool.perform(title: "buy groceries one", time: nil)
        let pending = try XCTUnwrap(state.pending)
        let outcome = AskOutcome(added: [ChatMessage(role: .aide, text: "Delete?", confirmation: .init(changeID: pending.id))])
        guard case .openForConfirm = AskFridayPlan.step(for: outcome) else {
            return XCTFail("Expected the app to be opened on the question")
        }
        XCTAssertFalse(store.changedAnything)
    }

    // MARK: What is shown and said

    func testAListIsShownAndOnlyItsCountIsSaid() {
        let list = "3 reminders today:\n• Pay hydro at 6:00 PM\n• Call Ravi at 7:00 PM\n• Gym at 8:00 PM"
        XCTAssertEqual(AskOutcome(added: [ChatMessage(role: .aide, text: list)]),
                       .answered(shown: list, spoken: "You have 3 reminders today."))
    }

    private func card(_ headline: String) -> NewsCard {
        NewsCard(NewsStory(headline: headline, link: URL(string: "https://example.com/\(UUID().uuidString)")!,
                           source: "Test", published: TestClock.now.addingTimeInterval(-2 * 3600), description: ""),
                 now: TestClock.now)
    }

    func testNewsShowsEveryHeadlineAndSaysOnlyItsCount() {
        let reply = ChatMessage(role: .aide, text: "Here are 2 stories.",
                                news: [card("Snow closes schools"), card("Budget passes")],
                                spoken: "Here are 2 stories.")
        XCTAssertEqual(AskOutcome(added: [reply]), .answered(
            shown: "Here are 2 stories.\n\u{2022} Snow closes schools (Test \u{00B7} 2h)\n\u{2022} Budget passes (Test \u{00B7} 2h)",
            spoken: "Here are 2 stories."))
    }

    func testKeptNewsComesBackWithItsStories() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let stories = [card("Snow closes schools")]
        FileChatInbox(url: url).append([InboxLine(ChatMessage(role: .aide, text: "Here is 1 story.", news: stories))])
        let restored = chat(inbox: MemoryChatInbox(FileChatInbox(url: url).lines()))
        XCTAssertEqual(restored.messages.first?.news, stories)
    }

    func testANoticeIsTheAnswerWhenTheModelIsUnavailable() {
        let notice = "Apple Intelligence is turned off."
        XCTAssertEqual(AskOutcome(added: [ChatMessage(role: .owner, text: "hi"), ChatMessage(role: .notice, text: notice)]),
                       .answered(shown: notice, spoken: notice))
    }

    func testBusyIsSaidPlainly() {
        XCTAssertEqual(AskFridayPlan.step(for: .busy), .reply(dialog: AskFridayPlan.busy, shown: AskFridayPlan.busy))
    }

    // MARK: Listening and the app opened first

    func testNothingSaidIsNoRequest() {
        XCTAssertNil(AskFridayPlan.request(from: nil))
        XCTAssertNil(AskFridayPlan.request(from: "  \n"))
        XCTAssertEqual(AskFridayPlan.request(from: " news "), "news")
    }

    func testRemindersOpenTheAppOnlyUntilAccessIsAnswered() {
        XCTAssertTrue(AskFridayPlan.needsAppFirst("remind me to call Ravi at 6pm", remindersUndecided: true))
        XCTAssertFalse(AskFridayPlan.needsAppFirst("remind me to call Ravi at 6pm", remindersUndecided: false))
        XCTAssertFalse(AskFridayPlan.needsAppFirst("news about cricket", remindersUndecided: true))
        XCTAssertFalse(AskFridayPlan.needsAppFirst("medicines", remindersUndecided: true))
    }

    func testAListenRequestIsUsedOnce() {
        let model = chat()
        XCTAssertFalse(model.takeListenRequest())
        model.requestListening()
        XCTAssertTrue(model.takeListenRequest())
        XCTAssertFalse(model.takeListenRequest())
    }
}
