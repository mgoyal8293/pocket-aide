import Foundation

/// A line saying how far a long request has got ("Moving to Trash: 1,000 of 3,100"), shown beside
/// the chat's spinner while the request runs. Nil clears it.
final class RequestProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (String?) -> Void)?
    private var _last: String?

    init() {}

    /// The chat listens here.
    func listen(_ handler: @escaping @Sendable (String?) -> Void) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    func post(_ line: String?) {
        lock.lock()
        _last = line
        let handler = self.handler
        lock.unlock()
        handler?(line)
    }

    /// The line last posted (tests read it here).
    var last: String? {
        lock.lock(); defer { lock.unlock() }
        return _last
    }
}

// MARK: What he asked for

/// What a cleanup does to the mail it finds. Neither deletes anything for good.
enum MailCleanupAction: String, Equatable, Sendable {
    /// Gmail's Trash: kept 30 days, and Undo brings it back.
    case trash
    /// Out of the inbox, still in All Mail.
    case archive
}

enum MailAgeUnit: String, Equatable, Sendable {
    case day, week, month, year

    var component: Calendar.Component {
        switch self {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        case .year: return .year
        }
    }
}

/// How old the mail is: "older than a month", "this month", "from last year".
enum MailAgeAsk: Equatable, Sendable {
    case olderThan(Int, MailAgeUnit)
    case within(Int, MailAgeUnit)
    case period(MailPeriod)
    case lastMonth
    case thisYear
    case lastYear

    /// The dates on the phone's calendar: mail on or after `after`, and before `before`.
    func range(now: Date, calendar: Calendar) -> (after: Date?, before: Date?) {
        switch self {
        case .olderThan(let count, let unit):
            return (nil, calendar.date(byAdding: unit.component, value: -count, to: now))
        case .within(let count, let unit):
            return (calendar.date(byAdding: unit.component, value: -count, to: now), nil)
        case .period(let period):
            let range = period.range(now: now, calendar: calendar)
            return (range.start, range.end)
        case .lastMonth:
            let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? now
            return (calendar.date(byAdding: .month, value: -1, to: thisMonth), thisMonth)
        case .thisYear:
            return (calendar.dateInterval(of: .year, for: now)?.start, nil)
        case .lastYear:
            let thisYear = calendar.dateInterval(of: .year, for: now)?.start ?? now
            return (calendar.date(byAdding: .year, value: -1, to: thisYear), thisYear)
        }
    }

    var words: String {
        func amount(_ count: Int, _ unit: MailAgeUnit) -> String {
            count == 1 ? "a \(unit.rawValue)" : "\(count) \(unit.rawValue)s"
        }
        switch self {
        case .olderThan(let count, let unit): return "older than \(amount(count, unit))"
        case .within(let count, let unit): return count == 1 ? "from the last \(unit.rawValue)" : "from the last \(count) \(unit.rawValue)s"
        case .period(let period): return "from \(period.rawValue)"
        case .lastMonth: return "from last month"
        case .thisYear: return "from this year"
        case .lastYear: return "from last year"
        }
    }
}

/// Which mail: from whom (a name or a domain), in which category, how old, in which account.
struct MailCleanupAsk: Equatable, Sendable {
    var from: String?
    var category: MailCategory?
    var age: MailAgeAsk?
    /// A word naming one account; nil for every account.
    var account: String?

    /// Nothing narrows it: never a whole mailbox at once.
    var isOpen: Bool { from == nil && category == nil && age == nil }
}

enum MailCleanupRequest: Equatable, Sendable {
    /// "top 5 senders in Promotions", "who sends me most mail this month".
    case count(top: Int, MailCleanupAsk)
    /// "trash all Myntra mails in Promotions", "archive promotions older than a month".
    case clear(MailCleanupAction, MailCleanupAsk)
    /// "list 5 senders in promotion, then delete all mails from myntra in promotion".
    case countThenClear(top: Int, MailCleanupAsk, MailCleanupAction, MailCleanupAsk)
    /// "undo the cleanup", "bring those mails back".
    case undo
}

/// Reads counting and clearing requests in code. Anything it does not read completely is left to
/// the rest of Friday.
enum MailCleanupWords {
    private static let categoryWords = "(promotions?|promotional|promos?|social|updates|update|forums?|primary)"
    private static let mailNoun = "\\b(?:mails?|e-?mails?|gmail|inbox|mailbox)\\b"
    private static let clearVerb = "(delete|trash|remove|clear out|clear|clean up|clean out|clean|bin|archive|get rid of|move)"

    static func request(_ raw: String) -> MailCleanupRequest? {
        var text = MailWords.normalized(raw)
        text = text.replacingOccurrences(of: "\\s*\\b(?:etc|and so on)\\b\\.*$", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\.{2,}", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,;"))
        guard !text.isEmpty else { return nil }
        // Other areas' things, and a contact's email address, are theirs.
        let otherArea = "\\bremind|\\breminders?\\b|\\bnotes?\\b|\\bphotos?\\b|\\bpictures?\\b|\\bscreenshots?\\b|\\bcontacts?\\b|\\balbums?\\b|\\bmedicines?\\b|\\bdocuments?\\b|'s e-?mail|e-?mail (?:address|id)\\b"
        guard text.range(of: otherArea, options: .regularExpression) == nil else { return nil }
        if isUndo(text) { return .undo }
        let parts = split(text)
        if parts.count == 2, let counted = countAsk(parts[0]), let cleared = clearAsk(parts[1]) {
            var ask = cleared.1
            // "..., then delete the myntra ones": the category and age he just counted in.
            if ask.category == nil, ask.age == nil {
                ask.category = counted.1.category
                ask.age = counted.1.age
            }
            if ask.account == nil { ask.account = counted.1.account }
            return .countThenClear(top: counted.0, counted.1, cleared.0, ask)
        }
        if let counted = countAsk(text) { return .count(top: counted.0, counted.1) }
        if let cleared = clearAsk(text) { return .clear(cleared.0, cleared.1) }
        return nil
    }

    // MARK: Undo

    private static func isUndo(_ text: String) -> Bool {
        let undo = "^(?:please )?(?:undo|reverse|revert)(?: the| that| this| my)?(?: last)?(?: mail| e-?mail| inbox)? (?:clean ?up|clear(?:ing)?|trash(?:ing)?|archiv(?:e|ing)|delete|deleting)$"
        let back = "^(?:please )?(?:restore|bring back|get back|recover|untrash|put back)(?: the| those| these| my| all)?(?: last)? (?:mails?|e-?mails?)(?: back)?(?: (?:i|you|we) (?:just )?(?:trashed|deleted|archived|cleared|cleaned|removed))?$"
        return text.range(of: undo, options: .regularExpression) != nil || text.range(of: back, options: .regularExpression) != nil
    }

    // MARK: Two requests in one message

    static func split(_ text: String) -> [String] {
        let marked = text
            .replacingOccurrences(of: "\\s*[,;.]?\\s*\\b(?:and then|then|after that|afterwards)\\b\\s*", with: "|", options: .regularExpression)
            .replacingOccurrences(of: "\\s*[,;.]\\s*(?:and\\s+)?(?=" + clearVerb + "\\b)", with: "|", options: .regularExpression)
            .replacingOccurrences(of: "\\s+and\\s+(?=" + clearVerb + "\\b)", with: "|", options: .regularExpression)
        return marked.split(separator: "|").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,;.")) }.filter { !$0.isEmpty }
    }

    // MARK: Counting

    /// "top 5 senders in promotions": how many to list, and which mail.
    static func countAsk(_ part: String) -> (Int, MailCleanupAsk)? {
        let asksWho = part.range(of: "\\b(?:senders?|brands?|who (?:sends|sent|mails|e-?mails)|from whom)\\b", options: .regularExpression) != nil
        let asksMost = part.range(of: "\\b(?:most|top|highest|max(?:imum)?|biggest|largest|list|rank|count)\\b", options: .regularExpression) != nil
        let aboutMail = part.range(of: mailNoun + "|\\b(?:sends?|sent)\\b|\\b" + categoryWords + "\\b", options: .regularExpression) != nil
        guard asksWho, asksMost, aboutMail,
              part.range(of: "^(?:please )?" + clearVerb + "\\b", options: .regularExpression) == nil
        else { return nil }
        var rest = part
        let age = takeAge(&rest)
        let category = takeCategory(&rest)
        let account = takeAccount(&rest)
        var top = 5
        if let word = first("\\b(?:top|list(?: down| out)?|show(?: me)?|give me|first|name)\\s+(?:the )?(?:top )?(\\w+)", rest) ?? first("\\b(\\w+) (?:top )?(?:senders?|brands?)\\b", rest),
           let number = Self.number(word) {
            top = number
        }
        return (min(max(top, 1), 10), MailCleanupAsk(category: category, age: age, account: account))
    }

    // MARK: Clearing

    /// "trash all myntra mails in promotions": what to do, and to which mail.
    static func clearAsk(_ part: String) -> (MailCleanupAction, MailCleanupAsk)? {
        guard let verb = first("^(?:please |now |also |ok |okay |and |just )?" + clearVerb + "\\b", part) else { return nil }
        var rest = part.replacingOccurrences(of: "^(?:please |now |also |ok |okay |and |just )?" + clearVerb + "\\b", with: "", options: .regularExpression)
        guard rest.range(of: mailNoun + "|\\b" + categoryWords + "\\b", options: .regularExpression) != nil else { return nil }
        let toArchive = rest.range(of: "\\bto (?:the )?archive\\b", options: .regularExpression) != nil
        let toTrash = rest.range(of: "\\bto (?:the )?(?:trash|bin)\\b", options: .regularExpression) != nil
        if verb == "move", !toArchive, !toTrash { return nil }
        let action: MailCleanupAction = verb == "archive" || toArchive ? .archive : .trash
        rest = rest.replacingOccurrences(of: "\\bto (?:the )?(?:trash|bin|archive)\\b", with: " ", options: .regularExpression)
        let age = takeAge(&rest)
        let category = takeCategory(&rest)
        let account = takeAccount(&rest)
        return (action, MailCleanupAsk(from: sender(rest), category: category, age: age, account: account))
    }

    /// "from myntra", "myntra mails": the sender's name or domain.
    private static func sender(_ rest: String) -> String? {
        let filler: Set<String> = ["all", "the", "my", "these", "those", "old", "every", "any", "of", "new", "unread", "read",
                                   "junk", "please", "now", "too", "also", "mails", "mail", "emails", "email", "e-mails", "e-mail",
                                   "them", "it", "that", "this", "everything", "ones", "one", "sent", "by"]
        if let named = first("\\bfrom ((?:[a-z0-9@._&'+-]+)(?: [a-z0-9@._&'+-]+){0,2})", rest) {
            let words = named.split(separator: " ").map(String.init).filter { !filler.contains($0) }
            if !words.isEmpty { return words.joined(separator: " ") }
        }
        if let named = first("\\b([a-z0-9@._&'+-]+) (?:mails?|e-?mails?)\\b", rest), !filler.contains(named) {
            return named
        }
        return nil
    }

    // MARK: Pieces

    private static func takeCategory(_ rest: inout String) -> MailCategory? {
        let pattern = "\\s*\\b(?:(?:in|from|under|of|on) )?(?:the |my |all )?" + categoryWords + "(?: (?:tab|category|folder|section|inbox))?\\b"
        guard let range = rest.range(of: pattern, options: .regularExpression),
              let word = first(categoryWords, String(rest[range]))
        else { return nil }
        rest.replaceSubrange(range, with: " ")
        if word.hasPrefix("promo") { return .promotions }
        if word.hasPrefix("social") { return .social }
        if word.hasPrefix("update") { return .updates }
        if word.hasPrefix("forum") { return .forums }
        return .primary
    }

    private static func takeAge(_ rest: inout String) -> MailAgeAsk? {
        let unit = "(day|week|month|year)s?"
        let amount = "(a|an|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|\\d+)"
        if let groups = groups("\\s*\\b(?:that are |which are |that's |thats )?older than " + amount + " " + unit + "\\b(?: old)?", rest),
           let count = number(groups.1[0] ?? ""), let found = MailAgeUnit(rawValue: groups.1[1] ?? "") {
            rest.replaceSubrange(groups.0, with: " ")
            return .olderThan(count, found)
        }
        if let groups = groups("\\s*\\b(?:from |in |of )?(?:the )?(?:last|past) " + amount + " " + unit + "\\b", rest),
           let count = number(groups.1[0] ?? ""), let found = MailAgeUnit(rawValue: groups.1[1] ?? "") {
            rest.replaceSubrange(groups.0, with: " ")
            return .within(count, found)
        }
        let named: [(String, MailAgeAsk)] = [
            ("last year", .lastYear), ("this year", .thisYear), ("last month", .lastMonth),
            ("this month", .period(.thisMonth)), ("last week", .period(.lastWeek)), ("this week", .period(.thisWeek)),
            ("yesterday", .period(.yesterday)), ("today", .period(.today)),
        ]
        for (words, age) in named {
            if let range = rest.range(of: "\\s*\\b(?:from |in |of |since )?" + words + "(?:'s)?\\b", options: .regularExpression) {
                rest.replaceSubrange(range, with: " ")
                return age
            }
        }
        return nil
    }

    private static func takeAccount(_ rest: inout String) -> String? {
        if let range = rest.range(of: "\\s*\\b(?:across|in|on|from|for) (?:all|every|each|both)(?: (?:my|the|of my))? (?:accounts?|gmails?|inboxes|mailboxes)\\b", options: .regularExpression) {
            rest.replaceSubrange(range, with: " ")
            return nil
        }
        if let groups = groups("\\s*\\b(?:in|on|from|for) (?:my |the )?([a-z0-9@._+-]+) (?:account|gmail|inbox|mailbox|mail)\\b", rest),
           let word = groups.1[0], !["all", "every", "the", "my", "this", "that"].contains(word) {
            rest.replaceSubrange(groups.0, with: " ")
            return word
        }
        return nil
    }

    static func number(_ word: String) -> Int? {
        if let value = Int(word) { return value }
        let words = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
                     "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]
        return words[word]
    }

    /// The first capture group of `pattern` in `text`.
    private static func first(_ pattern: String, _ text: String) -> String? {
        groups(pattern, text)?.1.first ?? nil
    }

    /// The whole match's range and its capture groups (nil for a group that did not take part).
    private static func groups(_ pattern: String, _ text: String) -> (Range<String.Index>, [String?])? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(match.range, in: text)
        else { return nil }
        let captured = (1..<max(match.numberOfRanges, 2)).map { index -> String? in
            guard index < match.numberOfRanges else { return nil }
            return Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
        return (whole, captured)
    }
}

// MARK: What is waiting, and what was done

/// A cleanup counted and shown, waiting for Yes: every id it will touch, per account.
struct PendingMailCleanup: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        var account: String
        var ids: [String]
        /// Those of `ids` in the inbox, so Undo can put them back there.
        var inInbox: [String]
    }

    let id: UUID
    let action: MailCleanupAction
    /// "from myntra in Promotions".
    let what: String
    let parts: [Part]

    var total: Int { parts.reduce(0) { $0 + $1.ids.count } }
}

/// The last cleanup done, by the ids it touched, for Undo.
struct MailCleanupRecord: Equatable, Sendable {
    let id: UUID
    let action: MailCleanupAction
    let what: String
    var parts: [PendingMailCleanup.Part]

    var total: Int { parts.reduce(0) { $0 + $1.ids.count } }
}

// MARK: Counting and clearing

extension MailDesk {
    /// Headers read per account to pick out the brands: Gmail allows one account 6,000 quota
    /// units a minute and a header read costs 20, so this stays well inside a minute.
    static let brandSample = 150
    /// Brands from the sample counted in full.
    static let candidateBrands = 8
    /// The most ids counted per account in one request.
    static let largestCount = 5000
    /// The most messages one cleanup moves per account.
    static let largestClear = 10000
    /// Header reads per wait.
    static let headerBatch = 40

    static let personalDomains: Set<String> = [
        "gmail.com", "googlemail.com", "yahoo.com", "yahoo.co.in", "outlook.com", "hotmail.com", "live.com",
        "icloud.com", "me.com", "rediffmail.com", "proton.me", "protonmail.com", "aol.com",
    ]

    /// The brand a sender counts under: its sending domain ("offers@e.myntra.com" is myntra.com),
    /// or the whole address for a personal mailbox, where the domain says nothing about who it is.
    static func brand(_ address: String) -> String {
        let lower = address.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = lower.lastIndex(of: "@") else { return lower.isEmpty ? "unknown sender" : lower }
        let domain = String(lower[lower.index(after: at)...])
        if personalDomains.contains(domain) { return lower }
        let labels = domain.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return domain }
        let secondLevel = labels[labels.count - 2]
        let top = labels[labels.count - 1]
        let keep = top.count == 2 && ["co", "com", "net", "org", "gov", "ac", "edu"].contains(secondLevel) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    func cleanup(_ request: MailCleanupRequest) async -> MailOutput {
        state.show([])
        switch request {
        case .count(let top, let ask):
            return await topSenders(top, ask)
        case .clear(let action, let ask):
            return await offerCleanup(action, ask)
        case .countThenClear(let top, let counted, let action, let cleared):
            let first = await topSenders(top, counted)
            let second = await offerCleanup(action, cleared)
            return MailOutput(text: first.text + "\n\n" + second.text,
                              spoken: [first.spoken, second.spoken].compactMap { $0 }.joined(separator: " "),
                              confirmation: second.confirmation)
        case .undo:
            return await undoCleanup(nil)
        }
    }

    // MARK: Accounts and paging

    private func cleanupAccounts(_ word: String?) async -> (live: [MailAccount], signedOut: [String], stop: MailOutput?) {
        let (all, signedOut, stop) = await signedIn()
        if let stop { return ([], signedOut, stop) }
        guard let word else { return (all, signedOut, nil) }
        let every = await service.accounts()
        let matched = every.filter { Self.names($0.address, word) }
        guard !matched.isEmpty else {
            return ([], [], MailOutput(text: "Which account do you mean? Friday is signed in to \(Self.list(every.map(\.address))). Leave the account out to use all of them.",
                                       spoken: "Which account do you mean?"))
        }
        let live = matched.filter { !$0.needsSignIn }
        let out = matched.filter(\.needsSignIn).map(\.address)
        if live.isEmpty {
            return ([], out, MailOutput(text: "I can't read that mail: " + out.map(MailSummary.signInAgain).joined(separator: " ")))
        }
        return (live, out, nil)
    }

    func cleanupQuery(_ ask: MailCleanupAsk, action: MailCleanupAction?) -> MailQuery {
        var query = MailQuery(from: ask.from)
        query.category = ask.category
        if let age = ask.age {
            let range = age.range(now: now(), calendar: calendar)
            query.after = range.after
            query.before = range.before
        }
        // Archiving takes mail out of the inbox: only what is in it now is counted and moved.
        if action == .archive { query.inboxOnly = true }
        return query
    }

    /// "from myntra in Promotions older than a month".
    static func describe(_ ask: MailCleanupAsk) -> String {
        var parts: [String] = []
        if let from = ask.from { parts.append("from \(from)") }
        if let category = ask.category { parts.append("in \(category.title)") }
        if let age = ask.age { parts.append(age.words) }
        return parts.joined(separator: " ")
    }

    /// Every id matching, page by page with Gmail's own paging, each page under the wait limit, up
    /// to `cap`. `complete` is false when there were more.
    private func allIDs(_ account: String, _ query: MailQuery, cap: Int,
                        each: ((Int) -> Void)? = nil) async throws -> (ids: [String], complete: Bool) {
        let service = self.service
        var ids: [String] = []
        var token: String?
        repeat {
            try Task.checkCancellation()
            let current = token
            let page = try await Wait.run(within: limits.other) {
                try await service.ids(account: account, query: query, pageToken: current)
            }
            ids += page.ids
            token = page.next
            if ids.count >= cap, token != nil || ids.count > cap {
                return (Array(ids.prefix(cap)), false)
            }
            each?(ids.count)
        } while token != nil
        return (ids, true)
    }

    /// From and Subject for these ids, a batch per wait.
    private func readHeaders(_ account: String, _ ids: [String]) async throws -> [MailMessage] {
        let service = self.service
        var found: [MailMessage] = []
        var start = 0
        while start < ids.count {
            try Task.checkCancellation()
            let slice = Array(ids[start..<min(start + Self.headerBatch, ids.count)])
            found += try await Wait.run(within: limits.other) {
                try await service.headers(account: account, ids: slice)
            }
            start += Self.headerBatch
        }
        return found
    }

    func number(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static func stopped(_ error: Error) -> Bool {
        error is CancellationError || (error as? WaitError) == .cancelled
    }

    // MARK: Who sends the most

    /// "top 5 senders in Promotions": every matching id is counted with Gmail's paging; the brands
    /// are picked from the newest headers, then each brand's mail is counted in full.
    func topSenders(_ top: Int, _ ask: MailCleanupAsk) async -> MailOutput {
        let (live, signedOut, stop) = await cleanupAccounts(ask.account)
        if let stop { return stop }
        var query = cleanupQuery(ask, action: nil)
        query.notFromMe = true
        let scope = ask.category.map { "in \($0.title)" } ?? "in your mail"
        let when = ask.age.map { " " + $0.words } ?? ""
        var counts: [String: Int] = [:]
        var names: [String: String] = [:]
        var counted = 0
        var capped: [String] = []
        var problems: [String] = []
        var read = 0
        var interrupted = false
        // First every account: its ids counted, and the brands in its newest headers.
        var samples: [(address: String, seen: [String: Int])] = []
        var candidates = Set<String>()
        for account in live {
            let address = account.address
            do {
                progress?.post("Counting \(scope) in \(address)...")
                let all = try await allIDs(address, query, cap: Self.largestCount) { count in
                    progress?.post("Counting \(scope) in \(address): \(number(count)) so far")
                }
                counted += all.ids.count
                if !all.complete { capped.append(address) }
                var seen: [String: Int] = [:]
                if !all.ids.isEmpty {
                    progress?.post("Reading who sent the newest \(min(all.ids.count, Self.brandSample)) in \(address)...")
                    let sample = try await readHeaders(address, Array(all.ids.prefix(Self.brandSample)))
                    for message in sample {
                        let brand = Self.brand(message.fromAddress)
                        seen[brand, default: 0] += 1
                        if names[brand] == nil, !message.fromName.isEmpty { names[brand] = message.fromName }
                    }
                    let top = seen.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                        .prefix(Self.candidateBrands).map(\.key)
                    candidates.formUnion(top)
                    samples.append((address, seen))
                }
                read += 1
            } catch MailError.signedOut(let who) {
                problems.append(MailSummary.signInAgain(who))
            } catch where Self.stopped(error) {
                interrupted = true
                break
            } catch {
                problems.append("Couldn't count \(address): \(Self.reason(error)).")
            }
        }
        // Then every brand any account picked is counted in full in every account, so a brand's
        // total is the same mail a cleanup of it would find.
        if !interrupted {
            counting: for (address, seen) in samples {
                do {
                    for brand in candidates.sorted() {
                        progress?.post("Counting \(brand) in \(address)...")
                        var byBrand = query
                        byBrand.from = brand
                        let mine = try await allIDs(address, byBrand, cap: Self.largestCount)
                        // A search that found fewer than the headers showed never lowers the count.
                        let total = max(mine.ids.count, seen[brand] ?? 0)
                        if total > 0 { counts[brand, default: 0] += total }
                    }
                } catch where Self.stopped(error) {
                    interrupted = true
                    break counting
                } catch {
                    problems.append("Couldn't count every brand in \(address): \(Self.reason(error)).")
                }
            }
        }
        progress?.post(nil)
        let accountsLine = read == 1 && live.count == 1 ? live[0].address : "across \(read) account\(read == 1 ? "" : "s")"
        let ranked = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(top)
        var lines: [String] = []
        if ranked.isEmpty {
            lines.append(read == 0 ? "I couldn't count any mail." : "I found no mail \(scope)\(when) to count (counted \(number(counted)) \(scope), \(accountsLine)).")
        } else {
            lines.append("Top \(ranked.count) sender\(ranked.count == 1 ? "" : "s") \(scope)\(when), \(accountsLine) - counted \(number(counted)) \(scope)\(when):")
            for (index, entry) in ranked.enumerated() {
                let name = names[entry.key].map { " (\($0))" } ?? ""
                lines.append("\(index + 1). \(entry.key)\(name) - \(number(entry.value))")
            }
            lines.append("Brands are picked from the newest \(Self.brandSample) per account, then each one's mail is counted in full.")
            let example = ranked[ranked.startIndex].key
            let place = ask.category.map { " in \($0.title)" } ?? ""
            lines.append("Say \"trash all mails from \(example)\(place)\" to clear one - I'll show the count first.")
        }
        if !capped.isEmpty {
            lines.append("Only the newest \(number(Self.largestCount)) were counted in \(Self.list(capped)); there are more.")
        }
        if interrupted {
            lines.append("Counting stopped part way, so these numbers are not complete.")
        }
        let text = lines.joined(separator: "\n") + Self.notes(problems, signedOut: signedOut)
        let spoken = ranked.first.map { "\($0.key) sends the most: \(number($0.value))." } ?? "I found no mail to count."
        return MailOutput(text: text, spoken: spoken)
    }

    // MARK: Clearing, only on Yes

    /// "trash all Myntra mails in Promotions": counted, with 3 sample subjects, and a Yes card.
    /// Nothing moves until Yes.
    func offerCleanup(_ action: MailCleanupAction, _ ask: MailCleanupAsk) async -> MailOutput {
        guard !ask.isOpen else {
            return MailOutput(text: "Which mail should go? Name a sender, a category or an age, like \"trash all Myntra mails in Promotions\" or \"archive promotions older than a month\". I never clear a whole mailbox at once.",
                              spoken: "Which mail should go?")
        }
        let (live, signedOut, stop) = await cleanupAccounts(ask.account)
        if let stop { return stop }
        let query = cleanupQuery(ask, action: action)
        let what = Self.describe(ask)
        var parts: [PendingMailCleanup.Part] = []
        var capped: [String] = []
        var problems: [String] = []
        for account in live {
            let address = account.address
            do {
                progress?.post("Counting mail \(what) in \(address)...")
                let found = try await allIDs(address, query, cap: Self.largestClear) { count in
                    progress?.post("Counting mail \(what) in \(address): \(number(count)) so far")
                }
                guard !found.ids.isEmpty else { continue }
                if !found.complete { capped.append(address) }
                var inInbox: [String] = []
                if action == .trash {
                    var inbox = query
                    inbox.inboxOnly = true
                    let wanted = Set(found.ids)
                    inInbox = try await allIDs(address, inbox, cap: Self.largestClear).ids.filter { wanted.contains($0) }
                }
                parts.append(PendingMailCleanup.Part(account: address, ids: found.ids, inInbox: inInbox))
            } catch MailError.signedOut(let who) {
                problems.append(MailSummary.signInAgain(who))
            } catch where Self.stopped(error) {
                progress?.post(nil)
                return MailOutput(text: "I stopped counting before I'd finished, so nothing was moved.")
            } catch {
                problems.append("Couldn't count \(address): \(Self.reason(error)).")
            }
        }
        let total = parts.reduce(0) { $0 + $1.ids.count }
        guard total > 0 else {
            progress?.post(nil)
            state.setPendingCleanup(nil)
            return MailOutput(text: "I found no mail \(what) in \(Self.list(live.map(\.address))). Nothing was moved." + Self.notes(problems, signedOut: signedOut),
                              spoken: "I found no mail \(what).")
        }
        // Three newest subjects, so he sees what kind of mail it is.
        var samples: [MailMessage] = []
        for part in parts where samples.count < 3 {
            if let read = try? await readHeaders(part.account, Array(part.ids.prefix(3 - samples.count))) {
                samples += read
            }
        }
        progress?.post(nil)
        let pending = PendingMailCleanup(id: UUID(), action: action, what: what, parts: parts)
        state.setPendingCleanup(pending)
        let count = "\(number(total)) mail\(total == 1 ? "" : "s")"
        var lines: [String]
        switch action {
        case .trash:
            lines = ["Move \(count) \(what) to Trash? Nothing moves until you tap Yes."]
        case .archive:
            lines = ["Archive \(count) \(what)? They leave the inbox and stay in All Mail. Nothing moves until you tap Yes."]
        }
        if parts.count > 1 {
            lines.append(parts.map { "\($0.account): \(number($0.ids.count))" }.joined(separator: ", "))
        }
        if !samples.isEmpty {
            lines.append("For example:")
            for message in samples {
                lines.append("• \(message.sender), \(Self.day(message.date, calendar: calendar, locale: locale)): \(MailFacts.shortened(message.subject, to: 70))")
            }
        }
        if action == .trash {
            lines.append("Trash keeps them 30 days, and Undo afterwards brings them back. Nothing is deleted for good.")
        }
        if !capped.isEmpty {
            lines.append("\(Self.list(capped)) has more than \(number(Self.largestClear)); this moves the newest \(number(Self.largestClear)) there - ask again for the rest.")
        }
        let text = lines.joined(separator: "\n") + Self.notes(problems, signedOut: signedOut)
        let spoken = action == .trash ? "Move \(count) to Trash?" : "Archive \(count)?"
        return MailOutput(text: text, spoken: spoken, confirmation: pending.id)
    }

    /// Yes or Cancel under a cleanup. Nil when the card is not a cleanup's.
    func answerCleanup(_ id: UUID, yes: Bool) async -> MailOutput? {
        guard let pending = state.pendingCleanup, pending.id == id else { return nil }
        state.setPendingCleanup(nil)
        guard yes else {
            return MailOutput(text: "Nothing moved. The \(number(pending.total)) mail\(pending.total == 1 ? "" : "s") \(pending.what) are where they were.")
        }
        return await runCleanup(pending)
    }

    /// The labels change in pages of at most 1000, each under the wait limit. What was done is
    /// kept for Undo, and the reply says exactly how many moved and how many did not.
    private func runCleanup(_ pending: PendingMailCleanup) async -> MailOutput {
        let service = self.service
        let total = pending.total
        let add = pending.action == .trash ? ["TRASH"] : []
        let remove = pending.action == .archive ? ["INBOX"] : []
        let verbing = pending.action == .trash ? "Moving to Trash" : "Archiving"
        var done: [PendingMailCleanup.Part] = []
        var moved = 0
        var unsure = 0
        var failures: [String] = []
        var stoppedEarly = false
        progress?.post("\(verbing): 0 of \(number(total))")
        accounts: for part in pending.parts {
            // What Undo puts back: the pages that moved, and any page whose answer never came -
            // it may have moved, and putting back mail that never moved changes nothing.
            var doneIDs: [String] = []
            defer {
                if !doneIDs.isEmpty {
                    let kept = Set(doneIDs)
                    done.append(PendingMailCleanup.Part(account: part.account, ids: doneIDs, inInbox: part.inInbox.filter { kept.contains($0) }))
                }
            }
            for chunk in Self.chunks(part.ids, of: MailLimits.largestRelabel) {
                if Task.isCancelled {
                    stoppedEarly = true
                    break accounts
                }
                do {
                    try await Wait.run(within: limits.other) {
                        try await service.relabel(account: part.account, ids: chunk, add: add, remove: remove)
                    }
                    doneIDs += chunk
                    moved += chunk.count
                    progress?.post("\(verbing): \(number(moved)) of \(number(total))")
                } catch WaitError.timedOut {
                    unsure += chunk.count
                    doneIDs += chunk
                    failures.append("Gmail didn't answer in time for \(number(chunk.count)) in \(part.account), so those may or may not have moved; I stopped there for that account.")
                    break
                } catch where Self.stopped(error) {
                    unsure += chunk.count
                    doneIDs += chunk
                    stoppedEarly = true
                    break accounts
                } catch MailError.signedOut(let who) {
                    failures.append(MailSummary.signInAgain(who))
                    break
                } catch {
                    failures.append("\(part.account) stopped: \(Self.reason(error)).")
                    break
                }
            }
        }
        progress?.post(nil)
        let record = MailCleanupRecord(id: UUID(), action: pending.action, what: pending.what, parts: done)
        let undoable = moved > 0 || unsure > 0
        if undoable { state.setLastCleanup(record) }
        let notMoved = total - moved - unsure
        var lines: [String] = []
        let place = pending.action == .trash ? "to Trash" : "out of the inbox"
        if moved == total {
            lines.append(pending.action == .trash
                         ? "Moved \(number(moved)) to Trash - recoverable for 30 days."
                         : "Archived \(number(moved)) - out of the inbox, still in All Mail.")
        } else if moved > 0 {
            lines.append(pending.action == .trash
                         ? "Moved \(number(moved)) of \(number(total)) to Trash - recoverable for 30 days."
                         : "Archived \(number(moved)) of \(number(total)) - out of the inbox, still in All Mail.")
        } else if unsure > 0 {
            lines.append("I can't confirm any of the \(number(total)) moved \(place).")
        } else {
            lines.append("None of the \(number(total)) were moved \(place).")
        }
        if notMoved > 0, moved > 0 || unsure > 0 {
            lines.append("\(number(notMoved)) were not moved.")
        }
        if unsure > 0 {
            lines.append("\(number(unsure)) may or may not have moved - Gmail stopped answering part way.")
        }
        if stoppedEarly {
            lines.append("It stopped before the end because the request was stopped.")
        }
        lines += failures
        if undoable {
            lines.append(moved > 0
                         ? "Say \"undo\" or tap Undo to put \(moved + unsure == 1 ? "it" : "them") back."
                         : "Say \"undo\" or tap Undo to put back any that did move.")
        }
        var output = MailOutput(text: lines.joined(separator: "\n"), spoken: lines.first)
        if undoable { output.undo = record.id }
        return output
    }

    // MARK: Undo

    /// Undo for the last cleanup: the ids it touched come out of Trash (and back to the inbox if
    /// they were there), or back into the inbox after an archive.
    func undoCleanup(_ token: UUID?) async -> MailOutput {
        guard let last = state.lastCleanup, token == nil || token == last.id else {
            return MailOutput(text: "There's no mail cleanup to undo.")
        }
        let service = self.service
        let total = last.total
        var restored = 0
        var failures: [String] = []
        var left: [PendingMailCleanup.Part] = []
        progress?.post("Putting back: 0 of \(number(total))")
        for part in last.parts {
            var doneIDs = Set<String>()
            let inbox = Set(part.inInbox)
            for chunk in Self.chunks(part.ids, of: MailLimits.largestRelabel) {
                do {
                    try await Wait.run(within: limits.other) {
                        switch last.action {
                        case .trash:
                            try await service.relabel(account: part.account, ids: chunk, add: [], remove: ["TRASH"])
                            let backToInbox = chunk.filter { inbox.contains($0) }
                            if !backToInbox.isEmpty {
                                try await service.relabel(account: part.account, ids: backToInbox, add: ["INBOX"], remove: [])
                            }
                        case .archive:
                            try await service.relabel(account: part.account, ids: chunk, add: ["INBOX"], remove: [])
                        }
                    }
                    doneIDs.formUnion(chunk)
                    restored += chunk.count
                    progress?.post("Putting back: \(number(restored)) of \(number(total))")
                } catch {
                    failures.append("\(part.account) stopped: \(Self.reason(error)).")
                    break
                }
            }
            let remaining = part.ids.filter { !doneIDs.contains($0) }
            if !remaining.isEmpty {
                left.append(PendingMailCleanup.Part(account: part.account, ids: remaining, inInbox: part.inInbox.filter { !doneIDs.contains($0) }))
            }
        }
        progress?.post(nil)
        if left.isEmpty {
            state.setLastCleanup(nil)
        } else {
            state.setLastCleanup(MailCleanupRecord(id: last.id, action: last.action, what: last.what, parts: left))
        }
        let back = last.action == .trash ? "out of Trash" : "back in the inbox"
        var lines: [String] = []
        if restored == total {
            lines.append("Put back \(number(restored)) mail\(restored == 1 ? "" : "s") \(last.what) - \(back).")
        } else {
            lines.append("Put back \(number(restored)) of \(number(total)) \(back); \(number(total - restored)) were not. Say \"undo the cleanup\" to try the rest again.")
        }
        lines += failures
        return MailOutput(text: lines.joined(separator: "\n"), spoken: lines.first)
    }

    static func chunks(_ ids: [String], of size: Int) -> [[String]] {
        stride(from: 0, to: ids.count, by: size).map { Array(ids[$0..<min($0 + size, ids.count)]) }
    }
}
