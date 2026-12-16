import XCTest
@testable import Aide

/// The online understanding: what may leave the phone, the checks on what comes back, the order
/// the models are tried in, the request Workers AI is sent, and the gate that decides when the
/// rules only half understood.
@MainActor
final class OnlineUnderstandingTests: XCTestCase {
    private var calendar: Calendar { ScenarioWorld.calendar }
    /// Tue 15 Dec 2026 10:00 in India, the catalogue's clock.
    private var now: Date { ScenarioWorld.date(ScenarioWorld.defaultClock)! }
    private let credentials = OnlineCredentials(accountID: "0123456789abcdef0123456789abcdef", token: "test-token-not-a-real-one")

    // MARK: Masking

    func testLongDigitRunsPhoneNumbersCardsAndPANAreMasked() {
        let mask = OnlineMask.mask("save plumber ramesh 98765 43210")
        XCTAssertEqual(mask.text, "save plumber ramesh [N1]")
        XCTAssertEqual(mask.restore("[N1]"), "98765 43210")

        let several = OnlineMask.mask("card 4111 1111 1111 1111, aadhaar 2345-6789-0123, pan ABCDE1234F, call +91 98765 43210, code 445566")
        XCTAssertEqual(several.text, "card [N1], aadhaar [N2], pan [N3], call [N4], code [N5]")
        XCTAssertNil(several.text.replacingOccurrences(of: "\\[N[0-9]+\\]", with: "", options: .regularExpression)
                        .rangeOfCharacter(from: .decimalDigits), "digits left: \(several.text)")
        XCTAssertEqual(several.restore("pan is N3"), "pan is ABCDE1234F")
    }

    func testAccountNumbersAfterALabelAreMaskedEvenWhenShort() {
        XCTAssertEqual(OnlineMask.mask("transfer to a/c no 12345").text, "transfer to a/c no [N1]")
    }

    func testShortNumbersAndTimesStay() {
        let mask = OnlineMask.mask("remind me at 7:30 pm on 30th to pay 2500 for flat B2 pillar 14")
        XCTAssertEqual(mask.text, "remind me at 7:30 pm on 30th to pay 2500 for flat B2 pillar 14")
        XCTAssertTrue(mask.originals.isEmpty)
    }

    // MARK: Checking the answer

    func testAValidAnswerIsReadWithItsNumbersPutBack() {
        let mask = OnlineMask.mask("save plumber ramesh 98765 43210")
        let answer = OnlinePrompt.validate("```json\n{\"intent\": \"contact.save\", \"slots\": {\"name\": \"Ramesh\", \"phone\": \"[N1]\"}}\n```",
                                           mask: mask, calendar: calendar)
        XCTAssertEqual(answer, OnlineAnswer(intent: .contactSave, slots: ["name": "Ramesh", "phone": "98765 43210"]))
    }

    func testAnswersThatDoNotCheckOutAreThrownAway() {
        let mask = OnlineMask.mask("anything")
        let bad = [
            "not json at all",
            "{\"intent\": \"unclear\", \"slots\": {}}",
            "{\"intent\": \"reminder.teleport\", \"slots\": {}}",
            "{\"intent\": \"note.save\", \"slots\": {}}",
            "{\"intent\": \"note.save\", \"slots\": {\"colour\": \"blue\"}}",
            "{\"intent\": \"reminder.create\", \"slots\": {\"title\": \"gym\", \"due\": \"tomorrow-ish\"}}",
            "{\"intent\": \"reminder.create\", \"slots\": {\"title\": \"gym\", \"repeat\": \"fortnightly\"}}",
            "{\"intent\": \"message.send\", \"slots\": {\"to\": \"neha\", \"app\": \"telegram\"}}",
            "{\"intent\": \"reminder.move\", \"slots\": {\"newTime\": \"quarter past\"}}",
            "{\"intent\": \"contact.save\", \"slots\": {\"name\": \"raju\", \"phone\": \"[N7]\"}}",
        ]
        for content in bad {
            XCTAssertNil(OnlinePrompt.validate(content, mask: mask, calendar: calendar), content)
        }
    }

    func testChoicesAreReadWithoutRegardToCaseAndNumbersAsText() {
        let answer = OnlinePrompt.validate("{\"intent\": \"reminder.delete\", \"slots\": {\"position\": 1}}",
                                           mask: OnlineMask.mask("delete the first"), calendar: calendar)
        XCTAssertEqual(answer?.slot("position"), "1")
        let send = OnlinePrompt.validate("{\"intent\": \"message.send\", \"slots\": {\"to\": \"Neha\", \"app\": \"WhatsApp\", \"words\": \"reaching in 10 min\"}}",
                                         mask: OnlineMask.mask("whatsapp neha"), calendar: calendar)
        XCTAssertEqual(send?.slot("app"), "whatsapp")
    }

    // MARK: Carrying it out

    func testAReminderOnThe30thEachMonthIsMadeAtNineNotMidnight() throws {
        let answer = OnlineAnswer(intent: .reminderCreate, slots: ["title": "Send salary slip", "due": "2026-12-30T00:00", "repeat": "monthly"])
        let action = OnlineAction.from(answer, now: now, calendar: calendar, ownerMessage: "Add a reminder to send salary slip on 30th each month")
        guard case .createReminder(let plan)? = action else { return XCTFail("\(String(describing: action))") }
        XCTAssertEqual(ScenarioWorld.dueText(plan.due), "2026-12-30T09:00")
        XCTAssertEqual(plan.repeats, .monthly(day: 30))
    }

    func testAReminderInThePastIsNotMade() {
        let answer = OnlineAnswer(intent: .reminderCreate, slots: ["title": "gym", "due": "2026-12-14T07:00"])
        XCTAssertNil(OnlineAction.from(answer, now: now, calendar: calendar, ownerMessage: "gym"))
    }

    func testAReminderWithNoDayAsksLikeAnyOther() {
        let answer = OnlineAnswer(intent: .reminderCreate, slots: ["title": "send salary"])
        XCTAssertEqual(OnlineAction.from(answer, now: now, calendar: calendar, ownerMessage: "x"), .askReminder("remind me to send salary"))
    }

    func testMailIsPutInWordsTheMailReaderReads() {
        func mail(_ intent: OnlineIntent, _ slots: [String: String] = [:]) -> OnlineAction? {
            OnlineAction.from(OnlineAnswer(intent: intent, slots: slots), now: now, calendar: calendar, ownerMessage: "x")
        }
        XCTAssertEqual(mail(.mailBills), .mail("check my card bills"))
        XCTAssertEqual(MailWords.request("check my card bills"), .bills)
        XCTAssertEqual(mail(.mailSummary), .mail("what did i miss"))
        XCTAssertEqual(MailWords.request("what did i miss"), .summary(account: nil))
        XCTAssertEqual(mail(.mailSearch, ["from": "amazon"]), .mail("mails from amazon"))
        XCTAssertEqual(MailWords.request("mails from amazon"), .search(MailSearch(from: "amazon")))
        XCTAssertEqual(mail(.mailCleanup, ["from": "swiggy", "olderThan": "3 months"]), .mail("trash all swiggy mails older than 3 months"))
        XCTAssertNotNil(MailCleanupWords.request("trash all swiggy mails older than 3 months"))
        XCTAssertNil(mail(.mailCleanup, ["olderThan": "3 months"]), "a cleanup with no sender is not guessed")
    }

    // MARK: The models, in order

    func testGemmaFirstThenScoutOnAnErrorThenNothing() async {
        let creds = credentials
        let caller = FakeOnlineCaller(["gemma": .fail, "scout": .say("{\"intent\": \"news\", \"slots\": {\"topic\": \"budget\"}}")])
        let brain = OnlineBrain(credentials: { creds }, caller: caller, limits: .standard)
        let answer = await brain.understand("any news on budget", now: now, calendar: calendar)
        XCTAssertEqual(answer, OnlineAnswer(intent: .news, slots: ["topic": "budget"]))
        XCTAssertEqual(brain.log.models, [OnlineBrain.firstModel, OnlineBrain.secondModel])

        let neither = OnlineBrain(credentials: { creds }, caller: FakeOnlineCaller(["gemma": .fail, "scout": .say("nope")]))
        let none = await neither.understand("any news on budget", now: now, calendar: calendar)
        XCTAssertNil(none)
    }

    func testAnInvalidFirstAnswerTriesTheSecondOnce() async {
        let creds = credentials
        let caller = FakeOnlineCaller(["gemma": .say("{\"intent\": \"unclear\"}"), "scout": .say("{\"intent\": \"mail.bills\", \"slots\": {}}")])
        let brain = OnlineBrain(credentials: { creds }, caller: caller)
        let answer = await brain.understand("credit card bills in my mail?", now: now, calendar: calendar)
        XCTAssertEqual(answer?.intent, .mailBills)
        XCTAssertEqual(caller.calls, 2)
    }

    func testASlowFirstModelIsStoppedAndTheSecondGetsOnlyTheTimeLeft() async {
        let creds = credentials
        let caller = FakeOnlineCaller(["gemma": .hang, "scout": .hang])
        let limits = OnlineLimits(first: .milliseconds(200), total: .milliseconds(500), least: .milliseconds(50))
        let brain = OnlineBrain(credentials: { creds }, caller: caller, limits: limits)
        let clock = ContinuousClock()
        let start = clock.now
        let answer = await brain.understand("anything", now: now, calendar: calendar)
        let took = start.duration(to: clock.now)
        XCTAssertNil(answer)
        XCTAssertEqual(brain.log.models, [OnlineBrain.firstModel, OnlineBrain.secondModel])
        XCTAssertLessThan(took, .milliseconds(1500), "the whole wait is bounded by the total budget")
    }

    func testNothingIsSentWithoutBothDetails() async {
        let caller = FakeOnlineCaller([:])
        let brain = OnlineBrain(credentials: { nil }, caller: caller)
        XCTAssertFalse(brain.isConfigured)
        let answer = await brain.understand("anything", now: now, calendar: calendar)
        XCTAssertNil(answer)
        XCTAssertEqual(caller.calls, 0)
        XCTAssertNil(brain.log.words)

        let secrets = MemoryMailSecrets()
        let keychain = OnlineKeychain(secrets: secrets)
        keychain.setAccountID("0123456789abcdef0123456789abcdef")
        XCTAssertNil(keychain.credentials, "an account id alone sends nothing")
        keychain.setToken("abcdefghijklmnopqrstuvwxyz0123")
        XCTAssertEqual(keychain.credentials?.token, "abcdefghijklmnopqrstuvwxyz0123")
        XCTAssertEqual(OnlineKeychain.masked(keychain.token), "••••••••0123")
        keychain.clear()
        XCTAssertNil(keychain.credentials)
    }

    func testOnlyTheMaskedWordsTheIntentListAndTheClockAreSent() async {
        let creds = credentials
        let caller = FakeOnlineCaller(["gemma": .say("{\"intent\": \"contact.save\", \"slots\": {\"name\": \"ramesh\", \"phone\": \"[N1]\"}}")])
        let brain = OnlineBrain(credentials: { creds }, caller: caller)
        let answer = await brain.understand("save plumber ramesh 98765 43210", now: now, calendar: calendar)
        XCTAssertEqual(answer?.slot("phone"), "98765 43210")
        XCTAssertEqual(brain.log.words, "save plumber ramesh [N1]")
        XCTAssertEqual(caller.lastUser, "Now: Tue 2026-12-15 10:00\nRequest: save plumber ramesh [N1]")
        XCTAssertFalse(caller.lastUser.contains("98765"))
        XCTAssertTrue(caller.lastSystem.contains("- reminder.create {title, due, repeat}"))
    }

    func testEarlierTurnsAreSentMaskedForAFollowUp() async {
        let creds = credentials
        let caller = FakeOnlineCaller(["gemma": .say("{\"intent\": \"reminder.move\", \"slots\": {\"newTime\": \"09:00\"}}")])
        let brain = OnlineBrain(credentials: { creds }, caller: caller)
        _ = await brain.understand("Change its time to 9 AM", earlier: ["Owner: call 98765 43210 on 30th", "Friday: Added it."],
                                   now: now, calendar: calendar)
        XCTAssertEqual(caller.lastUser, "Now: Tue 2026-12-15 10:00\nEarlier:\nOwner: call [number] on 30th\nFriday: Added it.\nRequest: Change its time to 9 AM")
    }

    // MARK: Workers AI

    func testTheWorkersAIRequestForGemmaHasThinkingOffAndTemperatureZero() throws {
        let request = try CloudflareWorkersAI.request(model: OnlineBrain.firstModel, system: "S", user: "U", credentials: credentials)
        XCTAssertEqual(request.url?.absoluteString,
                       "https://api.cloudflare.com/client/v4/accounts/0123456789abcdef0123456789abcdef/ai/run/@cf/google/gemma-4-26b-a4b-it")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token-not-a-real-one")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["temperature"] as? Int, 0)
        XCTAssertEqual((body["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool, false)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])

        let scout = try CloudflareWorkersAI.request(model: OnlineBrain.secondModel, system: "S", user: "U", credentials: credentials)
        XCTAssertTrue(scout.url?.absoluteString.hasSuffix("/ai/run/@cf/meta/llama-4-scout-17b-16e-instruct") ?? false)
        let scoutBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(scout.httpBody)) as? [String: Any])
        XCTAssertNil(scoutBody["chat_template_kwargs"])
        XCTAssertThrowsError(try CloudflareWorkersAI.request(model: OnlineBrain.firstModel, system: "S", user: "U",
                                                             credentials: OnlineCredentials(accountID: "../evil", token: "x")))
    }

    func testBothAnswerShapesAreRead() {
        let classic = Data("{\"result\": {\"response\": \"{\\\"intent\\\": \\\"news\\\"}\"}, \"success\": true}".utf8)
        XCTAssertEqual(CloudflareWorkersAI.content(classic), "{\"intent\": \"news\"}")
        let openAI = Data("{\"result\": {\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": \"{}\"}}]}}".utf8)
        XCTAssertEqual(CloudflareWorkersAI.content(openAI), "{}")
        let object = Data("{\"result\": {\"response\": {\"intent\": \"news\"}}}".utf8)
        XCTAssertEqual(OnlinePrompt.jsonObject(in: CloudflareWorkersAI.content(object) ?? "")?["intent"] as? String, "news")
        XCTAssertNil(CloudflareWorkersAI.content(Data("oops".utf8)))
    }

    // MARK: The gate

    func testARuleThatOnlyHalfMatchesGoesOnline() {
        XCTAssertTrue(OnlineGate.halfUnderstood("can you check if any of credit card bill that I have not paid in emails?"))
        XCTAssertTrue(OnlineGate.halfUnderstood("is my pan card in my mail"))
        // Clearly one area, or led by a command that says which.
        XCTAssertFalse(OnlineGate.halfUnderstood("Add a reminder for 30th to pay credit card bill"))
        XCTAssertFalse(OnlineGate.halfUnderstood("remind me to pay credit card bill tomorrow at 9am"))
        XCTAssertFalse(OnlineGate.halfUnderstood("hey remind me to pay credit card bill tomorrow at 9am"))
        XCTAssertFalse(OnlineGate.halfUnderstood("can you remind me to pay my HDFC card bill on 18th"))
        XCTAssertFalse(OnlineGate.halfUnderstood("Friday, please set a reminder to renew the passport"))
        XCTAssertFalse(OnlineGate.halfUnderstood("move today's screenshots to Screenshots album"))
        XCTAssertFalse(OnlineGate.halfUnderstood("did amazon mail me"))
        XCTAssertFalse(OnlineGate.halfUnderstood("show brother's PAN card"))
        XCTAssertFalse(OnlineGate.halfUnderstood("note: car parked at B2 pillar 14"))
    }

    func testFollowUpsAreToldApart() {
        XCTAssertTrue(OnlineGate.isFollowUp("Change its time to 9 AM"))
        XCTAssertTrue(OnlineGate.isFollowUp("Can you delete this?"))
        XCTAssertTrue(OnlineGate.isFollowUp("what about tomorrow"))
        XCTAssertFalse(OnlineGate.isFollowUp("tmrw 7am gym"))
    }
}

/// A stand-in for Workers AI: each model says something, fails, or never answers.
private final class FakeOnlineCaller: OnlineModelCalling, @unchecked Sendable {
    enum Behaviour {
        case say(String)
        case fail
        case hang
    }

    private let lock = NSLock()
    private let script: [String: Behaviour]
    private var _calls = 0
    private var _lastUser = ""
    private var _lastSystem = ""

    /// Keys "gemma" and "scout".
    init(_ script: [String: Behaviour]) {
        self.script = script
    }

    var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }
    var lastUser: String { lock.lock(); defer { lock.unlock() }; return _lastUser }
    var lastSystem: String { lock.lock(); defer { lock.unlock() }; return _lastSystem }

    struct Failed: Error {}

    func answer(model: String, system: String, user: String, credentials: OnlineCredentials) async throws -> String {
        lock.lock()
        _calls += 1
        _lastUser = user
        _lastSystem = system
        let behaviour = script[model == OnlineBrain.firstModel ? "gemma" : "scout"] ?? .fail
        lock.unlock()
        switch behaviour {
        case .say(let words): return words
        case .fail: throw Failed()
        case .hang:
            try await Task.sleep(for: .seconds(30))
            throw Failed()
        }
    }
}
