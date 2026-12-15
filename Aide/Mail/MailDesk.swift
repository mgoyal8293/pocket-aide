import Foundation

/// A mail reply built in code: what is shown and spoken, a link per message, and the send
/// waiting for Yes.
struct MailOutput: Equatable, Sendable {
    var text: String
    var spoken: String?
    var links: [WebLink] = []
    var confirmation: UUID?
    /// What the conversation keeps in place of the text, when the text holds a message's body.
    var recorded: String?
    /// The cleanup a typed "undo" straight after this reply reverses.
    var undo: UUID?
    /// "Which card is it?": the cards to tap.
    var choices: [MessageChoice] = []
}

/// An email written from what he said, shown in full and sent only on Yes.
struct PendingMailSend: Equatable, Sendable {
    let id: UUID
    let account: String
    let name: String
    let address: String
    let subject: String
    let body: String
}

/// What the conversation remembers about mail, kept in code: the messages last listed (for "open
/// the second one"), the send waiting for Yes, and the account he last sent from.
final class MailConversationState: @unchecked Sendable {
    private let lock = NSLock()
    private var _lastShown: [MailMessage] = []
    private var _pending: PendingMailSend?
    private var _lastSendAccount: String?
    private var _pendingCleanup: PendingMailCleanup?
    private var _lastCleanup: MailCleanupRecord?
    private var _billQuestion: BillQuestion?
    private let defaults: UserDefaults?
    static let lastSendKey = "mailLastSendAccount"

    /// With `defaults`, the account last sent from is remembered between launches.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        _lastSendAccount = defaults?.string(forKey: Self.lastSendKey)
    }

    var lastShown: [MailMessage] {
        lock.lock(); defer { lock.unlock() }
        return _lastShown
    }

    func show(_ messages: [MailMessage]) {
        lock.lock(); defer { lock.unlock() }
        _lastShown = messages
    }

    var pending: PendingMailSend? {
        lock.lock(); defer { lock.unlock() }
        return _pending
    }

    func setPending(_ pending: PendingMailSend?) {
        lock.lock(); defer { lock.unlock() }
        _pending = pending
    }

    var lastSendAccount: String? {
        lock.lock(); defer { lock.unlock() }
        return _lastSendAccount
    }

    func setLastSendAccount(_ account: String) {
        lock.lock()
        _lastSendAccount = account
        lock.unlock()
        defaults?.set(account, forKey: Self.lastSendKey)
    }

    /// The cleanup counted and shown, waiting for Yes.
    var pendingCleanup: PendingMailCleanup? {
        lock.lock(); defer { lock.unlock() }
        return _pendingCleanup
    }

    func setPendingCleanup(_ pending: PendingMailCleanup?) {
        lock.lock(); defer { lock.unlock() }
        _pendingCleanup = pending
    }

    /// The last cleanup done, by the ids it touched, for Undo. Kept until undone or replaced.
    var lastCleanup: MailCleanupRecord? {
        lock.lock(); defer { lock.unlock() }
        return _lastCleanup
    }

    func setLastCleanup(_ record: MailCleanupRecord?) {
        lock.lock(); defer { lock.unlock() }
        _lastCleanup = record
    }

    /// The question about a bill mail waiting for a tap.
    var billQuestion: BillQuestion? {
        lock.lock(); defer { lock.unlock() }
        return _billQuestion
    }

    func setBillQuestion(_ question: BillQuestion?) {
        lock.lock(); defer { lock.unlock() }
        _billQuestion = question
    }

    /// Another area answered: "the second one" no longer means a mail.
    func moveOn() {
        lock.lock(); defer { lock.unlock() }
        _lastShown = []
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        _lastShown = []
        _pending = nil
        _pendingCleanup = nil
        _billQuestion = nil
    }
}

/// Everything Friday does with Gmail, in code: the summary of what he missed, search, opening one
/// message, and sending - only after Yes. Every reply is built from what Gmail returned; nothing
/// is the model's words.
struct MailDesk {
    let service: any MailService
    let digests: any MailDigestStore
    let state: MailConversationState
    let contacts: any ContactStore
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date
    let limits: WaitLimits
    /// Where a long count or cleanup says how far it has got.
    var progress: RequestProgress?
    /// Bills from mail: the card and bill reminders set, updated and completed from it.
    var billDesk: BillDesk?

    /// The most messages read per account for one summary.
    static let perAccount = 25
    /// The most messages one search lists.
    static let largestList = 8
    /// The most characters of a body shown when one message is opened.
    static let longestBody = 1500

    static let notConnected = "Gmail isn't connected yet. Tap ... at the top right, then Gmail: paste your OAuth client ID once, then Add account to sign in to each Gmail account."

    // MARK: Handled without the model

    func answersInCode(_ text: String) -> Bool {
        MailCleanupWords.request(text) != nil || MailWords.request(text) != nil || openPosition(text) != nil
    }

    func direct(_ text: String) async -> MailOutput? {
        // Counting and clearing first: "list 5 senders ... then delete all mails from myntra".
        if let cleanup = MailCleanupWords.request(text) {
            return await self.cleanup(cleanup)
        }
        if let position = openPosition(text) {
            let shown = state.lastShown
            return await open(shown[position - 1], others: 0)
        }
        guard let request = MailWords.request(text) else { return nil }
        switch request {
        case .summary(let account):
            return await summary(accountWord: account)
        case .search(let search):
            return await find(search)
        case .bills:
            if let billDesk { return await billDesk.reply() }
            return await bills()
        case .send(let rest):
            return await draft(rest)
        }
    }

    /// "open the second one", "read the first" straight after mail was listed.
    func openPosition(_ text: String) -> Int? {
        let shown = state.lastShown
        guard !shown.isEmpty else { return nil }
        let lower = MailWords.normalized(text)
        guard let regex = try? NSRegularExpression(pattern: "^(?:open|read|show)(?: me)? (?:the )?(\\w+)(?: one| mail| e-?mail| message)?$"),
              let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              let range = Range(match.range(at: 1), in: lower)
        else { return nil }
        let word = String(lower[range])
        let position = Int(word) ?? ReminderMatcher.ordinal(word, count: shown.count)
        guard let position, position >= 1, position <= shown.count else { return nil }
        return position
    }

    // MARK: Accounts

    /// The accounts a request can use; a reply instead when none can be.
    func signedIn() async -> (live: [MailAccount], signedOut: [String], reply: MailOutput?) {
        let all = await service.accounts()
        guard !all.isEmpty else {
            return ([], [], MailOutput(text: Self.notConnected, spoken: "Gmail isn't connected yet."))
        }
        let live = all.filter { !$0.needsSignIn }
        let out = all.filter(\.needsSignIn).map(\.address)
        if live.isEmpty {
            return ([], out, signInReply(out))
        }
        return (live, out, nil)
    }

    private func signInReply(_ accounts: [String]) -> MailOutput {
        let text = "I can't read your mail: " + accounts.map(MailSummary.signInAgain).joined(separator: " ")
        return MailOutput(text: text, spoken: "Google ended the Gmail sign-in. Sign in again in Settings.")
    }

    /// Whether a word he used ("second", "office", an address) names this account.
    static func names(_ account: String, _ word: String) -> Bool {
        let address = account.lowercased()
        let said = word.lowercased().trimmingCharacters(in: .whitespaces)
        guard !said.isEmpty else { return false }
        if address == said { return true }
        let local = address.split(separator: "@").first.map(String.init) ?? address
        let domain = address.split(separator: "@").dropFirst().first.map(String.init) ?? ""
        return local == said || local.hasPrefix(said) || domain.hasPrefix(said) || said.split(separator: " ").contains { local == $0 }
    }

    // MARK: What did I miss?

    func summary(accountWord: String?) async -> MailOutput {
        let (all, signedOutAll, stop) = await signedIn()
        if let stop { return stop }
        var live = all
        var signedOut = signedOutAll
        if let word = accountWord {
            let every = await service.accounts()
            let matched = every.filter { Self.names($0.address, word) }
            guard !matched.isEmpty else {
                let names = Self.list(every.map(\.address))
                return MailOutput(text: "Which account do you mean? Friday is signed in to \(names). Say \"check\" and part of the address, like \"check \(every[0].address.split(separator: "@").first ?? "") mail\".",
                                  spoken: "Which account do you mean?")
            }
            live = matched.filter { !$0.needsSignIn }
            signedOut = matched.filter(\.needsSignIn).map(\.address)
            if live.isEmpty { return signInReply(signedOut) }
        }
        let now = self.now()
        let collected = await collect(live, now: now)
        let read = collected.read
        // Each account from its own last summary, or the last day the first time.
        let lasts = read.map { digests.lastSummary($0) }
        let sinceLine = lasts.contains(where: { $0 == nil }) ? nil : lasts.compactMap { $0 }.min()
        let mine = digests.digests().filter { digest in
            read.contains(digest.account) && digest.date >= since(digest.account, now: now)
        }
        let built = MailSummary.build(
            mine,
            counts: MailSummary.Counts(read: mine.count, total: collected.total, bulk: collected.bulk, accounts: read.count),
            since: MailSummary.since(sinceLine, now: now, calendar: calendar, locale: locale),
            signedOut: signedOut + collected.signedOut, failed: collected.failed, calendar: calendar, locale: locale)
        // Summarised: those digests go, and only the accounts read now start their next summary
        // from now. A signed-out account, or one not reached, keeps its own time.
        let summarised = Set(mine.map { $0.account + "/" + $0.id })
        digests.save(digests.digests().filter { !summarised.contains($0.account + "/" + $0.id) })
        digests.setLastSummary(now, accounts: read)
        state.show([])
        // "2 card bills due this week, 1 paid", from the bills already read from mail.
        guard let bills = billDesk?.summaryLine() else {
            return MailOutput(text: built.text, spoken: built.spoken, links: built.links)
        }
        return MailOutput(text: built.text + "\nBills: " + bills + ".", spoken: built.spoken + " " + bills + ".", links: built.links)
    }

    /// Where an account's next summary starts: its last summary, or a day back the first time.
    func since(_ account: String, now: Date) -> Date {
        digests.lastSummary(account) ?? now.addingTimeInterval(-24 * 60 * 60)
    }

    /// Reads each account's new messages since its own last summary into digests. Used by the
    /// summary and by the morning notice's background refresh. `read` is the accounts that
    /// answered.
    func collect(_ accounts: [MailAccount], now: Date)
        async -> (total: Int, bulk: Int, read: [String], signedOut: [String], failed: [String]) {
        var cached = MailDigest.pruned(digests.digests(), now: now)
        var known = Set(cached.map { $0.account + "/" + $0.id })
        var total = 0
        var bulk = 0
        var read: [String] = []
        var signedOut: [String] = []
        var failed: [String] = []
        let service = self.service
        for account in accounts {
            let address = account.address
            let start = since(address, now: now)
            let wanted = MailQuery(after: start, inboxOnly: true, bulk: .exclude)
            let left = MailQuery(after: start, inboxOnly: true, bulk: .only)
            do {
                let listing = try await Wait.run(within: limits.other) {
                    try await service.list(account: address, query: wanted, limit: Self.perAccount)
                }
                total += max(listing.total, listing.messages.count)
                for message in listing.messages where !known.contains(address + "/" + message.id) {
                    cached.append(MailDigest(message, cachedAt: now))
                    known.insert(address + "/" + message.id)
                }
                bulk += (try? await Wait.run(within: limits.other) {
                    try await service.count(account: address, query: left)
                }) ?? 0
                read.append(address)
            } catch MailError.signedOut(let who) {
                signedOut.append(who)
            } catch {
                failed.append("Couldn't read \(address): \(Self.reason(error)).")
            }
        }
        digests.save(cached)
        return (total, bulk, read, signedOut, failed)
    }

    /// For the morning notice: new messages read into digests across every account, and how
    /// many of them, since each account's last summary, need him. Nil when nothing could be read.
    func prepare() async -> Int? {
        let accounts = await service.accounts().filter { !$0.needsSignIn }
        guard !accounts.isEmpty else { return nil }
        let now = self.now()
        let collected = await collect(accounts, now: now)
        guard !collected.read.isEmpty else { return nil }
        return digests.digests().filter { digest in
            digest.needsYou && collected.read.contains(digest.account) && digest.date >= since(digest.account, now: now)
        }.count
    }


    // MARK: Search and open

    func find(_ search: MailSearch) async -> MailOutput {
        let (live, signedOut, stop) = await signedIn()
        if let stop { return stop }
        var query = MailQuery(from: search.from, words: search.words)
        if let period = search.period {
            let range = period.range(now: now(), calendar: calendar)
            query.after = range.start
            query.before = range.end
        }
        let (found, problems) = await lookUp(live, query: query, limit: Self.largestList)
        let what = Self.describe(search)
        guard !found.isEmpty else {
            var text = "I found no mail \(what) in \(Self.list(live.map(\.address)))."
            text += Self.notes(problems, signedOut: signedOut)
            state.show([])
            return MailOutput(text: text, spoken: "I found no mail \(what).")
        }
        if search.openOne {
            return await open(found[0], others: found.count - 1)
        }
        let shown = Array(found.prefix(Self.largestList))
        state.show(shown)
        var lines = ["\(shown.count) mail\(shown.count == 1 ? "" : "s") \(what), newest first:"]
        for (index, message) in shown.enumerated() {
            lines.append("\(index + 1). \(message.sender), \(Self.day(message.date, calendar: calendar, locale: locale)): \(MailFacts.line(subject: message.subject, snippet: message.snippet))")
        }
        lines.append("Say \"open the first\" to read one here.")
        let text = lines.joined(separator: "\n") + Self.notes(problems, signedOut: signedOut)
        let links = shown.map { WebLink(title: "\($0.sender): \(MailFacts.shortened($0.subject, to: 48))", url: $0.webLink) }
        return MailOutput(text: text, spoken: "\(shown.count) mail\(shown.count == 1 ? "" : "s") \(what).", links: links)
    }

    /// Messages matching the query across the accounts, newest first.
    private func lookUp(_ accounts: [MailAccount], query: MailQuery, limit: Int) async -> ([MailMessage], [String]) {
        var found: [MailMessage] = []
        var problems: [String] = []
        let service = self.service
        for account in accounts {
            let address = account.address
            do {
                let listing = try await Wait.run(within: limits.other) {
                    try await service.list(account: address, query: query, limit: limit)
                }
                found += listing.messages
            } catch MailError.signedOut(let who) {
                problems.append(MailSummary.signInAgain(who))
            } catch {
                problems.append("Couldn't search \(address): \(Self.reason(error)).")
            }
        }
        return (found.sorted { $0.date > $1.date }, problems)
    }

    /// One message opened: its body fetched now, shown, and not kept anywhere.
    func open(_ message: MailMessage, others: Int) async -> MailOutput {
        let service = self.service
        let header = "From \(message.sender)\(message.fromAddress.isEmpty ? "" : " <\(message.fromAddress)>"), \(Self.day(message.date, calendar: calendar, locale: locale))\nSubject: \(message.subject)"
        let link = WebLink(title: "Open in Gmail", url: message.webLink)
        let recorded = "(showed the mail \"\(MailFacts.shortened(message.subject, to: 60))\" from \(message.sender))"
        do {
            let body = try await Wait.run(within: limits.other) {
                try await service.body(account: message.account, id: message.id)
            }
            var shown = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if shown.count > Self.longestBody {
                shown = String(shown.prefix(Self.longestBody)) + "...\n(The rest is in Gmail.)"
            }
            var text = header + "\n\n" + (shown.isEmpty ? MailFacts.squeezed(message.snippet) : shown)
            if others > 0 {
                text += "\n\n\(others) other mail\(others == 1 ? "" : "s") also match\(others == 1 ? "es" : "")."
            }
            return MailOutput(text: text, spoken: "Here's the mail from \(message.sender): \(message.subject).",
                              links: [link], recorded: recorded)
        } catch MailError.signedOut(let who) {
            return MailOutput(text: header + "\n\n" + MailSummary.signInAgain(who), links: [link], recorded: recorded)
        } catch {
            return MailOutput(text: header + "\n\nI couldn't fetch the mail itself (\(Self.reason(error))). Open it in Gmail below.",
                              links: [link], recorded: recorded)
        }
    }

    // MARK: Card bills

    /// "anything about card bills": statements and bills of the last 45 days, each with the card's
    /// last four digits when the mail names them.
    func bills() async -> MailOutput {
        let (live, signedOut, stop) = await signedIn()
        if let stop { return stop }
        let query = MailQuery(words: ["card"], anyWords: ["statement", "bill", "amount due", "payment due", "payment received"],
                              after: now().addingTimeInterval(-45 * 24 * 60 * 60))
        let (found, problems) = await lookUp(live, query: query, limit: Self.largestList)
        guard !found.isEmpty else {
            return MailOutput(text: "I found no card bill or statement mail in the last 45 days." + Self.notes(problems, signedOut: signedOut),
                              spoken: "No card bill mail in the last 45 days.")
        }
        let shown = Array(found.prefix(Self.largestList))
        state.show(shown)
        var lines = ["Card bill mail, newest first:"]
        var unsure: [String] = []
        for (index, message) in shown.enumerated() {
            let source = message.subject + " " + message.snippet
            var line = "\(index + 1). \(message.sender), \(Self.day(message.date, calendar: calendar, locale: locale)): \(MailFacts.line(subject: message.subject, snippet: message.snippet))"
            if let ending = MailFacts.cardEnding(source) {
                line += " (card ending \(ending))"
            } else {
                unsure.append(message.sender)
            }
            lines.append(line)
        }
        for sender in Self.unique(unsure) {
            lines.append("The \(sender) mail doesn't say which card it is for, so I can't match it to a card.")
        }
        lines.append("I haven't changed any reminder from these.")
        let links = shown.map { WebLink(title: "\($0.sender): \(MailFacts.shortened($0.subject, to: 48))", url: $0.webLink) }
        return MailOutput(text: lines.joined(separator: "\n") + Self.notes(problems, signedOut: signedOut),
                          spoken: "\(shown.count) card bill mail\(shown.count == 1 ? "" : "s").", links: links)
    }

    // MARK: Send, only on Yes

    /// "email Rahul I'll be late": the email written out in full with Yes and Cancel. Nothing is
    /// sent until Yes.
    func draft(_ said: String) async -> MailOutput {
        let (live, _, stop) = await signedIn()
        if let stop { return stop }
        var rest = said.trimmingCharacters(in: .whitespacesAndNewlines)

        // "... from my second account": the account he names.
        var account: MailAccount?
        if let regex = try? NSRegularExpression(pattern: "\\s+from (?:my )?([\\w@.+-]+)(?: account| gmail| mail| e-?mail)?[.!]?$", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
           let wordRange = Range(match.range(at: 1), in: rest),
           let whole = Range(match.range, in: rest) {
            let word = String(rest[wordRange])
            if let named = live.first(where: { Self.names($0.address, word) }) {
                account = named
                rest.removeSubrange(whole)
            }
        }
        let from = account
            ?? state.lastSendAccount.flatMap { last in live.first { $0.address == last } }
            ?? live[0]

        // Who to: an address as said, or a contact with an email.
        let tokens = rest.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let firstToken = tokens.first else {
            return MailOutput(text: "Who should the email go to? Say it all at once, like \"email Rahul I'll be late\".")
        }
        var name: String
        var address: String
        var bodyStart: Int
        if firstToken.contains("@") {
            address = firstToken.trimmingCharacters(in: CharacterSet(charactersIn: ",:;"))
            name = address
            bodyStart = 1
        } else {
            let people = ((try? contacts.all()) ?? [])
            func matching(_ words: Int) -> [SavedContact] {
                guard tokens.count >= words else { return [] }
                let said = tokens[0..<words].joined(separator: " ").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",:;"))
                return people.filter { contact in
                    let full = (contact.givenName + " " + contact.familyName).lowercased().trimmingCharacters(in: .whitespaces)
                    return words == 1 ? contact.givenName.lowercased() == said || full == said : full == said
                }
            }
            var candidates = matching(2)
            bodyStart = 2
            if candidates.isEmpty {
                candidates = matching(1)
                bodyStart = 1
            }
            let said = tokens[0].trimmingCharacters(in: CharacterSet(charactersIn: ",:;"))
            guard !candidates.isEmpty else {
                return MailOutput(text: "I couldn't find \(said) in your contacts. Say the address instead, like \"email name@example.com I'll be late\".",
                                  spoken: "I couldn't find \(said) in your contacts.")
            }
            let withEmail = candidates.filter { !$0.emails.isEmpty }
            guard !withEmail.isEmpty else {
                return MailOutput(text: "\(candidates[0].name) has no email in Contacts. Say the address instead, like \"email name@example.com ...\".",
                                  spoken: "\(candidates[0].name) has no email in Contacts.")
            }
            guard withEmail.count == 1 else {
                let options = withEmail.map { "\($0.name) (\($0.emails[0]))" }
                return MailOutput(text: "Which \(said)? \(Self.list(options)). Say the full name, like \"email \(withEmail[0].name) ...\".",
                                  spoken: "Which \(said)?")
            }
            name = withEmail[0].name
            address = withEmail[0].emails[0]
        }

        var body = tokens.dropFirst(bodyStart).joined(separator: " ")
        body = body.replacingOccurrences(of: "^(?:(?:saying|that|to say|and say)\\s+|[:,-]\\s*)", with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        var subject = ""
        if let regex = try? NSRegularExpression(pattern: "^(?:about|re|subject)\\s+(.+?)\\s*[:\u{2013}-]\\s+(.+)$", options: [.caseInsensitive, .dotMatchesLineSeparators]),
           let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
           let subjectRange = Range(match.range(at: 1), in: body),
           let textRange = Range(match.range(at: 2), in: body) {
            subject = String(body[subjectRange])
            body = String(body[textRange])
        }
        guard !body.isEmpty else {
            return MailOutput(text: "What should the email to \(name) say? Say it all at once, like \"email \(name) I'll be late\".",
                              spoken: "What should the email to \(name) say?")
        }
        if subject.isEmpty {
            let sentence = body.split(whereSeparator: { ".!?\n".contains($0) }).first.map(String.init) ?? body
            subject = MailFacts.shortened(sentence, to: 60)
        }
        let pending = PendingMailSend(id: UUID(), account: from.address, name: name, address: address, subject: subject, body: body)
        state.setPending(pending)
        let to = name == address ? address : "\(name) <\(address)>"
        let text = "Send this email? Nothing is sent until you tap Yes.\nFrom: \(from.address)\nTo: \(to)\nSubject: \(subject)\n\n\(body)"
        return MailOutput(text: text, spoken: "Send this email to \(name)?", confirmation: pending.id)
    }

    /// Yes or Cancel under an email: sent only on Yes. Nil when the card is not an email's.
    func answer(_ id: UUID, yes: Bool) async -> MailOutput? {
        if let cleanup = await answerCleanup(id, yes: yes) { return cleanup }
        guard let pending = state.pending, pending.id == id else { return nil }
        state.setPending(nil)
        guard yes else {
            return MailOutput(text: "Not sent. Nothing went to \(pending.name).")
        }
        let service = self.service
        do {
            try await Wait.run(within: limits.other) {
                try await service.send(account: pending.account, to: pending.address, subject: pending.subject, body: pending.body)
            }
            state.setLastSendAccount(pending.account)
            return MailOutput(text: "Sent to \(pending.name) from \(pending.account).", spoken: "Sent to \(pending.name).")
        } catch MailError.signedOut(let who) {
            return MailOutput(text: "Not sent. " + MailSummary.signInAgain(who) + " Then ask me again.")
        } catch WaitError.timedOut {
            return MailOutput(text: "Gmail didn't answer in time, so I can't tell whether it was sent. Check the Sent folder in \(pending.account) before sending it again.")
        } catch {
            return MailOutput(text: "Not sent: \(Self.reason(error)).")
        }
    }

    // MARK: Helpers

    static func reason(_ error: Error) -> String {
        if let wait = error as? WaitError { return wait.errorDescription ?? "it stopped" }
        if let mail = error as? MailError { return mail.errorDescription ?? "it failed" }
        if error is URLError { return "no connection" }
        return error.localizedDescription
    }

    static func notes(_ problems: [String], signedOut: [String]) -> String {
        let all = problems + signedOut.map(MailSummary.signInAgain)
        return all.isEmpty ? "" : "\n" + all.joined(separator: "\n")
    }

    static func describe(_ search: MailSearch) -> String {
        var parts: [String] = []
        if let from = search.from { parts.append("from \(from)") }
        if !search.words.isEmpty { parts.append("about \(search.words.joined(separator: " "))") }
        if let period = search.period { parts.append(period.rawValue) }
        return parts.joined(separator: " ")
    }

    static func day(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter.string(from: date)
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }

    private static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
