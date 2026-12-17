import XCTest
@testable import Aide

/// Gmail in Friday, against a made-up mailbox: sign-in pieces, the Gmail search, the facts read
/// from a message, the summary, search and open, sending only on Yes, the digests and the morning
/// notice. No real mail, address or token anywhere.
final class MailSignInTests: XCTestCase {
    private let clientID = "1234567890-abcdef.apps.googleusercontent.com"

    func testTheCallbackSchemeIsTheReversedClientID() {
        XCTAssertEqual(GoogleOAuth.callbackScheme(clientID: clientID), "com.googleusercontent.apps.1234567890-abcdef")
        XCTAssertEqual(GoogleOAuth.redirectURI(clientID: clientID), "com.googleusercontent.apps.1234567890-abcdef:/oauth2redirect")
        XCTAssertTrue(GoogleOAuth.isClientID(clientID))
        XCTAssertTrue(GoogleOAuth.isClientID("  " + clientID + "\n"))
        XCTAssertFalse(GoogleOAuth.isClientID("not a client id"))
        XCTAssertFalse(GoogleOAuth.isClientID("1234.apps.example.com"))
    }

    func testPKCEUsesS256OfTheVerifier() {
        // Worked separately: SHA-256 of the verifier, base64url without padding.
        XCTAssertEqual(GoogleOAuth.challenge(for: "dBjftJeZ4CVP-mJ92K9qN6qO9sBdz2u4ITeYcDHFG3c"),
                       "i2lPCYo_Uy6tSh4hMQkjyMQZaec3mUzECfvPnHQ0A3Q")
        let verifier = GoogleOAuth.makeVerifier()
        XCTAssertTrue((43...128).contains(verifier.count), "\(verifier.count)")
        XCTAssertNil(verifier.range(of: "[^A-Za-z0-9_-]", options: .regularExpression))
        XCTAssertNotEqual(verifier, GoogleOAuth.makeVerifier())
    }

    func testTheAuthorizationRequestHasPKCEAndNoSecret() throws {
        let url = GoogleOAuth.authorizationURL(clientID: clientID, challenge: "abc", state: "s1", loginHint: "first@example.com")
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(url.host, "accounts.google.com")
        XCTAssertEqual(value("response_type"), "code")
        XCTAssertEqual(value("code_challenge"), "abc")
        XCTAssertEqual(value("code_challenge_method"), "S256")
        XCTAssertEqual(value("redirect_uri"), "com.googleusercontent.apps.1234567890-abcdef:/oauth2redirect")
        XCTAssertEqual(value("login_hint"), "first@example.com")
        XCTAssertEqual(value("scope"), "https://www.googleapis.com/auth/gmail.readonly https://www.googleapis.com/auth/gmail.modify")
        XCTAssertNil(value("client_secret"))
    }

    func testTheCallbackIsCheckedBeforeItsCodeIsUsed() throws {
        let good = URL(string: "com.googleusercontent.apps.1-a:/oauth2redirect?state=s1&code=xyz")!
        XCTAssertEqual(try GoogleOAuth.code(from: good, state: "s1"), "xyz")
        let wrongState = URL(string: "com.googleusercontent.apps.1-a:/oauth2redirect?state=other&code=xyz")!
        XCTAssertThrowsError(try GoogleOAuth.code(from: wrongState, state: "s1"))
        let denied = URL(string: "com.googleusercontent.apps.1-a:/oauth2redirect?error=access_denied&state=s1")!
        XCTAssertThrowsError(try GoogleOAuth.code(from: denied, state: "s1"))
    }

    func testTokensAndAccountsLiveInTheKeychainAndSignOutEverywhereKeepsTheClientID() {
        let keychain = MailKeychain(secrets: MemoryMailSecrets())
        keychain.setClientID("  \(clientID) ")
        XCTAssertEqual(keychain.clientID, clientID)
        keychain.signedIn("first@example.com", refreshToken: "r1")
        keychain.signedIn("second@example.com", refreshToken: "r2")
        XCTAssertEqual(keychain.accounts.map(\.address), ["first@example.com", "second@example.com"])
        XCTAssertEqual(keychain.refreshToken("first@example.com"), "r1")

        keychain.markSignedOut("first@example.com")
        XCTAssertEqual(keychain.accounts.first?.needsSignIn, true)
        keychain.signedIn("first@example.com", refreshToken: "r3")
        XCTAssertEqual(keychain.accounts.first?.needsSignIn, false, "Signing in again clears it")
        XCTAssertEqual(keychain.accounts.count, 2)

        keychain.remove("second@example.com")
        XCTAssertEqual(keychain.accounts.map(\.address), ["first@example.com"])
        XCTAssertNil(keychain.refreshToken("second@example.com"))

        keychain.removeAllAccounts()
        XCTAssertTrue(keychain.accounts.isEmpty)
        XCTAssertNil(keychain.refreshToken("first@example.com"))
        XCTAssertEqual(keychain.clientID, clientID)
    }
}

final class GmailQueryTests: XCTestCase {
    func testAQueryIsWrittenAsGmailSearch() {
        let after = Date(timeIntervalSince1970: 1_765_800_000)
        XCTAssertEqual(GmailQuery.q(MailQuery(after: after, inboxOnly: true, bulk: .exclude)),
                       "in:inbox -category:promotions -category:social after:1765800000")
        XCTAssertEqual(GmailQuery.q(MailQuery(after: after, inboxOnly: true, bulk: .only)),
                       "in:inbox {category:promotions category:social} after:1765800000")
        XCTAssertEqual(GmailQuery.q(MailQuery(from: "hdfc", words: ["uber", "receipt"])), "from:(hdfc) uber receipt")
        XCTAssertEqual(GmailQuery.q(MailQuery(words: ["card"], anyWords: ["statement", "amount due"])),
                       "card {statement \"amount due\"}")
    }

    func testAnEmailToSendIsPlainTextBase64URL() throws {
        let raw = GmailQuery.raw(from: "first@example.com", to: "rahul@example.com", subject: "Running late", body: "I'll be late.")
        XCTAssertNil(raw.range(of: "[+/=]", options: .regularExpression))
        let text = try XCTUnwrap(GmailService.decodeBase64URL(raw))
        XCTAssertTrue(text.contains("To: rahul@example.com\r\n"))
        XCTAssertTrue(text.contains("Subject: Running late\r\n"))
        XCTAssertTrue(text.contains("Content-Type: text/plain; charset=UTF-8"))
        XCTAssertTrue(text.hasSuffix("\r\n\r\nI'll be late."))
    }

    func testAnHTMLBodyIsShownAsText() {
        let html = "<html><style>p{}</style><p>Hello &amp; welcome</p><p>Total: &#8377;500</p></html>"
        XCTAssertEqual(GmailService.stripped(html), "Hello & welcome\nTotal: ₹500")
    }
}

final class MailFactsTests: XCTestCase {
    private func message(_ subject: String, snippet: String = "", from: String = "Someone <someone@example.com>",
                         labels: [String] = ["INBOX"]) -> MailMessage {
        let sender = MailFacts.sender(from)
        return MailMessage(id: "x", account: "first@example.com", fromName: sender.name, fromAddress: sender.address,
                           subject: subject, snippet: snippet, date: TestClock.now, labels: labels)
    }

    func testTheSenderIsReadFromTheHeader() {
        XCTAssertTrue(MailFacts.sender("\"HDFC Bank\" <alerts@bank.example>") == ("HDFC Bank", "alerts@bank.example"))
        XCTAssertTrue(MailFacts.sender("rahul@example.com") == ("", "rahul@example.com"))
        XCTAssertEqual(message("Hi", from: "rahul@example.com").sender, "rahul")
    }

    func testAmountsDatesAndCardsAreCopiedFromTheMessage() {
        let text = "Statement for card ending 4321. Total amount due ₹12,340, payment due 5 Jan 2027."
        XCTAssertEqual(MailFacts.amounts(text), ["₹12,340"])
        XCTAssertEqual(MailFacts.dueDate(text), "5 Jan 2027")
        XCTAssertEqual(MailFacts.cardEnding(text), "4321")
        XCTAssertEqual(MailFacts.cardEnding("Card XX9876 statement"), "9876")
        XCTAssertNil(MailFacts.cardEnding("Your statement is ready. Total amount due ₹8,200 by 10 Jan."))
        XCTAssertEqual(MailFacts.dueDate("Please pay by Jan 10, 2027"), "Jan 10, 2027")
        XCTAssertEqual(MailFacts.decoded("don&#39;t &amp; &#x20B9;5"), "don't & ₹5")
    }

    func testTheDigestLineAddsOnlyCheckedFacts() {
        let line = MailFacts.line(subject: "Your credit card statement is ready",
                                  snippet: "Total amount due ₹12,340, payment due 5 Jan 2027.")
        XCTAssertEqual(line, "Your credit card statement is ready - due 5 Jan 2027, ₹12,340")
        XCTAssertTrue(MailFacts.checked(line, against: "Your credit card statement is ready Total amount due ₹12,340, payment due 5 Jan 2027."))
        XCTAssertFalse(MailFacts.checked("due 6 Jan, ₹12,340", against: "payment due 5 Jan, ₹12,340"))
    }

    func testPromotionsAndSocialNeverNeedHim() {
        XCTAssertFalse(MailFacts.needsYou(message("Please confirm: 50% off", labels: ["INBOX", "CATEGORY_PROMOTIONS"])))
        XCTAssertFalse(MailFacts.needsYou(message("Can you see my post?", labels: ["INBOX", "CATEGORY_SOCIAL"])))
        XCTAssertTrue(MailFacts.needsYou(message("Lunch on Friday?", labels: ["INBOX", "CATEGORY_PERSONAL"])))
        XCTAssertTrue(MailFacts.needsYou(message("Flat papers", from: "Rahul <rahul@example.com>")))
        XCTAssertTrue(MailFacts.needsYou(message("Statement ready", snippet: "Payment due 5 Jan",
                                                 from: "Bank <alerts@bank.example>", labels: ["INBOX", "CATEGORY_UPDATES"])))
        XCTAssertFalse(MailFacts.needsYou(message("Your order has shipped", snippet: "Arriving Thursday.",
                                                  from: "Shop <ship@shop.example>", labels: ["INBOX", "CATEGORY_UPDATES"])))
    }
}

final class MailWordsTests: XCTestCase {
    func testSummaryRequestsAreRead() {
        for text in ["What did I miss?", "any important mail", "check mail", "check my mail", "any new emails",
                     "mail summary", "anything new in my inbox", "check my gmail"] {
            XCTAssertEqual(MailWords.request(text), .summary(account: nil), text)
        }
        XCTAssertEqual(MailWords.request("check my office gmail"), .summary(account: "office"))
        XCTAssertEqual(MailWords.request("check second mail"), .summary(account: "second"))
    }

    func testSearchesAreRead() {
        XCTAssertEqual(MailWords.request("mails from HDFC this week"), .search(MailSearch(from: "hdfc", period: .thisWeek)))
        XCTAssertEqual(MailWords.request("did amazon mail me"), .search(MailSearch(from: "amazon")))
        XCTAssertEqual(MailWords.request("show the Uber receipt"), .search(MailSearch(words: ["uber", "receipt"], openOne: true)))
        XCTAssertEqual(MailWords.request("hdfc payment done mail came?"), .search(MailSearch(words: ["hdfc", "payment"])))
        XCTAssertEqual(MailWords.request("any mail from Rahul today"), .search(MailSearch(from: "rahul", period: .today)))
        XCTAssertEqual(MailWords.request("anything about card bills"), .bills)
    }

    func testSendsAreReadInHisOwnWords() {
        XCTAssertEqual(MailWords.request("email Rahul I'll be late"), .send("Rahul I'll be late"))
        XCTAssertEqual(MailWords.request("send an email to rahul@example.com about rent: paid today"),
                       .send("rahul@example.com about rent: paid today"))
    }

    func testOtherRequestsAreNotMail() {
        for text in ["remind me to check mail at 6pm", "which reminders I missed", "save this in bills",
                     "show the screenshots from yesterday", "what's Rahul's email?", "note: mail the papers",
                     "show my notes", "email", "news", "When did we last pay the gas bill?"] {
            XCTAssertNil(MailWords.request(text), text)
        }
        // A question about a card's bill being due is about bills from mail (Documents answers it
        // from the cards' saved due days only when no mail account can be read).
        XCTAssertEqual(MailWords.request("which card bill is due this week"), .bills)
    }
}

@MainActor
final class MailConversationTests: XCTestCase {
    private func world(_ messages: [MemoryMailService.Stored] = [], accounts: [MailAccount]? = nil,
                       contacts: [SavedContact] = []) -> (AideSession, MemoryMailService, MemoryMailDigestStore) {
        let service = MemoryMailService(
            accounts: accounts ?? [MailAccount(address: "first@example.com"), MailAccount(address: "second@example.com")],
            messages: messages)
        let digests = MemoryMailDigestStore()
        var dependencies = ToolRegistry.Dependencies(reminderStore: FakeReminderStore(), calendar: TestClock.calendar,
                                                     locale: TestClock.locale, now: { TestClock.now })
        dependencies.model = ScriptedModel.call(nil)
        dependencies.mailService = service
        dependencies.mailDigests = digests
        dependencies.contactStore = MemoryContactStore(contacts, access: .full, grants: .full)
        return (AideSession(dependencies: dependencies), service, digests)
    }

    private func stored(_ id: String, account: String = "first@example.com", from: String, subject: String,
                        snippet: String = "", body: String = "", minutesAgo: Double = 60,
                        labels: [String] = ["INBOX"]) -> MemoryMailService.Stored {
        let sender = MailFacts.sender(from)
        return MemoryMailService.Stored(
            message: MailMessage(id: id, account: account, fromName: sender.name, fromAddress: sender.address,
                                 subject: subject, snippet: snippet,
                                 date: TestClock.now.addingTimeInterval(-minutesAgo * 60), labels: labels),
            body: body)
    }

    private var mailbox: [MemoryMailService.Stored] {
        [
            stored("m1", from: "Bank <alerts@bank.example>", subject: "Your credit card statement is ready",
                   snippet: "Total amount due ₹12,340, payment due 5 Jan 2027.", minutesAgo: 120,
                   labels: ["INBOX", "CATEGORY_UPDATES"]),
            stored("m2", account: "second@example.com", from: "Rahul Verma <rahul@example.com>", subject: "Lunch on Friday?",
                   snippet: "Are you free?", body: "Are you free for lunch on Friday at 1?", minutesAgo: 30,
                   labels: ["INBOX", "CATEGORY_PERSONAL"]),
            stored("m5", account: "second@example.com", from: "Rahul Verma <rahul@example.com>", subject: "Flat papers",
                   snippet: "Please sign the papers.", minutesAgo: 50, labels: ["INBOX", "CATEGORY_PERSONAL"]),
            stored("m3", from: "Deals <offers@shop.example>", subject: "50% off", minutesAgo: 20,
                   labels: ["INBOX", "CATEGORY_PROMOTIONS"]),
            stored("m4", from: "Shop <ship@shop.example>", subject: "Your order has shipped", snippet: "Arriving Thursday.",
                   minutesAgo: 200, labels: ["INBOX", "CATEGORY_UPDATES"]),
            stored("old", from: "Old <old@example.com>", subject: "Last week", minutesAgo: 60 * 24 * 3),
        ]
    }

    func testWhatDidIMissPutsNeedsYouFirstGroupedByPersonWithALinkPerMessage() async {
        let (session, _, digests) = world(mailbox)
        let reply = await session.reply(to: "what did I miss?")
        let lines = reply.text.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "In the last day - read 4 of 4 across 2 accounts.", reply.text)
        XCTAssertEqual(lines[1], "Needs you (3):")
        XCTAssertTrue(lines[2].hasPrefix("• Rahul Verma (2): Lunch on Friday?; Flat papers"), reply.text)
        XCTAssertTrue(lines[3].contains("Bank: Your credit card statement is ready - due 5 Jan 2027, ₹12,340"), reply.text)
        XCTAssertTrue(reply.text.contains("Other mail (1):\n• Shop: Your order has shipped"), reply.text)
        XCTAssertTrue(reply.text.contains("Left out: 1 promotions and social."), reply.text)
        XCTAssertFalse(reply.text.contains("50% off"))
        XCTAssertFalse(reply.text.contains("Last week"), "Older than the last day")
        XCTAssertLessThanOrEqual(reply.text.split(whereSeparator: { $0 == " " || $0 == "\n" }).count, MailSummary.wordLimit)
        XCTAssertEqual(reply.links.count, 4)
        XCTAssertEqual(reply.links.first?.url.absoluteString, "https://mail.google.com/mail/u/second@example.com/#all/m2")
        XCTAssertEqual(reply.spoken, "3 mails need you.")
        // Summarised: the digests go, and the next summary starts from now.
        XCTAssertTrue(digests.digests().isEmpty)
        XCTAssertEqual(digests.lastSummary("first@example.com"), TestClock.now)
        XCTAssertEqual(digests.lastSummary("second@example.com"), TestClock.now)
        let again = await session.reply(to: "any new mail")
        XCTAssertTrue(again.text.hasPrefix("Since 9:05"), again.text)
        XCTAssertTrue(again.text.contains("Nothing new."), again.text)
    }

    func testDigestsHoldOneLineAndNeverTheBody() async {
        let (_, _, digests) = world()
        let message = MailMessage(id: "d1", account: "first@example.com", fromName: "Rahul", fromAddress: "rahul@example.com",
                                  subject: "Flat papers", snippet: "Please sign the papers before Friday.",
                                  date: TestClock.now, labels: ["INBOX"])
        let digest = MailDigest(message, cachedAt: TestClock.now)
        XCTAssertEqual(digest.line, "Flat papers")
        digests.save([digest])
        XCTAssertFalse(String(describing: digests.digests()).contains("before Friday"))
        let eightDays = TestClock.now.addingTimeInterval(8 * 24 * 60 * 60)
        XCTAssertTrue(MailDigest.pruned([digest], now: eightDays).isEmpty)
        XCTAssertEqual(MailDigest.pruned([digest], now: TestClock.now.addingTimeInterval(6 * 24 * 60 * 60)).count, 1)
    }

    func testTheDigestFileIsDeletedBySignOutEverywhere() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mail-\(UUID().uuidString)/digests.json")
        let store = FileMailDigestStore(url: url)
        let message = MailMessage(id: "d1", account: "first@example.com", fromName: "Rahul", fromAddress: "rahul@example.com",
                                  subject: "Flat papers", snippet: "secret words in the text", date: TestClock.now, labels: ["INBOX"])
        store.save([MailDigest(message, cachedAt: TestClock.now)])
        store.setLastSummary(TestClock.now, accounts: ["first@example.com"])
        XCTAssertEqual(FileMailDigestStore(url: url).digests().count, 1)
        XCTAssertEqual(FileMailDigestStore(url: url).lastSummary("first@example.com"), TestClock.now)
        XCTAssertNil(store.lastSummary("second@example.com"))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("secret words"))
        store.deleteAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(store.digests().isEmpty)
        XCTAssertNil(store.lastSummary("first@example.com"))
    }

    func testSearchListsThenOpensOneWithoutKeepingIt() async {
        let (session, _, digests) = world(mailbox)
        let listed = await session.reply(to: "mails from rahul")
        XCTAssertTrue(listed.text.hasPrefix("2 mails from rahul, newest first:"), listed.text)
        XCTAssertEqual(listed.links.count, 2)
        let opened = await session.reply(to: "open the first one")
        XCTAssertTrue(opened.text.contains("Subject: Lunch on Friday?"), opened.text)
        XCTAssertTrue(opened.text.contains("Are you free for lunch on Friday at 1?"), opened.text)
        XCTAssertEqual(opened.links.map(\.title), ["Open in Gmail"])
        XCTAssertFalse(String(describing: digests.digests()).contains("lunch on Friday at 1"))
    }

    func testShowTheReceiptOpensTheNewestMatch() async {
        let receipt = stored("r1", from: "Uber Receipts <receipts@ride.example>", subject: "Your Tuesday trip with Uber",
                             snippet: "Receipt total ₹250", body: "Thanks for riding. Total ₹250.", minutesAgo: 600)
        let (session, _, _) = world([receipt])
        let reply = await session.reply(to: "show the Uber receipt")
        XCTAssertTrue(reply.text.contains("Thanks for riding. Total ₹250."), reply.text)
    }

    func testNoAccountSaysHowToSignIn() async {
        let (session, _, _) = world(accounts: [])
        let reply = await session.reply(to: "what did I miss?")
        XCTAssertEqual(reply.text, MailDesk.notConnected)
    }

    func testAnEmailIsShownInFullAndSentOnlyOnYes() async throws {
        let rahul = SavedContact(id: "c1", givenName: "Rahul", familyName: "Verma", emails: ["rahul@example.com"])
        let (session, service, _) = world(contacts: [rahul])
        let draft = await session.reply(to: "email Rahul I'll be late tonight")
        let card = try XCTUnwrap(draft.confirmation, draft.text)
        XCTAssertTrue(draft.text.contains("From: first@example.com"), draft.text)
        XCTAssertTrue(draft.text.contains("To: Rahul Verma <rahul@example.com>"), draft.text)
        XCTAssertTrue(draft.text.contains("I'll be late tonight"), draft.text)
        XCTAssertTrue(service.sent.isEmpty, "Nothing is sent before Yes")

        let done = await session.answer(card, yes: true)
        XCTAssertEqual(done.text, "Sent to Rahul Verma from first@example.com.")
        XCTAssertEqual(service.sent, [MemoryMailService.Sent(account: "first@example.com", to: "rahul@example.com",
                                                             subject: "I'll be late tonight", body: "I'll be late tonight")])
    }

    func testCancelSendsNothingAndANamedAccountIsUsedThenRemembered() async throws {
        let rahul = SavedContact(id: "c1", givenName: "Rahul", emails: ["rahul@example.com"])
        let (session, service, _) = world(contacts: [rahul])
        let first = await session.reply(to: "email Rahul about rent: paid today from second")
        XCTAssertTrue(first.text.contains("From: second@example.com"), first.text)
        XCTAssertTrue(first.text.contains("Subject: rent"), first.text)
        let cancelled = await session.answer(try XCTUnwrap(first.confirmation), yes: false)
        XCTAssertEqual(cancelled.text, "Not sent. Nothing went to Rahul.")
        XCTAssertTrue(service.sent.isEmpty)

        let again = await session.reply(to: "email Rahul paid today from second")
        _ = await session.reply(to: "yes")
        XCTAssertNotNil(again.confirmation)
        XCTAssertEqual(service.sent.map(\.account), ["second@example.com"])
        let next = await session.reply(to: "email rahul@example.com see you soon")
        XCTAssertTrue(next.text.contains("From: second@example.com"), "The account he used last: \(next.text)")
    }

    func testCheckingOneAccountLeavesTheOthersMailForTheNextSummary() async {
        let (session, _, digests) = world(mailbox)
        let one = await session.reply(to: "check second mail")
        XCTAssertTrue(one.text.contains("Rahul Verma (2)"), one.text)
        XCTAssertFalse(one.text.contains("credit card statement"), one.text)
        XCTAssertNil(digests.lastSummary("first@example.com"), "The first account was not read")
        let all = await session.reply(to: "what did I miss?")
        XCTAssertTrue(all.text.contains("Bank: Your credit card statement is ready"), all.text)
        XCTAssertFalse(all.text.contains("Rahul"), "Already summarised: \(all.text)")
    }

    func testASignedOutAccountKeepsItsPlaceUntilItIsSignedInAgain() async {
        let service = MemoryMailService(accounts: [MailAccount(address: "first@example.com"),
                                                   MailAccount(address: "second@example.com", needsSignIn: true)],
                                        messages: mailbox)
        let digests = MemoryMailDigestStore()
        var dependencies = ToolRegistry.Dependencies(reminderStore: FakeReminderStore(), calendar: TestClock.calendar,
                                                     locale: TestClock.locale, now: { TestClock.now })
        dependencies.model = ScriptedModel.call(nil)
        dependencies.mailService = service
        dependencies.mailDigests = digests
        _ = await AideSession(dependencies: dependencies).reply(to: "what did I miss?")
        XCTAssertEqual(digests.lastSummary("first@example.com"), TestClock.now)
        XCTAssertNil(digests.lastSummary("second@example.com"), "Its mail from the gap still comes next time")
    }

    func testASignedOutAccountIsNamedWithHowToSignInAgain() async {
        let (session, _, _) = world(mailbox, accounts: [MailAccount(address: "first@example.com"),
                                                        MailAccount(address: "second@example.com", needsSignIn: true)])
        let reply = await session.reply(to: "check mail")
        XCTAssertTrue(reply.text.contains("Sign in to second@example.com again"), reply.text)
        XCTAssertTrue(reply.text.contains("read 2 of 2 across 1 account"), reply.text)
    }
}

final class MailNoticeTests: XCTestCase {
    func testTheNoticeComesAtTheNextChosenTime() {
        let calendar = TestClock.calendar
        // 09:05: 08:00 has passed, so tomorrow; 21:30 is still today.
        XCTAssertEqual(MailNotice.next(after: TestClock.now, hour: 8, minute: 0, calendar: calendar), TestClock.date(2026, 12, 15, 8, 0))
        XCTAssertEqual(MailNotice.next(after: TestClock.now, hour: 21, minute: 30, calendar: calendar), TestClock.date(2026, 12, 14, 21, 30))
    }

    func testOnOpenTheSummaryIsBuiltWhenIOSGaveNoBackgroundTime() {
        let calendar = TestClock.calendar
        let settings = MailNotice.Settings(on: true, hour: 8, minute: 0)
        XCTAssertTrue(MailNotice.dueOnOpen(settings, now: TestClock.now, preparedDay: nil, calendar: calendar))
        XCTAssertFalse(MailNotice.dueOnOpen(settings, now: TestClock.now, preparedDay: "2026-12-14", calendar: calendar))
        XCTAssertFalse(MailNotice.dueOnOpen(MailNotice.Settings(on: true, hour: 10, minute: 0), now: TestClock.now, preparedDay: nil, calendar: calendar))
        XCTAssertFalse(MailNotice.dueOnOpen(MailNotice.Settings(on: false, hour: 8, minute: 0), now: TestClock.now, preparedDay: nil, calendar: calendar))
    }

    func testTheNextTwoNoticesAreAlwaysPlanned() {
        let calendar = TestClock.calendar
        let settings = MailNotice.Settings(on: true, hour: 8, minute: 0)
        // A background refresh at 07:30 counted today's: today's has the count, tomorrow's waits plain.
        let early = TestClock.date(2026, 12, 14, 7, 30)
        let counted = MailNotice.plan(needYou: 4, now: early, settings: settings, calendar: calendar)
        XCTAssertEqual(counted.map { $0.fire }, [TestClock.date(2026, 12, 14, 8, 0), TestClock.date(2026, 12, 15, 8, 0)])
        XCTAssertEqual(counted.map { $0.body }, ["Mail summary ready - 4 need you", MailNotice.body(needYou: nil)])
        XCTAssertEqual(counted.map { $0.replaces }, [true, false])
        XCTAssertEqual(counted.map { $0.identifier }, ["mail-summary-2026-12-14", "mail-summary-2026-12-15"])
        // Opened at 09:05 with no count: tomorrow's and the day after's, kept if already waiting.
        let opened = MailNotice.plan(needYou: nil, now: TestClock.now, settings: settings, calendar: calendar)
        XCTAssertEqual(opened.map { $0.fire }, [TestClock.date(2026, 12, 15, 8, 0), TestClock.date(2026, 12, 16, 8, 0)])
        XCTAssertEqual(opened.map { $0.replaces }, [false, false])
    }

    func testTheNoticeSaysHowManyNeedHim() {
        XCTAssertEqual(MailNotice.body(needYou: 4), "Mail summary ready - 4 need you")
        XCTAssertEqual(MailNotice.body(needYou: 1), "Mail summary ready - 1 needs you")
        XCTAssertEqual(MailNotice.body(needYou: 0), "Mail summary ready - nothing needs you")
        XCTAssertTrue(MailNotice.body(needYou: nil).contains("what did I miss?"))
    }
}
