import XCTest
@testable import Aide

/// Reading "WhatsApp Rahul ...", "text mom ...", "message Rahul ...", the wa.me link and its
/// number, and his words kept exactly. All synthetic data.
final class MessageWordsTests: XCTestCase {
    func testWhatsAppTextAndMessageCommandsAreRead() {
        XCTAssertEqual(MessageWords.command("WhatsApp Rahul I'm running late"),
                       .send(.whatsApp, who: nil, rest: "Rahul I'm running late"))
        XCTAssertEqual(MessageWords.command("text mom I'll call later"),
                       .send(.messages, who: nil, rest: "mom I'll call later"))
        XCTAssertEqual(MessageWords.command("message Rahul see you at 6"),
                       .send(.messages, who: nil, rest: "Rahul see you at 6"))
        XCTAssertEqual(MessageWords.command("Send Rahul a WhatsApp saying I'm stuck in traffic"),
                       .send(.whatsApp, who: "Rahul", rest: "I'm stuck in traffic"))
        XCTAssertEqual(MessageWords.command("send a text to mom: on my way"),
                       .send(.messages, who: nil, rest: "mom: on my way"))
        XCTAssertEqual(MessageWords.command("message Priya on WhatsApp: are we still on?"),
                       .send(.whatsApp, who: "Priya", rest: "are we still on?"))
        XCTAssertEqual(MessageWords.command("send a message to Rahul on WhatsApp hi there"),
                       .send(.whatsApp, who: "Rahul", rest: "hi there"))
        XCTAssertEqual(MessageWords.command("please whatsapp Rahul call me"),
                       .send(.whatsApp, who: nil, rest: "Rahul call me"))
    }

    func testSendItToSomeoneElseIsRead() {
        XCTAssertEqual(MessageWords.command("send it to Priya too"), .again(nil, to: "Priya"))
        XCTAssertEqual(MessageWords.command("Send that to Priya Shah as well."), .again(nil, to: "Priya Shah"))
        XCTAssertEqual(MessageWords.command("send it to Priya on WhatsApp"), .again(.whatsApp, to: "Priya"))
        XCTAssertEqual(MessageWords.command("text it to mom"), .again(.messages, to: "mom"))
    }

    func testOtherRequestsAreNotTakenForMessages() {
        for text in ["what's Rahul's number?", "remind me to text mom at 5pm", "note: message from the bank",
                     "text me when it's done", "save Rahul 98765 43210", "news", "what is a text message"] {
            XCTAssertNil(MessageWords.command(text), text)
        }
    }

    func testWhoIsSplitFromTheWordsByTheContactsNames() {
        let names = ["Rahul Verma", "Mom", "Asha Kapoor Sample Clinic dentist"]
        XCTAssertTrue(MessageWords.split("Rahul I'm running late", names: names) == ("Rahul", "I'm running late"))
        XCTAssertTrue(MessageWords.split("Rahul Verma I'm late", names: names) == ("Rahul Verma", "I'm late"))
        XCTAssertTrue(MessageWords.split("mom I'll call later", names: names) == ("mom", "I'll call later"))
        XCTAssertTrue(MessageWords.split("Mom my phone died", names: names) == ("Mom", "my phone died"))
        XCTAssertTrue(MessageWords.split("mom: on my way", names: names) == ("mom", "on my way"))
        XCTAssertTrue(MessageWords.split("the dentist see you at 4", names: names) == ("dentist", "see you at 4"))
        // No contact named: a separator he typed ends the name, or else the first word is the name.
        XCTAssertTrue(MessageWords.split("Zed Lee, hello there", names: []) == ("Zed Lee", "hello there"))
        XCTAssertTrue(MessageWords.split("Zed hello", names: []) == ("Zed", "hello"))
        let nameOnly = MessageWords.split("Rahul", names: names)
        XCTAssertEqual(nameOnly.who, "Rahul")
        XCTAssertNil(nameOnly.text)
    }

    func testHisWordsAreKeptExactly() throws {
        let said = "WhatsApp Rahul Verma   I\u{2019}m running LATE, sorry!!  \u{1F605} "
        guard case .send(_, _, let rest) = try XCTUnwrap(MessageWords.command(said)) else {
            return XCTFail("Not a send")
        }
        let split = MessageWords.split(rest, names: ["Rahul Verma"])
        XCTAssertEqual(split.who, "Rahul Verma")
        XCTAssertEqual(split.text, "I\u{2019}m running LATE, sorry!!  \u{1F605}")
        XCTAssertEqual(MessageWords.verbatim("\"see you at 7\""), "see you at 7")
        XCTAssertEqual(MessageWords.verbatim("'Rahul's here'"), "'Rahul's here'")
    }

    func testTheWaMeLinkCarriesTheWordsEncodedAndRoundTrips() throws {
        let text = "I'm late & 50% done? #1+1 \u{1F605}"
        let url = try XCTUnwrap(WhatsAppLink.url(number: "15559876543", text: text))
        XCTAssertTrue(url.absoluteString.hasPrefix("https://wa.me/15559876543?text=I%27m%20late%20%26%2050%25%20done%3F%20%231%2B1%20%F0%9F%98%85"),
                      url.absoluteString)
        let decoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "text" }?.value
        XCTAssertEqual(decoded, text)
        XCTAssertNil(WhatsAppLink.url(number: "123", text: "hi"), "Too short to be a number")
    }

    func testNumbersAreNormalisedToInternationalForm() {
        XCTAssertEqual(InternationalNumber.digits("+91 98765 43210", region: "US"), "919876543210")
        XCTAssertEqual(InternationalNumber.digits("98765 43210", region: "IN"), "919876543210")
        XCTAssertEqual(InternationalNumber.digits("098765 43210", region: "IN"), "919876543210")
        XCTAssertEqual(InternationalNumber.digits("(555) 987-6543", region: "US"), "15559876543")
        XCTAssertEqual(InternationalNumber.digits("1 555 987 6543", region: "US"), "15559876543")
        XCTAssertEqual(InternationalNumber.digits("0044 20 7946 0000", region: "IN"), "442079460000")
        XCTAssertEqual(InternationalNumber.digits("07700 900123", region: "GB"), "447700900123")
        XCTAssertEqual(InternationalNumber.digits("06 1234 5678", region: "IT"), "390612345678")
        XCTAssertNil(InternationalNumber.digits("5559876543", region: nil), "No region, no country code guessed")
        XCTAssertEqual(InternationalNumber.region(of: Locale(identifier: "en_IN")), "IN")
    }
}

/// Sending inside the running conversation, against a fake Contacts: WhatsApp and the composer
/// opened with his words, the several-matches question, no match, apps missing, and follow-ups.
@MainActor
final class MessageConversationTests: XCTestCase {
    private let reminderState = ReminderConversationState()
    private let contactState = ContactConversationState()
    private let messageState = MessageConversationState()

    private static let people = [
        SavedContact(id: "a", givenName: "Rahul", familyName: "Verma", phones: [ContactPhone("5559876543", label: "mobile")]),
        SavedContact(id: "b", givenName: "Rahul", familyName: "Mehta", phones: [ContactPhone("+919876543210", label: "mobile")]),
        SavedContact(id: "c", givenName: "Mom", phones: [ContactPhone("5551112222", label: "mobile"),
                                                         ContactPhone("5553334444", label: "work")]),
        SavedContact(id: "d", givenName: "Priya", familyName: "Shah", phones: [ContactPhone("+447700900123", label: "mobile")]),
        SavedContact(id: "e", givenName: "Bina", familyName: "Shah", emails: ["bina@example.com"]),
    ]

    private func session(_ store: MemoryContactStore? = nil,
                         apps: EveryMessageApp = EveryMessageApp()) -> AideSession {
        AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            reminderState: reminderState,
            contactStore: store ?? MemoryContactStore(Self.people),
            contactState: contactState,
            messageState: messageState,
            messageApps: apps
        ))
    }

    func testWhatsAppOpensTheOfficialLinkWithHisWordsShownFirst() async throws {
        let aide = session()
        XCTAssertTrue(aide.answersWithoutModel("WhatsApp Rahul Verma I'm running late"))
        let reply = await aide.reply(to: "WhatsApp Rahul Verma I'm running late")
        XCTAssertEqual(reply.text, "WhatsApp to Rahul Verma (+15559876543):\n\nI'm running late\n\nOpening WhatsApp with this filled in. Tap send there.")
        let send = try XCTUnwrap(reply.messageSend)
        XCTAssertEqual(send.channel, .whatsApp)
        XCTAssertEqual(send.text, "I'm running late")
        XCTAssertEqual(send.link?.absoluteString, "https://wa.me/15559876543?text=I%27m%20running%20late")
        XCTAssertEqual(reply.spoken, "Opening WhatsApp for Rahul Verma. Tap send there.")
        XCTAssertEqual(reminderState.topic, "messages")
    }

    func testTextOpensTheComposerWithTheRecipientAndHisWords() async throws {
        let aide = session()
        let reply = await aide.reply(to: "text Priya see you at 7, bring the cake!")
        let send = try XCTUnwrap(reply.messageSend)
        XCTAssertEqual(send.channel, .messages)
        XCTAssertEqual(send.number, "+447700900123")
        XCTAssertEqual(send.text, "see you at 7, bring the cake!")
        XCTAssertNil(send.link)
        XCTAssertTrue(reply.text.contains("\n\nsee you at 7, bring the cake!\n\n"), reply.text)
    }

    func testSeveralMatchesAskOneShortQuestionWithTappableChoices() async throws {
        let aide = session()
        let question = await aide.reply(to: "WhatsApp Rahul I'm running late")
        XCTAssertEqual(question.text, "Which Rahul?")
        XCTAssertNil(question.messageSend, "Nothing opens until he picks")
        XCTAssertEqual(question.messageChoices.map(\.title),
                       ["Rahul Verma, mobile 5559876543", "Rahul Mehta, mobile +919876543210"])

        let picked = await aide.choose(question.messageChoices[1])
        let send = try XCTUnwrap(picked.messageSend)
        XCTAssertEqual(send.name, "Rahul Mehta")
        XCTAssertEqual(send.link?.absoluteString, "https://wa.me/919876543210?text=I%27m%20running%20late")
        XCTAssertEqual(send.text, "I'm running late")
    }

    func testSeveralNumbersAreAskedAboutAndCanBeAnsweredInWords() async throws {
        let aide = session()
        let question = await aide.reply(to: "text mom I'll call later")
        XCTAssertEqual(question.text, "Which number for Mom?")
        XCTAssertEqual(question.messageChoices.map(\.title), ["mobile 5551112222", "work 5553334444"])
        let answered = await aide.reply(to: "the work one")
        let send = try XCTUnwrap(answered.messageSend)
        XCTAssertEqual(send.number, "5553334444")
        XCTAssertEqual(send.text, "I'll call later")

        _ = await aide.reply(to: "text mom hello")
        let second = await aide.reply(to: "the second one")
        XCTAssertEqual(second.messageSend?.number, "5553334444")
    }

    func testNoMatchSaysSoAndOffersToSave() async {
        let aide = session()
        let reply = await aide.reply(to: "text Zed hello")
        XCTAssertEqual(reply.text, "No contact matches \"Zed\", so nothing was opened. To save one, say \"save Zed\" and the number.")
        XCTAssertNil(reply.messageSend)
        let noNumber = await aide.reply(to: "text Bina hello")
        XCTAssertEqual(noNumber.text, "Bina Shah has no phone number saved, so there is nowhere to send it.")
    }

    func testAMissingAppIsSaidAndNothingOpens() async {
        let noWhatsApp = session(apps: EveryMessageApp(whatsApp: false, text: true))
        let reply = await noWhatsApp.reply(to: "WhatsApp Priya hi")
        XCTAssertTrue(reply.text.hasPrefix("WhatsApp isn't installed on this iPhone, so nothing was opened."), reply.text)
        XCTAssertNil(reply.messageSend)

        let noTexts = session(apps: EveryMessageApp(whatsApp: true, text: false))
        let text = await noTexts.reply(to: "text Priya hi")
        XCTAssertEqual(text.text, "This iPhone can't send texts right now, so nothing was opened.")
        XCTAssertNil(text.messageSend)
    }

    func testMissingWordsAreAskedForAndTakenAsSaid() async throws {
        let aide = session()
        let ask = await aide.reply(to: "WhatsApp Priya")
        XCTAssertEqual(ask.text, "What should the WhatsApp message to Priya Shah say?")
        let reply = await aide.reply(to: "Running 10 mins late today, sorry")
        XCTAssertEqual(reply.messageSend?.text, "Running 10 mins late today, sorry")
        XCTAssertEqual(reply.messageSend?.name, "Priya Shah")
    }

    func testSendItToSomeoneElseUsesTheSameWordsAndTheSummaryCarriesThem() async throws {
        let aide = session()
        _ = await aide.reply(to: "WhatsApp Rahul Verma I'm running late")
        let summary = ConversationSummary.text(reminderState, now: TestClock.now, calendar: TestClock.calendar,
                                               locale: TestClock.locale, messages: messageState) ?? ""
        XCTAssertTrue(summary.contains("The message last opened (\"it\" while the topic is messages): WhatsApp to Rahul Verma: \"I'm running late\"."), summary)

        let again = await aide.reply(to: "send it to Priya too")
        let send = try XCTUnwrap(again.messageSend)
        XCTAssertEqual(send.name, "Priya Shah")
        XCTAssertEqual(send.channel, .whatsApp)
        XCTAssertEqual(send.text, "I'm running late")
        XCTAssertEqual(send.link?.absoluteString, "https://wa.me/447700900123?text=I%27m%20running%20late")
    }

    func testTheModelsToolSendsOnlyHisOwnWords() async throws {
        let desk = MessageDesk(store: MemoryContactStore(Self.people), contactState: contactState, state: messageState,
                               apps: EveryMessageApp(), region: "US")
        let tool = SendMessageTool(desk: desk, board: ToolReplyBoard())
        messageState.beginTurn(message: "could you tell Rahul Verma on WhatsApp that I'm running late")
        let reworded = await tool.perform(to: "Rahul Verma", app: "whatsapp", words: "I am running late")
        XCTAssertEqual(reworded.text, SendMessageTool.notHisWords)
        XCTAssertNil(reworded.send)
        let exact = await tool.perform(to: "Rahul Verma", app: "whatsapp", words: "I'm running late")
        XCTAssertEqual(exact.send?.text, "I'm running late")
    }

    func testMessagesRouteToTheirToolAndNeverToTheWeb() {
        XCTAssertEqual(ToolRouter.domains(for: "WhatsApp Rahul I'm running late"), [.messages])
        XCTAssertEqual(ToolRouter.domains(for: "send it to Priya too"), [.messages])
        XCTAssertFalse(ToolDomain.all.contains(.messages), "Messages take room only when named")
        XCTAssertNil(ToolRouter.webQuestion(in: "what is WhatsApp's number for Rahul"))
    }

    func testFromTheActionButtonFridayOpensForTheMessage() async throws {
        let suite = "MessagesTests-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let chat = ChatViewModel(session: session(), preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                                 speaker: RecordingSpeaker(), inbox: MemoryChatInbox())
        let outcome = await chat.ask("WhatsApp Rahul Verma I'm running late")
        guard case .needsApp(let shown, let spoken) = outcome else {
            return XCTFail("Expected Friday to open, got \(outcome)")
        }
        XCTAssertTrue(shown.contains("I'm running late"), shown)
        XCTAssertEqual(AskFridayPlan.step(for: outcome), .openForMessage(dialog: spoken, shown: shown))
        XCTAssertEqual(chat.pendingSend?.text, "I'm running late", "Opened by the chat once Friday is in front")
        XCTAssertEqual(chat.takePendingSend()?.name, "Rahul Verma")
        XCTAssertNil(chat.pendingSend)
    }
}
