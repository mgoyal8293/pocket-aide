import Foundation

// MARK: Who sends bills

/// What a bill is for.
enum BillKind: String, Codable, Equatable, Sendable {
    case card
    case electricity
    case water
    case phone
    case propertyTax

    /// "phone bill", as a reminder names it.
    var title: String {
        switch self {
        case .card: return "card"
        case .electricity: return "electricity bill"
        case .water: return "water bill"
        case .phone: return "phone bill"
        case .propertyTax: return "property tax"
        }
    }
}

/// A bank or biller Friday knows by the name or address its mail comes from.
struct BillSender: Equatable, Sendable {
    /// "HDFC", "Airtel".
    let name: String
    let kind: BillKind
    /// Patterns, any of which in the sender's name or address (lowercased) names it.
    let patterns: [String]

    /// Whether this text - a sender's name and address, or a card's saved bank - names it.
    func named(in text: String) -> Bool {
        let lower = text.lowercased()
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }
}

/// The banks and billers whose mail is read for bills. A card is matched to its bank by its
/// saved bank (or its title) naming the same bank as the mail's sender.
enum BillSenders {
    private static func bank(_ name: String, _ patterns: [String]) -> BillSender {
        BillSender(name: name, kind: .card, patterns: patterns)
    }

    static let banks: [BillSender] = [
        bank("HDFC", ["hdfc"]),
        bank("ICICI", ["icici"]),
        bank("SBI", ["(?<![a-z])sbi", "sbicard"]),
        bank("Axis", ["axis ?bank", "(?<![a-z])axis(?![a-z])"]),
        bank("Kotak", ["kotak"]),
        bank("American Express", ["american ?express", "(?<![a-z])amex", "aexp"]),
        bank("Citi", ["citibank", "(?<![a-z])citi(?![a-z])"]),
        bank("Standard Chartered", ["standard ?chartered", "stanchart", "(?<![a-z])sc\\.com"]),
        bank("HSBC", ["hsbc"]),
        bank("IndusInd", ["indusind"]),
        bank("Yes Bank", ["yes ?bank"]),
        bank("IDFC FIRST", ["idfc"]),
        bank("RBL", ["(?<![a-z])rbl"]),
        bank("AU Bank", ["au ?bank", "au small finance"]),
        bank("OneCard", ["one ?card", "getonecard"]),
        bank("Bank of Baroda", ["bank of baroda", "bobcard", "bobfinancial"]),
        bank("Federal Bank", ["federal ?bank"]),
        bank("Chase", ["(?<![a-z])chase(?![a-z])"]),
        bank("Capital One", ["capital ?one"]),
        bank("Discover", ["(?<![a-z])discover(?![a-z])"]),
        bank("Barclays", ["barclay"]),
        bank("Bank of America", ["bank ?of ?america", "(?<![a-z])bofa(?![a-z])"]),
        bank("Wells Fargo", ["wells ?fargo"]),
    ]

    static let billers: [BillSender] = [
        BillSender(name: "BESCOM", kind: .electricity, patterns: ["bescom"]),
        BillSender(name: "Tata Power", kind: .electricity, patterns: ["tata ?power"]),
        BillSender(name: "Adani Electricity", kind: .electricity, patterns: ["adani ?electricity"]),
        BillSender(name: "MSEDCL", kind: .electricity, patterns: ["msedcl", "mahadiscom", "mahavitaran"]),
        BillSender(name: "BSES", kind: .electricity, patterns: ["(?<![a-z])bses"]),
        BillSender(name: "TANGEDCO", kind: .electricity, patterns: ["tangedco", "(?<![a-z])tneb"]),
        BillSender(name: "CESC", kind: .electricity, patterns: ["(?<![a-z])cesc"]),
        BillSender(name: "Torrent Power", kind: .electricity, patterns: ["torrent ?power"]),
        BillSender(name: "KSEB", kind: .electricity, patterns: ["(?<![a-z])kseb"]),
        BillSender(name: "BWSSB", kind: .water, patterns: ["bwssb"]),
        BillSender(name: "Delhi Jal Board", kind: .water, patterns: ["delhi ?jal", "(?<![a-z])djb(?![a-z])"]),
        BillSender(name: "Jal Board", kind: .water, patterns: ["jal ?board"]),
        BillSender(name: "Airtel", kind: .phone, patterns: ["airtel"]),
        BillSender(name: "Jio", kind: .phone, patterns: ["(?<![a-z])jio(?![a-z])", "reliance ?jio"]),
        BillSender(name: "Vi", kind: .phone, patterns: ["vodafone", "(?<![a-z])myvi\\.in", "(?<![a-z])vi\\.in"]),
        BillSender(name: "BSNL", kind: .phone, patterns: ["bsnl"]),
        BillSender(name: "ACT Fibernet", kind: .phone, patterns: ["act ?fibernet", "actcorp"]),
        BillSender(name: "BBMP", kind: .propertyTax, patterns: ["bbmp"]),
        BillSender(name: "MCGM", kind: .propertyTax, patterns: ["mcgm", "brihanmumbai"]),
        BillSender(name: "GHMC", kind: .propertyTax, patterns: ["ghmc"]),
        BillSender(name: "Municipal Corporation", kind: .propertyTax, patterns: ["municipal ?corporation"]),
    ]

    /// The sender's name and address, as matched.
    static func sender(_ message: MailMessage) -> String {
        message.fromName + " " + message.fromAddress
    }

    /// The bank that sent this mail, if Friday knows it.
    static func bank(sending message: MailMessage) -> BillSender? {
        banks.first { $0.named(in: sender(message)) }
    }

    static func biller(sending message: MailMessage) -> BillSender? {
        billers.first { $0.named(in: sender(message)) }
    }

    /// Whether a saved card is from the bank that sent this mail: its saved bank, or else its
    /// title, names the same bank. A bank Friday does not know matches by its first word.
    static func card(_ card: StoredDocument, isFrom message: MailMessage) -> Bool {
        let saved = (card.field(.bank) ?? "").trimmingCharacters(in: .whitespaces)
        for text in [saved, card.title] where !text.isEmpty {
            if let known = banks.first(where: { $0.named(in: text) }) {
                return known.named(in: sender(message))
            }
        }
        guard let word = (saved.isEmpty ? card.title : saved).lowercased()
            .split(whereSeparator: { !$0.isLetter }).first.map(String.init), word.count >= 3
        else { return false }
        return sender(message).lowercased().contains(word)
    }

    /// "HDFC": the bank's short name for a card, from its saved bank or title.
    static func bankName(_ card: StoredDocument) -> String {
        let saved = (card.field(.bank) ?? "").trimmingCharacters(in: .whitespaces)
        for text in [saved, card.title] where !text.isEmpty {
            if let known = banks.first(where: { $0.named(in: text) }) { return known.name }
        }
        if !saved.isEmpty { return saved }
        return card.title.split(separator: " ").first.map(String.init) ?? card.title
    }
}

// MARK: What a bill mail says

/// An amount as it will be shown ("Rs 12,340"), with its value for comparing.
struct BillAmount: Codable, Equatable, Sendable {
    var shown: String
    var value: Decimal
}

/// What code read from one bill mail. Every amount and date was copied from the mail's own words.
struct BillFacts: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case statement
        case payment
    }

    var kind: Kind
    var lastFour: String?
    /// The total due on a statement or bill, or the amount paid on a payment mail.
    var amount: BillAmount?
    var minimum: BillAmount?
    var due: Date?
    /// The text it was read from: the subject, Gmail's snippet and, when needed, the body.
    var source: String
}

/// Reads statements, bills and payment mail in code. Amounts are found with `MailFacts`'s own
/// amount pattern and dates with `PictureNoteFacts`'s date reader.
enum BillMailReader {
    private static var amountPattern: String { "(?<![a-z])" + MailFacts.amountPattern }
    private static let notAmount = "[^0-9₹$€£]"

    /// "payment received", "thank you for your payment", "credited to your card".
    private static let paymentWords = [
        "payment (?:of [^.]{0,40}?)?(?:has been |was |is )?(?:received|credited|successful|processed)",
        "received (?:your|a|the) payment", "thank you for (?:your|the) payment", "thanks for (?:your|the) payment",
        "credited to your (?:credit )?card", "payment received", "we have received",
    ]
    private static let statementWords = [
        "statement", "total (?:amount )?due", "minimum (?:amount )?due", "payment due date", "amount due",
        "due date", "bill (?:is )?(?:generated|due|ready)", "your bill", "bill amount", "amount payable", "bill of",
    ]

    static func kind(_ text: String) -> BillFacts.Kind? {
        let lower = text.lowercased()
        func says(_ patterns: [String]) -> Bool {
            patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
        }
        // A statement names what is due; a payment mail what was paid.
        if lower.range(of: "(?:total|minimum) (?:amount )?due", options: .regularExpression) != nil { return .statement }
        if says(paymentWords) { return .payment }
        if says(statementWords) { return .statement }
        return nil
    }

    /// The facts in a bill mail, or nil when it is neither a statement, a bill nor a payment.
    static func read(_ text: String, received: Date, calendar: Calendar) -> BillFacts? {
        let flat = MailFacts.squeezed(MailFacts.decoded(text))
        guard let kind = kind(flat) else { return nil }
        var facts = BillFacts(kind: kind, lastFour: lastFour(flat), source: flat)
        switch kind {
        case .statement:
            facts.amount = totalDue(flat)
            facts.minimum = labelled("(?:minimum|min\\.?) (?:amount )?(?:due|payable|payment)", in: flat)
            facts.due = dueDate(flat, received: received, calendar: calendar)
        case .payment:
            facts.amount = paid(flat)
        }
        return facts
    }

    /// The card's last four digits: "ending 4421", "XX4421", or the end of a full number.
    static func lastFour(_ text: String) -> String? {
        if let ending = MailFacts.cardEnding(text) { return ending }
        let pattern = "(?<!\\d)(?:\\d{4}[ -]?){3}(\\d{4})(?!\\d)|(?<!\\d)\\d{4}[ -]?\\d{6}[ -]?\\d(\\d{4})(?!\\d)"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        for group in 1..<match.numberOfRanges {
            if let range = Range(match.range(at: group), in: text) { return String(text[range]) }
        }
        return nil
    }

    /// The total due; never the minimum. With no label, the one amount the mail holds.
    static func totalDue(_ text: String) -> BillAmount? {
        let labels = "(?<!minimum )(?<!min )(?<!min\\. )(?:total amount due|total due|total outstanding|total amount payable|amount payable|outstanding amount|statement balance|bill amount|amount due|due amount|bill of|your bill of)"
        if let found = labelled(labels, in: text) { return found }
        let all = amounts(text)
        return all.count == 1 ? all[0] : nil
    }

    /// The amount paid: "payment of Rs 5,000", "Rs 5,000 has been credited", or the one amount.
    static func paid(_ text: String) -> BillAmount? {
        if let found = labelled("(?:payment of|amount of|paid|received|credited with|credit of)", in: text) { return found }
        let after = "(\(amountPattern))\\s*(?:has been |was |is )?(?:received|credited|paid)"
        if let regex = try? NSRegularExpression(pattern: after, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range(at: 1), in: text) {
            return amount(String(text[range]))
        }
        let all = amounts(text)
        return all.count == 1 ? all[0] : nil
    }

    /// The first amount within a few words after a label.
    static func labelled(_ label: String, in text: String) -> BillAmount? {
        let pattern = "\(label)\(notAmount){0,30}?(\(amountPattern))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return amount(String(text[range]))
    }

    /// Every distinct amount, in order.
    static func amounts(_ text: String) -> [BillAmount] {
        guard let regex = try? NSRegularExpression(pattern: amountPattern, options: [.caseInsensitive]) else { return [] }
        var seen = Set<String>()
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text), let found = amount(String(text[range])),
                  seen.insert(found.shown).inserted
            else { return nil }
            return found
        }
    }

    /// "₹12,340" -> "Rs 12,340"; the digits exactly as written. Nil when it does not read as a
    /// sensible amount.
    static func amount(_ written: String) -> BillAmount? {
        guard let start = written.firstIndex(where: \.isNumber) else { return nil }
        let digits = String(written[start...]).trimmingCharacters(in: .whitespaces)
        let symbol = written[..<start].lowercased().trimmingCharacters(in: .whitespaces)
        let prefix: String
        switch symbol {
        case "$", "usd": prefix = "$"
        case "€", "eur": prefix = "€"
        case "£", "gbp": prefix = "£"
        default: prefix = "Rs "
        }
        // Commas only between groups of digits: "12,340", "1,23,456", never "1,2".
        let whole = digits.split(separator: ".").first.map(String.init) ?? digits
        let groups = whole.split(separator: ",", omittingEmptySubsequences: false)
        if groups.count > 1, groups.dropFirst().contains(where: { $0.count != 2 && $0.count != 3 }) || groups.last?.count != 3 {
            return nil
        }
        guard let value = Decimal(string: digits.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX")),
              value > 0, value < 100_000_000
        else { return nil }
        return BillAmount(shown: prefix + digits, value: value)
    }

    /// The due date: the date written straight after "payment due date", "due by", "pay by" and
    /// the like, read by `PictureNoteFacts.dates` (day first, as Indian banks write it; a year left
    /// out is the next one). Nil when there is none, or it is not a real day from 3 days before
    /// the mail came to 75 days after.
    static func dueDate(_ text: String, received: Date, calendar: Calendar) -> Date? {
        let label = "\\b(?:payment due date|due date|due on|due by|due|pay(?:able)? by|on or before|before|by)\\s*(?:is|on|by|date)?\\s*[:\\-]?\\s*"
        guard let regex = try? NSRegularExpression(pattern: label, options: [.caseInsensitive]) else { return nil }
        let source = text as NSString
        let earliest = calendar.date(byAdding: .day, value: -3, to: calendar.startOfDay(for: received)) ?? received
        let latest = calendar.date(byAdding: .day, value: 75, to: received) ?? received
        let from = NoteDay(earliest, calendar: calendar)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let after = source.substring(from: match.range.location + match.range.length)
            let mentions = PictureNoteFacts.dates(in: String(after.prefix(32)), today: from, dayFirst: true)
            guard let mention = mentions.first(where: { $0.range.location == 0 }),
                  let date = calendar.date(from: DateComponents(year: mention.day.year, month: mention.day.month, day: mention.day.day)),
                  date >= earliest, date <= latest
            else { continue }
            return date
        }
        return nil
    }
}

// MARK: The link between a card, its bill and its reminder

/// One bill cycle Friday has a reminder for: a card's (or a biller's) bill due in one month, the
/// reminder made for it, and what the mail said.
struct BillEntry: Codable, Equatable, Sendable {
    /// "card:<the card's id>", or "bill:<biller>".
    var key: String
    /// "HDFC card ending 4421", "Airtel phone bill".
    var label: String
    var isCard: Bool
    /// "2027-01": the month the bill is due in.
    var cycle: String
    /// The Reminders app's id for its reminder.
    var reminderID: String
    /// The reminder's title as Friday set it, before any "paid" was added.
    var title: String
    var due: Date
    var amount: BillAmount?
    /// What has been paid towards it, added up from the payment mail.
    var paid: Decimal?
    var completed = false
    /// The reminder's time as Friday last set it; a different time now means he moved it.
    var setAt: Date?
}

/// Where the bill cycles and the mail already read for bills are kept: Friday's own settings, on
/// the phone. One lock for every copy, so two desks never write over each other.
final class BillLedger: @unchecked Sendable {
    struct Contents: Codable {
        var entries: [BillEntry] = []
        /// "account/id" of every bill mail already acted on, so none is read twice.
        var handled: [String] = []
        /// How many bill mails wait for his answer after the last check.
        var waiting = 0
        var lastCheck: Date?
    }

    static let key = "billMailLedger"
    /// The most handled mail ids kept.
    static let kept = 500
    private static let lock = NSLock()

    let defaults: UserDefaults
    /// Friday's clock, so old cycles go by the same time everything else uses.
    let now: @Sendable () -> Date

    init(defaults: UserDefaults, now: @escaping @Sendable () -> Date) {
        self.defaults = defaults
        self.now = now
    }

    func read() -> Contents {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return load()
    }

    func update(_ change: (inout Contents) -> Void) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var contents = load()
        change(&contents)
        contents.handled = Array(contents.handled.suffix(Self.kept))
        // Cycles more than about a year old go.
        let yearAgo = now().addingTimeInterval(-400 * 24 * 60 * 60)
        contents.entries.removeAll { $0.due < yearAgo }
        if let data = try? JSONEncoder().encode(contents) {
            defaults.set(data, forKey: Self.key)
        }
    }

    private func load() -> Contents {
        guard let data = defaults.data(forKey: Self.key),
              let contents = try? JSONDecoder().decode(Contents.self, from: data)
        else { return Contents() }
        return contents
    }

    func entry(key: String, cycle: String) -> BillEntry? {
        read().entries.first { $0.key == key && $0.cycle == cycle }
    }

    func save(_ entry: BillEntry) {
        update { contents in
            contents.entries.removeAll { $0.key == entry.key && $0.cycle == entry.cycle }
            contents.entries.append(entry)
        }
    }

    func isHandled(_ message: MailMessage) -> Bool {
        read().handled.contains(Self.mailKey(message))
    }

    func markHandled(_ message: MailMessage) {
        let key = Self.mailKey(message)
        update { contents in
            if !contents.handled.contains(key) { contents.handled.append(key) }
        }
    }

    static func mailKey(_ message: MailMessage) -> String {
        message.account.lowercased() + "/" + message.id
    }

    static func cardKey(_ id: UUID) -> String {
        "card:" + id.uuidString
    }
}

/// One bill check, tap or Yes at a time across the app: the check on opening Friday, the morning
/// one and "check my bills" never act on the same mail twice.
actor BillGate {
    static let shared = BillGate()
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

// MARK: Reading the mail and setting the reminders

/// The question waiting about one bill mail, and what each button under it does.
struct BillQuestion: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        /// The mail is for this card.
        case card(UUID)
        /// Set the reminder without an amount.
        case withoutAmount
        /// Use the card's saved due day.
        case dueDay(Int)
        /// Leave it: the mail is not asked about again.
        case leave
    }

    struct Option: Equatable, Sendable {
        let choice: MessageChoice
        let action: Action
    }

    let message: MailMessage
    let facts: BillFacts
    /// The card already settled, when the question is about the amount or date.
    let card: UUID?
    let options: [Option]
}

/// A change to a reminder that already exists - updated by a statement, completed or marked part
/// paid by a payment - waiting for Yes because he asked in the chat.
struct PendingBillChange: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case statement
        /// `force`: marked paid with no amount read, as he asked.
        case payment(force: Bool)
    }

    let kind: Kind
    let key: String
    let label: String
    let isCard: Bool
    let facts: BillFacts
    let message: MailMessage
    let card: UUID?
    /// The due day he picked from the card, when the mail gave none.
    var dueFromCard: Int? = nil
}

/// The changes on one Yes and Cancel card.
struct PendingBillChanges: Equatable, Sendable {
    let id: UUID
    let changes: [PendingBillChange]
}

/// Card statements and bills from mail set or update the due reminder; payment mail marks it
/// completed - never deleted - or keeps it open when less than the amount due was paid. Matched
/// by the bank that sent it and the card's last 4 digits, on the phone; when unsure, one short
/// question with the cards to tap. On opening Friday and before the morning notice it acts by
/// itself, as he asked; asked in the chat, a new reminder is made at once and any change to one
/// that exists waits for Yes. Only a card's last 4 digits ever appear in a reply, reminder or
/// notice, and none of it reaches the on-device model.
struct BillDesk {
    let service: any MailService
    let vault: DocumentVault
    let reminders: any ReminderStore
    let ledger: BillLedger
    let state: MailConversationState
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date
    let limits: WaitLimits

    /// How far back mail is read for bills.
    static let lookBackDays = 45
    /// The most messages read per account for one check.
    static let perAccount = 25
    /// A check on opening Friday runs at most this often.
    static let openInterval: TimeInterval = 15 * 60

    /// What one check did, each line with the mail it came from.
    struct Line: Equatable, Sendable {
        var text: String
        var message: MailMessage?
        /// True when a reminder was set, updated or completed.
        var changed: Bool
        /// The reminder it is about.
        var reminderID: String?
        /// The change it describes, waiting for Yes.
        var pending: PendingBillChange?
    }

    struct Unsure: Equatable, Sendable {
        var question: BillQuestion?
        /// What is said: the question, or why nothing was done.
        var line: String?
        var message: MailMessage
        /// What the mail said, when it is from a bank whose card is not saved in Documents: still
        /// a card bill found in mail, listed with whether it is paid.
        var facts: BillFacts? = nil
    }

    struct Check: Equatable, Sendable {
        var lines: [Line] = []
        var unsure: [Unsure] = []
        var problems: [String] = []
        var noAccounts = false
        var read = 0
    }

    // MARK: The check

    /// Reads the bill mail of the last 45 days not acted on yet, oldest first, and sets, updates
    /// or completes the reminders it settles. With `confirm`, a change to a reminder that exists
    /// is left waiting for Yes instead.
    func check(confirm: Bool = false) async -> Check {
        await BillGate.shared.enter()
        let result = await unlockedCheck(confirm: confirm)
        await BillGate.shared.leave()
        return result
    }

    private func unlockedCheck(confirm: Bool) async -> Check {
        var result = Check()
        let accounts = await service.accounts().filter { !$0.needsSignIn }
        guard !accounts.isEmpty else {
            result.noAccounts = true
            return result
        }
        let today = now()
        let query = MailQuery(anyWords: ["statement", "payment", "bill", "amount due", "credited", "due date"],
                              after: today.addingTimeInterval(-Double(Self.lookBackDays) * 24 * 60 * 60))
        var found: [MailMessage] = []
        let service = self.service
        for account in accounts {
            let address = account.address
            do {
                let listing = try await Wait.run(within: limits.other) {
                    try await service.list(account: address, query: query, limit: Self.perAccount)
                }
                found += listing.messages
            } catch MailError.signedOut(let who) {
                result.problems.append(MailSummary.signInAgain(who))
            } catch {
                result.problems.append("Couldn't read \(address): \(MailDesk.reason(error)).")
            }
        }
        let cards = ((try? vault.all()) ?? []).filter { $0.kind == .card }
        let fresh = found.filter { !$0.isBulk && !ledger.isHandled($0) }.sorted { $0.date < $1.date }
        result.read = fresh.count
        for message in fresh where !ledger.isHandled(message) {
            await handle(message, cards: cards, confirm: confirm, into: &result)
        }
        let waiting = result.unsure.filter { $0.question != nil }.count + result.lines.filter { $0.pending != nil }.count
        ledger.update { contents in
            contents.waiting = waiting
            contents.lastCheck = today
        }
        return result
    }

    private func handle(_ message: MailMessage, cards: [StoredDocument], confirm: Bool, into result: inout Check) async {
        let bank = BillSenders.bank(sending: message)
        let biller = bank == nil ? BillSenders.biller(sending: message) : nil
        let bankCards = cards.filter { BillSenders.card($0, isFrom: message) }
        guard bank != nil || biller != nil || !bankCards.isEmpty else { return }
        guard var facts = await readFacts(message) else {
            // From a bank or biller, but not a statement, bill or payment: not read again.
            ledger.markHandled(message)
            return
        }
        let sender = message.sender

        if let biller {
            await utility(message, facts: facts, biller: biller, confirm: confirm, into: &result)
            return
        }
        let bankName = bank?.name ?? bankCards.first.map(BillSenders.bankName) ?? sender
        let what = facts.kind == .statement ? "statement" : "payment mail"
        let about = describe(facts)
        guard !bankCards.isEmpty else {
            let ending = facts.lastFour.map { " for card ending \($0)" } ?? ""
            let which = facts.lastFour == nil ? " It doesn't say which card it is for, and" : ""
            result.unsure.append(Unsure(line: "\(sender) \(what)\(ending)\(about):\(which) no \(bankName) card is saved in Documents, so no reminder was changed. Add the card there and ask again.", message: message, facts: facts))
            return
        }
        let matched = facts.lastFour.map { last in bankCards.filter { $0.lastFour[FieldKey.cardNumber.rawValue] == last } } ?? []
        guard matched.count == 1, let card = matched.first else {
            let reason: String
            if let last = facts.lastFour, matched.isEmpty {
                reason = "The \(sender) \(what)\(about) is for card ending \(last), and no saved \(bankName) card ends \(last)."
            } else if facts.lastFour != nil {
                reason = "The \(sender) \(what)\(about) matches more than one saved card."
            } else {
                reason = "The \(sender) \(what)\(about) doesn't say which card it is for."
            }
            let options = bankCards.map { card in
                BillQuestion.Option(choice: MessageChoice(id: UUID(), title: Self.cardTitle(card)), action: .card(card.id))
            } + [BillQuestion.Option(choice: MessageChoice(id: UUID(), title: "None of these"), action: .leave)]
            let question = BillQuestion(message: message, facts: facts, card: nil, options: options)
            result.unsure.append(Unsure(question: question, line: reason + " Which card is it?", message: message))
            return
        }
        facts.lastFour = facts.lastFour ?? card.lastFour[FieldKey.cardNumber.rawValue]
        await apply(message, facts: facts, card: card, confirm: confirm, into: &result)
    }

    /// The facts, read from the subject and snippet, and from the body when they leave out
    /// something it needs. The body is not kept.
    private func readFacts(_ message: MailMessage) async -> BillFacts? {
        let short = message.subject + ". " + message.snippet
        let first = BillMailReader.read(short, received: message.date, calendar: calendar)
        if let first, first.amount != nil, first.lastFour != nil || BillSenders.biller(sending: message) != nil,
           first.kind == .payment || first.due != nil {
            return first
        }
        let service = self.service
        let body: String
        do {
            body = try await Wait.run(within: limits.other) {
                try await service.body(account: message.account, id: message.id)
            }
        } catch {
            return first
        }
        guard !body.isEmpty else { return first }
        return BillMailReader.read(short + " " + body, received: message.date, calendar: calendar) ?? first
    }

    /// A settled card: the statement sets its reminder, the payment completes it, or one short
    /// question when the amount or date does not read.
    private func apply(_ message: MailMessage, facts: BillFacts, card: StoredDocument, confirm: Bool,
                       into result: inout Check) async {
        let label = Self.label(card, lastFour: facts.lastFour)
        let key = BillLedger.cardKey(card.id)
        switch facts.kind {
        case .statement:
            if facts.amount == nil, let due = facts.due {
                let question = BillQuestion(message: message, facts: facts, card: card.id, options: [
                    .init(choice: MessageChoice(id: UUID(), title: "Set it without the amount"), action: .withoutAmount),
                    .init(choice: MessageChoice(id: UUID(), title: "Leave it"), action: .leave),
                ])
                result.unsure.append(Unsure(question: question, line: "The \(label) statement due \(day(due)) gives no amount I can read. Set the reminder without the amount?", message: message))
                return
            }
            guard facts.due != nil else {
                if let saved = card.dueDay {
                    let question = BillQuestion(message: message, facts: facts, card: card.id, options: [
                        .init(choice: MessageChoice(id: UUID(), title: "Use the \(Self.ordinal(saved))"), action: .dueDay(saved)),
                        .init(choice: MessageChoice(id: UUID(), title: "Leave it"), action: .leave),
                    ])
                    result.unsure.append(Unsure(question: question, line: "The \(label) statement gives no due date I can read. Use the card's saved due day, the \(Self.ordinal(saved))?", message: message))
                } else {
                    result.unsure.append(Unsure(line: "The \(label) statement gives no due date I can read, so no reminder was changed. Open the mail below to check it.", message: message))
                }
                return
            }
            let change = PendingBillChange(kind: .statement, key: key, label: label, isCard: true, facts: facts, message: message, card: card.id)
            append(await setStatement(change, confirm: confirm), into: &result)
        case .payment:
            // No amount read: marked paid only on his Yes, never by itself.
            let force = facts.amount == nil
            let change = PendingBillChange(kind: .payment(force: force), key: key, label: label, isCard: true, facts: facts,
                                           message: message, card: card.id)
            append(await setPayment(change, confirm: confirm || force), into: &result)
        }
    }

    /// Water, electricity, phone and property tax from a known biller: a reminder when the mail
    /// gives a due date, and completed by its payment mail.
    private func utility(_ message: MailMessage, facts: BillFacts, biller: BillSender, confirm: Bool, into result: inout Check) async {
        let key = "bill:" + biller.name.lowercased()
        let label = "\(biller.name) \(biller.kind.title)"
        switch facts.kind {
        case .statement:
            // A bill with no due date is not a reminder.
            guard let due = facts.due else { return }
            if facts.amount == nil {
                let question = BillQuestion(message: message, facts: facts, card: nil, options: [
                    .init(choice: MessageChoice(id: UUID(), title: "Set it without the amount"), action: .withoutAmount),
                    .init(choice: MessageChoice(id: UUID(), title: "Leave it"), action: .leave),
                ])
                result.unsure.append(Unsure(question: question, line: "The \(label) due \(day(due)) gives no amount I can read. Set the reminder without the amount?", message: message))
                return
            }
            let change = PendingBillChange(kind: .statement, key: key, label: label, isCard: false, facts: facts, message: message, card: nil)
            append(await setStatement(change, confirm: confirm), into: &result)
        case .payment:
            guard facts.amount != nil else { return }
            let change = PendingBillChange(kind: .payment(force: false), key: key, label: label, isCard: false, facts: facts,
                                           message: message, card: nil)
            append(await setPayment(change, confirm: confirm), into: &result)
        }
    }

    private func append(_ line: Line?, into result: inout Check) {
        if let line {
            result.lines.append(line)
        } else {
            result.problems.append(Self.noReminders)
        }
    }

    static let noReminders = "Friday can't use Reminders, so no bill reminder was changed. Allow it in Settings > Friday > Reminders."

    private func savedCard(_ id: UUID?) -> StoredDocument? {
        guard let id else { return nil }
        return ((try? vault.all()) ?? []).first { $0.id == id }
    }

    // MARK: Statements

    /// Creates or updates the cycle's reminder: "HDFC card ending 4421 - Rs 12,340 due 18 Jan", at
    /// 9 AM three days before, unless he moved it. With `confirm`, an existing reminder is left as
    /// it is and the line waits for Yes. Nil when Reminders cannot be used.
    private func setStatement(_ change: PendingBillChange, confirm: Bool) async -> Line? {
        let facts = change.facts
        let message = change.message
        let label = change.label
        guard let due = facts.due else { return nil }
        let name = title(label, amount: facts.amount, due: due)
        // Every number in the title is copied from the mail - or, for a due day he picked, from the
        // card - and anything else is not written.
        let checkedAgainst = facts.source + " " + label + (change.dueFromCard.map { " \($0)" } ?? "")
        guard MailFacts.checked(name, against: checkedAgainst) else {
            ledger.markHandled(message)
            return Line(text: "\(message.sender) mail about the \(label): its amount or date did not check out against the mail, so no reminder was changed. Open the mail below.", message: message, changed: false)
        }
        guard await reminders.requestAccess() == .granted else { return nil }
        let cycle = CardDueReminders.cycle(of: due, calendar: calendar)
        let moment = CardDueReminders.moment(due: due, now: now(), calendar: calendar)

        // The cycle's reminder, by its link, or one made before the link was kept.
        var existing: ReminderItem?
        let linked = ledger.entry(key: change.key, cycle: cycle)
        if let linked, let item = try? await reminders.reminder(id: linked.reminderID) {
            existing = item
        } else if let card = savedCard(change.card), let item = await unlinkedReminder(for: card, near: due) {
            existing = item
        }
        if let item = existing, item.isCompleted {
            ledger.markHandled(message)
            return Line(text: "\(name): its reminder is already marked done, so I left it.", message: message, changed: false,
                        reminderID: item.id)
        }
        // He moved it himself: his time stays.
        var movedByHim = false
        if let item = existing, let set = linked?.setAt, let current = item.due?.date {
            movedByHim = abs(current.timeIntervalSince(set)) > 60
        }
        if let item = existing, confirm {
            guard item.title != name || (!movedByHim && item.due?.date != moment) else {
                ledger.markHandled(message)
                return Line(text: "\(name): its reminder already says this.", message: message, changed: false, reminderID: item.id)
            }
            let when = movedByHim ? "keeping the time you set" : "at \(Self.time(moment, calendar: calendar, locale: locale))"
            return Line(text: "\(name): its reminder \"\(item.title)\" will be updated to this, \(when).", message: message,
                        changed: false, reminderID: item.id, pending: change)
        }
        var notes = "From the \(message.sender) mail of \(day(message.date))."
        if let amount = facts.amount { notes += " Total due \(amount.shown)." }
        if let minimum = facts.minimum { notes += " Minimum due \(minimum.shown)." }
        notes += " Set by Friday."
        do {
            if let item = existing {
                if item.title != name {
                    try await reminders.rename(id: item.id, to: name)
                }
                var setAt = item.due?.date ?? moment
                if !movedByHim, item.due?.date != moment {
                    try await reminders.reschedule(id: item.id, to: DueDate(date: moment, hasTime: true))
                    setAt = moment
                }
                ledger.save(BillEntry(key: change.key, label: label, isCard: change.isCard, cycle: cycle, reminderID: item.id, title: name,
                                      due: due, amount: facts.amount, paid: linked?.paid, completed: false, setAt: setAt))
                ledger.markHandled(message)
                let when = movedByHim ? "kept at the time you set" : "at \(Self.time(setAt, calendar: calendar, locale: locale))"
                return Line(text: "\(name): reminder updated, \(when).", message: message, changed: true, reminderID: item.id)
            }
            let saved = try await reminders.save(ReminderDraft(title: name, due: DueDate(date: moment, hasTime: true), notes: notes))
            ledger.save(BillEntry(key: change.key, label: label, isCard: change.isCard, cycle: cycle, reminderID: saved.id, title: name,
                                  due: due, amount: facts.amount, paid: nil, completed: false, setAt: moment))
            ledger.markHandled(message)
            return Line(text: "\(name): reminder set for \(Self.time(moment, calendar: calendar, locale: locale)).", message: message,
                        changed: true, reminderID: saved.id)
        } catch {
            return Line(text: "\(name): the reminder couldn't be saved (\(error.localizedDescription)). I'll try again next time.",
                        message: message, changed: false)
        }
    }

    /// A card's open reminder made before its link was kept: its title names the card (and no
    /// other card's last 4), and it is due within 25 days of the date.
    private func unlinkedReminder(for card: StoredDocument, near date: Date) async -> ReminderItem? {
        let start = date.addingTimeInterval(-25 * 24 * 60 * 60)
        let end = date.addingTimeInterval(25 * 24 * 60 * 60)
        guard let items = try? await reminders.reminders(matching: ReminderQuery(start: start, end: end)) else { return nil }
        let bank = BillSenders.bankName(card).lowercased()
        let cardTitle = card.title.lowercased()
        let last = card.lastFour[FieldKey.cardNumber.rawValue]
        return items.filter { item in
            guard !item.isCompleted, let due = item.due?.date, due >= start, due < end else { return false }
            let lower = item.title.lowercased()
            let names = lower.contains(cardTitle) || (lower.contains(bank) && lower.contains("card"))
            let isBill = lower.range(of: "payment|\\bdue\\b|\\bbill\\b", options: .regularExpression) != nil
            if let ending = MailFacts.cardEnding(item.title), ending != last { return false }
            return names && isBill
        }
        .min { abs(($0.due?.date ?? date).timeIntervalSince(date)) < abs(($1.due?.date ?? date).timeIntervalSince(date)) }
    }

    // MARK: Payments

    /// Marks the cycle's reminder completed, with the amount paid in its title; keeps it open and
    /// says so when less than the amount due was paid. With `confirm`, nothing changes and the
    /// line waits for Yes.
    private func setPayment(_ change: PendingBillChange, confirm: Bool) async -> Line? {
        let facts = change.facts
        let message = change.message
        let label = change.label
        let force: Bool
        if case .payment(let forced) = change.kind { force = forced } else { force = false }
        guard await reminders.requestAccess() == .granted else { return nil }
        let paidDay = message.date
        let window = paidDay.addingTimeInterval(-25 * 24 * 60 * 60)
        let entries = ledger.read().entries.filter { $0.key == change.key && !$0.completed && $0.due >= window }
            .sorted { abs($0.due.timeIntervalSince(paidDay)) < abs($1.due.timeIntervalSince(paidDay)) }
        var entry = entries.first
        var item: ReminderItem?
        if let found = entry {
            item = try? await reminders.reminder(id: found.reminderID)
        }
        if item == nil, let card = savedCard(change.card),
           let found = await unlinkedReminder(for: card, near: paidDay.addingTimeInterval(10 * 24 * 60 * 60)) {
            item = found
            entry = BillEntry(key: change.key, label: label, isCard: true,
                              cycle: CardDueReminders.cycle(of: found.due?.date ?? paidDay, calendar: calendar),
                              reminderID: found.id, title: found.title, due: found.due?.date ?? paidDay,
                              amount: BillMailReader.totalDue(found.title), paid: nil, completed: false, setAt: found.due?.date)
        }
        let paidText = facts.amount.map { "\($0.shown) paid" } ?? "Paid"
        guard var current = entry, let reminder = item else {
            ledger.markHandled(message)
            return Line(text: "\(label): \(paidText) (mail of \(day(paidDay))). There was no open reminder for it, so nothing changed.", message: message, changed: false)
        }
        if reminder.isCompleted {
            current.completed = true
            ledger.save(current)
            ledger.markHandled(message)
            return Line(text: "\(label): \(paidText). Its reminder was already marked done.", message: message, changed: false,
                        reminderID: reminder.id)
        }
        let total = (current.paid ?? 0) + (facts.amount?.value ?? 0)
        let partPaid: (paid: BillAmount, due: BillAmount)?
        if !force, let paid = facts.amount, let due = current.amount, total < due.value {
            partPaid = (paid, due)
        } else {
            partPaid = nil
        }
        if confirm {
            let text: String
            if let partPaid {
                text = "\(label): \(partPaid.paid.shown) paid of \(partPaid.due.shown) due - less than the amount due, so its reminder would stay open, marked part paid."
            } else if force {
                text = "A payment mail from \(message.sender) for the \(label) gives no amount I can read. Mark its reminder \"\(reminder.title)\" paid?"
            } else {
                text = "\(label): \(paidText) - its reminder \"\(reminder.title)\" will be marked completed, kept with its history."
            }
            return Line(text: text, message: message, changed: false, reminderID: reminder.id, pending: change)
        }
        do {
            if let partPaid {
                // Less than the amount due: it stays open, and says what was paid.
                try await reminders.rename(id: reminder.id, to: current.title + " - part paid \(partPaid.paid.shown)")
                current.paid = total
                ledger.save(current)
                ledger.markHandled(message)
                return Line(text: "\(label): \(partPaid.paid.shown) paid of \(partPaid.due.shown) due - less than the amount due, so the reminder stays open.",
                            message: message, changed: true, reminderID: reminder.id)
            }
            let suffix = facts.amount.map { " - paid \($0.shown)" } ?? " - paid"
            try await reminders.rename(id: reminder.id, to: current.title + suffix)
            try await reminders.complete(id: reminder.id)
            current.paid = total
            current.completed = true
            ledger.save(current)
            ledger.markHandled(message)
            return Line(text: "\(label): \(paidText) - reminder marked completed (kept in Reminders with its history).", message: message,
                        changed: true, reminderID: reminder.id)
        } catch {
            return Line(text: "\(label): \(paidText), but the reminder couldn't be changed (\(error.localizedDescription)). I'll try again next time.", message: message, changed: false)
        }
    }

    // MARK: The question, and Yes

    /// One tap under "Which card is it?": a new reminder is set, or the change to one that exists
    /// is put on a Yes and Cancel card. Nil when the button is not a bill question's.
    func choose(_ id: UUID) async -> MailOutput? {
        guard let question = state.billQuestion,
              let option = question.options.first(where: { $0.choice.id == id })
        else { return nil }
        await BillGate.shared.enter()
        let output = await unlockedChoose(question, option: option)
        await BillGate.shared.leave()
        return output
    }

    private func unlockedChoose(_ question: BillQuestion, option: BillQuestion.Option) async -> MailOutput {
        state.setBillQuestion(nil)
        let message = question.message
        guard !ledger.isHandled(message) else {
            return MailOutput(text: "That \(message.sender) mail has already been dealt with, so nothing changed.", links: [Self.link(message)])
        }
        var facts = question.facts
        var result = Check()
        switch option.action {
        case .leave:
            ledger.markHandled(message)
            settleOne()
            return MailOutput(text: "Left it. I won't ask about that \(message.sender) mail again.", links: [Self.link(message)])
        case .card(let cardID):
            guard let card = savedCard(cardID) else {
                return MailOutput(text: "That card is no longer saved, so nothing changed.")
            }
            facts.lastFour = facts.lastFour ?? card.lastFour[FieldKey.cardNumber.rawValue]
            // The card is settled; the amount and date may still need a question.
            await apply(message, facts: facts, card: card, confirm: true, into: &result)
            if let unsure = result.unsure.first {
                if let next = unsure.question { state.setBillQuestion(next) }
                return MailOutput(text: unsure.line ?? "", links: [Self.link(message)],
                                  choices: unsure.question?.options.map(\.choice) ?? [])
            }
        case .withoutAmount:
            if let card = savedCard(question.card) {
                let change = PendingBillChange(kind: .statement, key: BillLedger.cardKey(card.id), label: Self.label(card, lastFour: facts.lastFour),
                                               isCard: true, facts: facts, message: message, card: card.id)
                append(await setStatement(change, confirm: true), into: &result)
            } else if let biller = BillSenders.biller(sending: message) {
                let change = PendingBillChange(kind: .statement, key: "bill:" + biller.name.lowercased(), label: "\(biller.name) \(biller.kind.title)",
                                               isCard: false, facts: facts, message: message, card: nil)
                append(await setStatement(change, confirm: true), into: &result)
            }
        case .dueDay(let saved):
            guard let card = savedCard(question.card) else { break }
            facts.due = CardDueReminders.nextDue(day: saved, from: message.date, calendar: calendar)
            let change = PendingBillChange(kind: .statement, key: BillLedger.cardKey(card.id), label: Self.label(card, lastFour: facts.lastFour),
                                           isCard: true, facts: facts, message: message, card: card.id, dueFromCard: saved)
            append(await setStatement(change, confirm: true), into: &result)
        }
        guard let line = result.lines.first else {
            return MailOutput(text: result.problems.first ?? Self.noReminders)
        }
        if let pending = line.pending {
            let card = PendingBillChanges(id: UUID(), changes: [pending])
            state.setBillChanges(card)
            return MailOutput(text: line.text + "\n" + Self.askYes, spoken: "Change the bill reminder?", links: [Self.link(message)],
                              confirmation: card.id)
        }
        settleOne()
        return MailOutput(text: withWaiting(line.text), spoken: line.changed ? "Done." : nil, links: [Self.link(message)])
    }

    static let askYes = "Nothing changes until you tap Yes."

    /// Yes or Cancel under the reminder changes from bill mail. Nil when the card is not theirs.
    func answer(_ id: UUID, yes: Bool) async -> MailOutput? {
        guard let pending = state.billChanges, pending.id == id else { return nil }
        await BillGate.shared.enter()
        let output = await unlockedAnswer(pending, yes: yes)
        await BillGate.shared.leave()
        return output
    }

    private func unlockedAnswer(_ pending: PendingBillChanges, yes: Bool) async -> MailOutput {
        state.setBillChanges(nil)
        let links = pending.changes.map { Self.link($0.message) }
        guard yes else {
            // Left as they are, and not offered again.
            for change in pending.changes { ledger.markHandled(change.message) }
            return MailOutput(text: "Left the bill reminders as they are. Nothing changed.", links: links)
        }
        var lines: [String] = []
        for change in pending.changes {
            // Already acted on since the card was shown (the check on opening Friday): not twice.
            guard !ledger.isHandled(change.message) else {
                lines.append("\(change.label): already dealt with, so nothing more changed.")
                continue
            }
            let line: Line?
            switch change.kind {
            case .statement: line = await setStatement(change, confirm: false)
            case .payment: line = await setPayment(change, confirm: false)
            }
            lines.append(line?.text ?? Self.noReminders)
        }
        let waiting = max(0, ledger.read().waiting - pending.changes.count)
        ledger.update { $0.waiting = waiting }
        return MailOutput(text: withWaiting(SensitiveText.redactedForNote(lines.joined(separator: "\n"))), spoken: "Done.", links: links)
    }

    /// One question answered: one fewer waiting.
    private func settleOne() {
        let waiting = max(0, ledger.read().waiting - 1)
        ledger.update { $0.waiting = waiting }
    }

    private func withWaiting(_ text: String) -> String {
        let waiting = ledger.read().waiting
        guard waiting > 0 else { return text }
        return text + "\n\(waiting) more bill mail\(waiting == 1 ? " needs" : "s need") you - say \"check my bills\"."
    }

    // MARK: Replies

    /// "check my bills": new reminders set, changes to existing ones on one Yes and Cancel card,
    /// every bill still to come, and the one question, if any.
    /// "due tomorrow", "due this week": the days a bills question asks about (the same windows the
    /// cards' due days use), or nil when it names no days ("credit card dues pending?" asks about
    /// every bill still owed).
    static func askedDue(_ text: String, now: Date, calendar: Calendar) -> (interval: DateInterval, words: String)? {
        let tokens = FuzzyWords.tokens(text)
        guard tokens.contains(where: { $0 == "due" || $0 == "dues" }) else { return nil }
        let lower = tokens.joined(separator: " ")
        guard lower.range(of: "\\b(?:today|tomorrow|tmrw|tomorow|(?:this|next) (?:week|month))\\b", options: .regularExpression) != nil
        else { return nil }
        return DocumentRequest.dueWindow(tokens, now: now, calendar: calendar)
    }

    /// `due`: the days he asked about ("which bills are due this week"); only bills due then are
    /// listed.
    func reply(due window: (interval: DateInterval, words: String)? = nil) async -> MailOutput {
        let result = await check(confirm: true)
        if result.noAccounts {
            // Said plainly: no account at all, or every one signed out.
            let signedOut = await service.accounts().filter(\.needsSignIn).map(\.address)
            guard !signedOut.isEmpty else {
                return MailOutput(text: MailDesk.notConnected, spoken: "Gmail isn't connected yet.")
            }
            let text = "I can't check your bills: no mail account is signed in. " + signedOut.map(MailSummary.signInAgain).joined(separator: " ")
            return MailOutput(text: text, spoken: "I can't check your bills: Gmail needs you to sign in again.")
        }
        var lines: [String] = []
        var links: [WebLink] = []
        var seen = Set<String>()
        func link(_ message: MailMessage?) {
            guard let message, seen.insert(BillLedger.mailKey(message)).inserted else { return }
            links.append(Self.link(message))
        }
        let pending = result.lines.compactMap(\.pending)
        for line in result.lines {
            lines.append("• " + line.text)
            link(line.message)
        }
        // Bills set before that are still to come or were paid lately.
        let shownNow = Set(result.lines.compactMap(\.reminderID))
        let today = calendar.startOfDay(for: now())
        // Card bills are all listed below, each with whether it is paid; other bills here.
        let recent = ledger.read().entries
            .filter { !$0.isCard && $0.due >= today.addingTimeInterval(-7 * 24 * 60 * 60) && !shownNow.contains($0.reminderID) }
            .filter { entry in window.map { entry.due >= $0.interval.start && entry.due < $0.interval.end } ?? true }
            .sorted { $0.due < $1.due }
        for entry in recent {
            let status = entry.completed ? "paid" : (entry.paid != nil ? "part paid, still open" : "open")
            lines.append("• \(entry.title): \(status).")
        }
        // One question at a time, and none while a Yes card is shown; the rest wait for the next check.
        var question: BillQuestion?
        for unsure in result.unsure {
            link(unsure.message)
            guard let line = unsure.line else { continue }
            if let asked = unsure.question {
                if question == nil, pending.isEmpty { question = asked }
                continue
            }
            lines.append("• " + line)
        }
        state.setBillQuestion(question)
        var text = lines.isEmpty ? "" : "Bills from your mail:\n" + lines.joined(separator: "\n")
        let cards = cardBills(pending: pending, unsaved: result.unsure, due: window?.interval)
        if let window {
            text += (text.isEmpty ? "" : "\n\n") + (cards.isEmpty
                ? "No card bill in your mail is due \(window.words)."
                : "Card bills due \(window.words):\n" + cards.map { "• " + $0 }.joined(separator: "\n"))
        } else if !cards.isEmpty {
            text += (text.isEmpty ? "" : "\n\n") + "Card bills in your mail, last \(Self.lookBackDays) days:\n"
                + cards.map { "• " + $0 }.joined(separator: "\n")
        }
        if window == nil && lines.isEmpty && cards.isEmpty && question == nil {
            text = "No credit card bill found in your mail in the last \(Self.lookBackDays) days, and no other bill mail I haven't already handled."
        }
        var confirmation: UUID?
        if !pending.isEmpty {
            let card = PendingBillChanges(id: UUID(), changes: pending)
            state.setBillChanges(card)
            confirmation = card.id
            text += "\n\n" + Self.askYes
        } else {
            state.setBillChanges(nil)
        }
        if let question, let asked = result.unsure.first(where: { $0.question == question })?.line {
            text += (text.isEmpty ? "" : "\n\n") + asked
        }
        let asking = result.unsure.filter { $0.question != nil }.count - (question == nil ? 0 : 1)
        if asking > 0 {
            text += "\n(\(asking) more bill mail\(asking == 1 ? "" : "s") to sort after this - say \"check my bills\" again.)"
        }
        if !result.problems.isEmpty {
            text += "\n" + result.problems.joined(separator: "\n")
        }
        let changed = result.lines.filter(\.changed).count
        let unpaid = cards.filter { $0.hasSuffix(": unpaid") || $0.hasSuffix(": unpaid, overdue") }.count
        var spoken = cards.isEmpty ? "" : (unpaid == 0 ? "No card bill unpaid. " : "\(unpaid) card bill\(unpaid == 1 ? "" : "s") unpaid. ")
        spoken += changed == 0 ? "No bill reminder changed." : "\(changed) bill reminder\(changed == 1 ? "" : "s") set."
        if !pending.isEmpty { spoken += " Change \(pending.count) more?" }
        if question != nil { spoken += " One question about a bill mail." }
        return MailOutput(text: SensitiveText.redactedForNote(text), spoken: spoken, links: links,
                          confirmation: confirmation, choices: question?.options.map(\.choice) ?? [])
    }

    /// Each card bill read from mail in the last 45 days - bank, last 4, amount and due date as
    /// its reminder says them - and whether it is paid, part paid or unpaid, by the payment mail
    /// read so far. A payment mail waiting for his Yes is counted as he will see it after Yes.
    /// With `due`, only the bills due in those days.
    func cardBills(pending: [PendingBillChange], unsaved: [Unsure] = [], due window: DateInterval? = nil) -> [String] {
        let today = calendar.startOfDay(for: now())
        let since = today.addingTimeInterval(-Double(Self.lookBackDays) * 24 * 60 * 60)
        struct Row {
            var key: String
            var cycle: String
            var title: String
            var due: Date
            var amount: BillAmount?
            var paid: Decimal?
            var completed: Bool
            var waitsForYes = false
        }
        var rows = ledger.read().entries.filter { $0.isCard && $0.due >= since }.map {
            Row(key: $0.key, cycle: $0.cycle, title: $0.title, due: $0.due, amount: $0.amount, paid: $0.paid, completed: $0.completed)
        }
        // A statement whose reminder change waits for Yes is still a bill found in mail.
        for change in pending where change.isCard && change.kind == .statement {
            guard let due = change.facts.due else { continue }
            let cycle = CardDueReminders.cycle(of: due, calendar: calendar)
            if let index = rows.firstIndex(where: { $0.key == change.key && $0.cycle == cycle }) {
                rows[index].title = title(change.label, amount: change.facts.amount, due: due)
                rows[index].amount = change.facts.amount ?? rows[index].amount
            } else {
                rows.append(Row(key: change.key, cycle: cycle, title: title(change.label, amount: change.facts.amount, due: due),
                                due: due, amount: change.facts.amount, paid: nil, completed: false))
            }
        }
        // From a bank whose card is not saved: no reminder, but still a card bill in his mail,
        // paid when that bank's payment mail for the same last 4 covers it.
        let fromBanks = unsaved.compactMap { item -> (bank: String, facts: BillFacts, date: Date)? in
            guard let facts = item.facts, item.question == nil else { return nil }
            return (BillSenders.bank(sending: item.message)?.name ?? item.message.sender, facts, item.message.date)
        }
        for statement in fromBanks where statement.facts.kind == .statement {
            guard let due = statement.facts.due, due >= since else { continue }
            let label = "\(statement.bank) card" + (statement.facts.lastFour.map { " ending \($0)" } ?? "")
            let paid = fromBanks.filter { payment in
                payment.facts.kind == .payment && payment.bank == statement.bank && payment.date >= statement.date
                    && payment.facts.lastFour == statement.facts.lastFour
            }.compactMap { $0.facts.amount?.value }.reduce(Decimal(0), +)
            let complete = paid > 0 && statement.facts.amount.map { paid >= $0.value } ?? (paid > 0)
            rows.append(Row(key: "mail:" + label, cycle: CardDueReminders.cycle(of: due, calendar: calendar),
                            title: title(label, amount: statement.facts.amount, due: due), due: due,
                            amount: statement.facts.amount, paid: paid > 0 ? paid : nil, completed: complete))
        }
        var lines: [String] = []
        for change in pending where change.isCard {
            guard case .payment = change.kind else { continue }
            let paidDay = change.message.date
            let open = rows.indices.filter { rows[$0].key == change.key && !rows[$0].completed }
                .min { abs(rows[$0].due.timeIntervalSince(paidDay)) < abs(rows[$1].due.timeIntervalSince(paidDay)) }
            guard let index = open, let paid = change.facts.amount else {
                // A payment with no bill read has no due day to put in a window asked about.
                guard window == nil else { continue }
                let amount = change.facts.amount.map { " of \($0.shown)" } ?? ""
                lines.append("\(change.label): a payment\(amount) found in mail (\(day(paidDay))), no bill for it read yet")
                continue
            }
            let total = (rows[index].paid ?? 0) + paid.value
            rows[index].paid = total
            rows[index].waitsForYes = true
            if let due = rows[index].amount, total < due.value {
                continue
            }
            rows[index].completed = true
        }
        for row in rows.sorted(by: { $0.due < $1.due }) where window.map({ row.due >= $0.start && row.due < $0.end }) ?? true {
            let status: String
            if row.completed {
                status = row.waitsForYes ? "paid (by the payment mail; tap Yes to mark its reminder done)" : "paid"
            } else if let paid = row.paid, paid > 0 {
                let of = row.amount.map { " of \($0.shown)" } ?? ""
                status = "part paid - \(Self.shown(paid, like: row.amount)) paid\(of)"
            } else {
                status = row.due < today ? "unpaid, overdue" : "unpaid"
            }
            lines.append("\(row.title): \(status)")
        }
        return lines.map(SensitiveText.redactedForNote)
    }

    /// "Rs 5,000": an amount added up from payment mail, with the currency of the bill.
    static func shown(_ value: Decimal, like amount: BillAmount?) -> String {
        let prefix = amount.map { String($0.shown.prefix { !$0.isNumber }) } ?? "Rs "
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        formatter.maximumFractionDigits = 2
        return prefix + (formatter.string(from: NSDecimalNumber(decimal: value)) ?? "\(value)")
    }

    /// On opening Friday: what changed, for a line in the chat; nil when nothing did. At most
    /// once every 15 minutes.
    func checkOnOpen() async -> String? {
        if let last = ledger.read().lastCheck, now().timeIntervalSince(last) < Self.openInterval { return nil }
        let result = await check()
        let changed = result.lines.filter(\.changed)
        let asking = result.unsure.filter { $0.question != nil }.count + result.lines.filter { $0.pending != nil }.count
        guard !changed.isEmpty || asking > 0 else { return nil }
        var lines = changed.map { "• " + $0.text }
        if asking > 0 {
            lines.append("\(asking) bill mail\(asking == 1 ? " needs" : "s need") you - say \"check my bills\".")
        }
        return SensitiveText.redactedForNote("Bills from mail:\n" + lines.joined(separator: "\n"))
    }

    /// "2 card bills due this week, 1 paid" for the summary and the morning notice; nil when
    /// there is nothing to say.
    func summaryLine() -> String? {
        let contents = ledger.read()
        let today = calendar.startOfDay(for: now())
        // Today through the same weekday next week.
        let weekEnd = calendar.date(byAdding: .day, value: 8, to: today) ?? today
        let week = contents.entries.filter { $0.due >= today && $0.due < weekEnd }
        var parts: [String] = []
        let cards = week.filter(\.isCard)
        if !cards.isEmpty {
            let paid = cards.filter(\.completed).count
            parts.append("\(cards.count) card bill\(cards.count == 1 ? "" : "s") due this week" + (paid > 0 ? ", \(paid) paid" : ""))
        }
        let others = week.filter { !$0.isCard }
        if !others.isEmpty {
            let paid = others.filter(\.completed).count
            parts.append("\(others.count) other bill\(others.count == 1 ? "" : "s") due this week" + (paid > 0 ? ", \(paid) paid" : ""))
        }
        if contents.waiting > 0 {
            parts.append("\(contents.waiting) bill mail\(contents.waiting == 1 ? " needs" : "s need") you")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    // MARK: Helpers

    /// "HDFC card ending 4421": the bank and the last 4, never more of the number.
    static func label(_ card: StoredDocument, lastFour: String?) -> String {
        let last = lastFour ?? card.lastFour[FieldKey.cardNumber.rawValue]
        let ending = (last?.isEmpty == false) ? " ending \(last ?? "")" : ""
        return "\(BillSenders.bankName(card)) card\(ending)"
    }

    /// "HDFC Regalia (ending 1234)", for a button.
    static func cardTitle(_ card: StoredDocument) -> String {
        guard let last = card.lastFour[FieldKey.cardNumber.rawValue], !last.isEmpty else { return card.title }
        return "\(card.title) (ending \(last))"
    }

    /// "HDFC card ending 4421 - Rs 12,340 due 18 Jan".
    func title(_ label: String, amount: BillAmount?, due: Date) -> String {
        "\(label) - " + (amount.map { "\($0.shown) " } ?? "") + "due \(day(due))"
    }

    /// " (Rs 8,200 due 10 Jan)", or nothing when neither was read.
    func describe(_ facts: BillFacts) -> String {
        var parts: [String] = []
        if let amount = facts.amount { parts.append(facts.kind == .payment ? "\(amount.shown) paid" : amount.shown) }
        if let due = facts.due { parts.append("due \(day(due))") }
        return parts.isEmpty ? "" : " (" + parts.joined(separator: " ") + ")"
    }

    /// "18 Jan", in the same words on every phone.
    func day(_ date: Date) -> String {
        Self.day(date, calendar: calendar)
    }

    static func day(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }

    static func time(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("jmmEEEdMMM")
        return formatter.string(from: date)
    }

    static func ordinal(_ day: Int) -> String {
        let suffix: String
        switch day % 100 {
        case 11, 12, 13: suffix = "th"
        default:
            switch day % 10 {
            case 1: suffix = "st"
            case 2: suffix = "nd"
            case 3: suffix = "rd"
            default: suffix = "th"
            }
        }
        return "\(day)\(suffix)"
    }

    static func link(_ message: MailMessage) -> WebLink {
        WebLink(title: "\(message.sender): \(MailFacts.shortened(SensitiveText.redactedForNote(message.subject), to: 48))", url: message.webLink)
    }
}
