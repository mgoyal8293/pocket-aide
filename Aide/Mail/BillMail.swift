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

/// Reads statements, bills and payment mail in code.
enum BillMailReader {
    private static let currency = "(?<![a-z])(?:₹|rs\\.?|inr|\\$|usd|€|eur|£|gbp)"
    private static let number = "[0-9](?:[0-9,]*[0-9])?(?:\\.[0-9]{1,2})?"
    private static var amountPattern: String { "\(currency)\\s?\(number)" }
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
        let strongStatement = lower.range(of: "(?:total|minimum) (?:amount )?due", options: .regularExpression) != nil
        if strongStatement { return .statement }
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
        let labels = "(?:payment of|amount of|paid|received|credited with|credit of)"
        if let found = labelled(labels, in: text) { return found }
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

    // MARK: Dates

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let monthWord = "(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.?"

    /// The due date: "payment due date: 18-Jan-2027", "due by 10 Jan", "pay by Jan 5, 2027",
    /// "due on 18/01/2027" (day first). A year left out is the next one that makes sense from the
    /// day the mail came. Nil when there is none, or it is not a real day near the mail.
    static func dueDate(_ text: String, received: Date, calendar: Calendar) -> Date? {
        let label = "(?:payment due date|due date|due on|due by|due|pay(?:able)? by|on or before|before|by)\\s*(?:is|on|by|date)?\\s*[:\\-]?\\s*"
        let shapes = [
            "(\\d{1,2})(?:st|nd|rd|th)?[\\s\\-/.]+\(monthWord)(?:[\\s\\-/.,]+(\\d{4}|\\d{2})(?!\\d))?",
            "\(monthWord)\\s+(\\d{1,2})(?:st|nd|rd|th)?(?:,?\\s+(\\d{4}))?",
            "(\\d{1,2})[/\\-.](\\d{1,2})[/\\-.](\\d{4}|\\d{2})(?!\\d)",
        ]
        for (index, shape) in shapes.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: "\\b" + label + shape, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                func group(_ number: Int) -> String? {
                    Range(match.range(at: number), in: text).map { String(text[$0]).lowercased() }
                }
                var day: Int?
                var month: Int?
                var year: Int?
                switch index {
                case 0:
                    day = group(1).flatMap { Int($0) }
                    month = group(2).flatMap { months.firstIndex(of: $0) }.map { $0 + 1 }
                    year = group(3).flatMap { Int($0) }
                case 1:
                    month = group(1).flatMap { months.firstIndex(of: $0) }.map { $0 + 1 }
                    day = group(2).flatMap { Int($0) }
                    year = group(3).flatMap { Int($0) }
                default:
                    let first = group(1).flatMap { Int($0) } ?? 0
                    let second = group(2).flatMap { Int($0) } ?? 0
                    // Day first, as Indian banks write it; month first only when it cannot be a day.
                    if second > 12, first <= 12 {
                        day = second
                        month = first
                    } else {
                        day = first
                        month = second
                    }
                    year = group(3).flatMap { Int($0) }
                }
                if let found = date(day: day, month: month, year: year, received: received, calendar: calendar) {
                    return found
                }
            }
        }
        return nil
    }

    /// A real calendar day, from 3 days before the mail came to 75 days after it.
    static func date(day: Int?, month: Int?, year: Int?, received: Date, calendar: Calendar) -> Date? {
        guard let day, let month, (1...31).contains(day), (1...12).contains(month) else { return nil }
        let receivedYear = calendar.component(.year, from: received)
        let years: [Int]
        if let year {
            years = [year < 100 ? 2000 + year : year]
        } else {
            years = [receivedYear, receivedYear + 1]
        }
        let earliest = calendar.date(byAdding: .day, value: -3, to: calendar.startOfDay(for: received)) ?? received
        let latest = calendar.date(byAdding: .day, value: 75, to: received) ?? received
        for candidate in years {
            guard let date = calendar.date(from: DateComponents(year: candidate, month: month, day: day)),
                  calendar.component(.day, from: date) == day, calendar.component(.month, from: date) == month
            else { continue }
            if date >= earliest && date <= latest { return date }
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

/// Where the bill cycles, the mail already read for bills and the reminders changed from mail are
/// kept: Friday's own settings, on the phone.
final class BillLedger: @unchecked Sendable {
    struct Contents: Codable {
        var entries: [BillEntry] = []
        /// "account/id" of every bill mail already acted on, so none is read twice.
        var handled: [String] = []
        /// Ids of reminders a bill mail set, moved or completed - his standing ask, not a Yes.
        var changed: [String] = []
        /// How many bill mails wait for his answer after the last check.
        var waiting = 0
        var lastCheck: Date?
    }

    static let key = "billMailLedger"
    /// The most handled mail ids and changed reminder ids kept.
    static let kept = 500

    let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func read() -> Contents {
        lock.lock(); defer { lock.unlock() }
        return load()
    }

    func update(_ change: (inout Contents) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var contents = load()
        change(&contents)
        contents.handled = Array(contents.handled.suffix(Self.kept))
        contents.changed = Array(contents.changed.suffix(Self.kept))
        // Cycles more than a year old go.
        let yearAgo = Date().addingTimeInterval(-400 * 24 * 60 * 60)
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

    func noteChanged(_ reminderID: String) {
        update { contents in
            if !contents.changed.contains(reminderID) { contents.changed.append(reminderID) }
        }
    }

    /// The reminders a bill mail has set, moved or completed.
    var changedReminders: [String] {
        read().changed
    }

    static func mailKey(_ message: MailMessage) -> String {
        message.account.lowercased() + "/" + message.id
    }

    static func cardKey(_ id: UUID) -> String {
        "card:" + id.uuidString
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
        /// Mark the reminder paid.
        case markPaid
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

/// Card statements and bills from mail set or update the due reminder; payment mail marks it
/// completed - never deleted - or keeps it open when less than the amount due was paid. Matched
/// by the bank that sent it and the card's last 4 digits, on the phone; when unsure, one short
/// question with the cards to tap. Only a card's last 4 digits ever appear in a reply, reminder or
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
    /// Days before the due date the reminder comes, at `hour`.
    static let leadDays = 3
    static let hour = 9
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
    }

    struct Unsure: Equatable, Sendable {
        var question: BillQuestion?
        /// Said when there is nothing to tap: no saved card at that bank.
        var line: String?
        var message: MailMessage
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
    /// or completes the reminders it settles.
    func check() async -> Check {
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
        for message in fresh {
            await handle(message, cards: cards, into: &result)
        }
        let waiting = result.unsure.filter { $0.question != nil }.count
        ledger.update { contents in
            contents.waiting = waiting
            contents.lastCheck = today
        }
        return result
    }

    private func handle(_ message: MailMessage, cards: [StoredDocument], into result: inout Check) async {
        let bank = BillSenders.bank(sending: message)
        let biller = bank == nil ? BillSenders.biller(sending: message) : nil
        let bankCards = cards.filter { BillSenders.card($0, isFrom: message) }
        guard bank != nil || biller != nil || !bankCards.isEmpty else { return }
        guard var facts = await readFacts(message) else {
            // From a bank, but not a statement, bill or payment: not read again.
            ledger.markHandled(message)
            return
        }
        let sender = message.sender

        if let biller {
            await utility(message, facts: facts, biller: biller, into: &result)
            return
        }
        let bankName = bank?.name ?? bankCards.first.map(BillSenders.bankName) ?? sender
        let what = facts.kind == .statement ? "statement" : "payment mail"
        let about = describe(facts)
        guard !bankCards.isEmpty else {
            let ending = facts.lastFour.map { " for card ending \($0)" } ?? ""
            let which = facts.lastFour == nil ? " It doesn't say which card it is for, and" : ""
            result.unsure.append(Unsure(line: "\(sender) \(what)\(ending)\(about):\(which) no \(bankName) card is saved in Documents, so no reminder was changed. Add the card there and ask again.", message: message))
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
        await apply(message, facts: facts, card: card, into: &result)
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
    private func apply(_ message: MailMessage, facts: BillFacts, card: StoredDocument, into result: inout Check) async {
        let label = Self.label(card, lastFour: facts.lastFour)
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
                if let day = card.dueDay {
                    let question = BillQuestion(message: message, facts: facts, card: card.id, options: [
                        .init(choice: MessageChoice(id: UUID(), title: "Use the \(Self.ordinal(day))"), action: .dueDay(day)),
                        .init(choice: MessageChoice(id: UUID(), title: "Leave it"), action: .leave),
                    ])
                    result.unsure.append(Unsure(question: question, line: "The \(label) statement gives no due date I can read. Use the card's saved due day, the \(Self.ordinal(day))?", message: message))
                } else {
                    result.unsure.append(Unsure(line: "The \(label) statement gives no due date I can read, so no reminder was changed. Open the mail below to check it.", message: message))
                }
                return
            }
            if let line = await setStatement(key: BillLedger.cardKey(card.id), label: label, isCard: true, facts: facts,
                                             message: message, match: card) {
                result.lines.append(line)
            } else {
                result.problems.append(Self.noReminders)
            }
        case .payment:
            guard facts.amount != nil else {
                let question = BillQuestion(message: message, facts: facts, card: card.id, options: [
                    .init(choice: MessageChoice(id: UUID(), title: "Mark it paid"), action: .markPaid),
                    .init(choice: MessageChoice(id: UUID(), title: "Leave it open"), action: .leave),
                ])
                result.unsure.append(Unsure(question: question, line: "A payment mail from \(message.sender) for the \(label) gives no amount I can read. Mark its reminder paid?", message: message))
                return
            }
            if let line = await setPayment(key: BillLedger.cardKey(card.id), label: label, facts: facts, message: message,
                                           match: card, force: false) {
                result.lines.append(line)
            } else {
                result.problems.append(Self.noReminders)
            }
        }
    }

    /// Water, electricity, phone and property tax from a known biller: a reminder when the mail
    /// gives a due date, and completed by its payment mail.
    private func utility(_ message: MailMessage, facts: BillFacts, biller: BillSender, into result: inout Check) async {
        let key = "bill:" + biller.name.lowercased()
        let label = "\(biller.name) \(biller.kind.title)"
        switch facts.kind {
        case .statement:
            // A bill with no due date is not a reminder.
            guard facts.due != nil else { return }
            if facts.amount == nil {
                let question = BillQuestion(message: message, facts: facts, card: nil, options: [
                    .init(choice: MessageChoice(id: UUID(), title: "Set it without the amount"), action: .withoutAmount),
                    .init(choice: MessageChoice(id: UUID(), title: "Leave it"), action: .leave),
                ])
                result.unsure.append(Unsure(question: question, line: "The \(label) due \(day(facts.due ?? now())) gives no amount I can read. Set the reminder without the amount?", message: message))
                return
            }
            if let line = await setStatement(key: key, label: label, isCard: false, facts: facts, message: message, match: nil) {
                result.lines.append(line)
            } else {
                result.problems.append(Self.noReminders)
            }
        case .payment:
            guard facts.amount != nil else { return }
            if let line = await setPayment(key: key, label: label, facts: facts, message: message, match: nil, force: false) {
                result.lines.append(line)
            } else {
                result.problems.append(Self.noReminders)
            }
        }
    }

    static let noReminders = "Friday can't use Reminders, so no bill reminder was changed. Allow it in Settings > Friday > Reminders."

    // MARK: Statements

    /// Creates or updates the cycle's reminder: "HDFC card ending 4421 - Rs 12,340 due 18 Jan", at
    /// 9 AM three days before, unless he moved it. Nil when Reminders cannot be used.
    private func setStatement(key: String, label: String, isCard: Bool, facts: BillFacts, message: MailMessage,
                              match card: StoredDocument?) async -> Line? {
        guard let due = facts.due else { return nil }
        let name = title(label, amount: facts.amount, due: due)
        // Every number in the title is copied from the mail; anything else is not written.
        guard MailFacts.checked(name, against: facts.source + " " + label) else {
            ledger.markHandled(message)
            return Line(text: "\(message.sender) mail about the \(label): its amount or date did not check out against the mail, so no reminder was changed. Open the mail below.", message: message, changed: false)
        }
        guard await reminders.requestAccess() == .granted else { return nil }
        let cycle = CardDueReminders.cycle(of: due, calendar: calendar)
        let moment = reminderTime(due)
        var notes = "From the \(message.sender) mail of \(day(message.date))."
        if let amount = facts.amount { notes += " Total due \(amount.shown)." }
        if let minimum = facts.minimum { notes += " Minimum due \(minimum.shown)." }
        notes += " Set by Friday."

        // The cycle's reminder, by its link, or one made before the link was kept.
        var existing: ReminderItem?
        let linked = ledger.entry(key: key, cycle: cycle)
        if let linked, let item = try? await reminders.reminder(id: linked.reminderID) {
            existing = item
        } else if let card, let item = await unlinkedReminder(for: card, near: due) {
            existing = item
        }
        if let item = existing, item.isCompleted {
            ledger.markHandled(message)
            return Line(text: "\(name): its reminder is already marked done, so I left it.", message: message, changed: false,
                        reminderID: item.id)
        }
        do {
            if let item = existing {
                ledger.noteChanged(item.id)
                if item.title != name {
                    try await reminders.rename(id: item.id, to: name)
                }
                // He moved it himself: his time stays.
                var movedByHim = false
                if let set = linked?.setAt, let current = item.due?.date {
                    movedByHim = abs(current.timeIntervalSince(set)) > 60
                }
                var setAt = item.due?.date ?? moment
                if !movedByHim, item.due?.date != moment {
                    try await reminders.reschedule(id: item.id, to: DueDate(date: moment, hasTime: true))
                    setAt = moment
                }
                ledger.save(BillEntry(key: key, label: label, isCard: isCard, cycle: cycle, reminderID: item.id, title: name,
                                      due: due, amount: facts.amount, paid: linked?.paid, completed: false, setAt: setAt))
                ledger.markHandled(message)
                let when = movedByHim ? "kept at the time you set" : "at \(Self.time(setAt, calendar: calendar, locale: locale))"
                return Line(text: "\(name): reminder updated, \(when).", message: message, changed: true, reminderID: item.id)
            }
            let saved = try await reminders.save(ReminderDraft(title: name, due: DueDate(date: moment, hasTime: true), notes: notes))
            ledger.noteChanged(saved.id)
            ledger.save(BillEntry(key: key, label: label, isCard: isCard, cycle: cycle, reminderID: saved.id, title: name,
                                  due: due, amount: facts.amount, paid: nil, completed: false, setAt: moment))
            ledger.markHandled(message)
            return Line(text: "\(name): reminder set for \(Self.time(moment, calendar: calendar, locale: locale)).", message: message,
                        changed: true, reminderID: saved.id)
        } catch {
            return Line(text: "\(name): the reminder couldn't be saved (\(error.localizedDescription)). I'll try again next time.",
                        message: message, changed: false)
        }
    }

    /// 9 AM three days before the due day; a few minutes from now when that has passed.
    func reminderTime(_ due: Date) -> Date {
        let lead = calendar.date(byAdding: .day, value: -Self.leadDays, to: due) ?? due
        let moment = calendar.date(bySettingHour: Self.hour, minute: 0, second: 0, of: lead) ?? lead
        return moment > now() ? moment : now().addingTimeInterval(5 * 60)
    }

    /// A card's open reminder made before its link was kept: its title names the card (and no
    /// other card's last 4), and it is due within 20 days of the date.
    private func unlinkedReminder(for card: StoredDocument, near date: Date) async -> ReminderItem? {
        let start = date.addingTimeInterval(-25 * 24 * 60 * 60)
        let end = date.addingTimeInterval(25 * 24 * 60 * 60)
        guard let items = try? await reminders.reminders(matching: ReminderQuery(start: start, end: end)) else { return nil }
        let bank = BillSenders.bankName(card).lowercased()
        let title = card.title.lowercased()
        let last = card.lastFour[FieldKey.cardNumber.rawValue]
        return items.filter { item in
            guard !item.isCompleted, let due = item.due?.date, due >= start, due < end else { return false }
            let lower = item.title.lowercased()
            let names = lower.contains(title) || (lower.contains(bank) && lower.contains("card"))
            let isBill = lower.range(of: "payment|\\bdue\\b|\\bbill\\b", options: .regularExpression) != nil
            if let ending = MailFacts.cardEnding(item.title), ending != last { return false }
            return names && isBill
        }
        .min { abs(($0.due?.date ?? date).timeIntervalSince(date)) < abs(($1.due?.date ?? date).timeIntervalSince(date)) }
    }

    // MARK: Payments

    /// Marks the cycle's reminder completed, with the amount paid in its title; keeps it open and
    /// says so when less than the amount due was paid. `force` marks it paid with no amount read.
    private func setPayment(key: String, label: String, facts: BillFacts, message: MailMessage, match card: StoredDocument?,
                            force: Bool) async -> Line? {
        guard await reminders.requestAccess() == .granted else { return nil }
        let paidDay = message.date
        let window = paidDay.addingTimeInterval(-25 * 24 * 60 * 60)
        let entries = ledger.read().entries.filter { $0.key == key && !$0.completed && $0.due >= window }
            .sorted { abs($0.due.timeIntervalSince(paidDay)) < abs($1.due.timeIntervalSince(paidDay)) }
        var entry = entries.first
        var item: ReminderItem?
        if let found = entry {
            item = try? await reminders.reminder(id: found.reminderID)
        }
        if item == nil, let card, let found = await unlinkedReminder(for: card, near: paidDay.addingTimeInterval(10 * 24 * 60 * 60)) {
            item = found
            let amount = BillMailReader.totalDue(found.title)
            entry = BillEntry(key: key, label: label, isCard: true, cycle: CardDueReminders.cycle(of: found.due?.date ?? paidDay, calendar: calendar),
                              reminderID: found.id, title: found.title, due: found.due?.date ?? paidDay, amount: amount,
                              paid: nil, completed: false, setAt: found.due?.date)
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
        do {
            ledger.noteChanged(reminder.id)
            if !force, let paid = facts.amount, let due = current.amount, total < due.value {
                // Less than the amount due: it stays open, and says what was paid.
                let title = current.title + " - part paid \(paid.shown)"
                try await reminders.rename(id: reminder.id, to: title)
                current.paid = total
                ledger.save(current)
                ledger.markHandled(message)
                return Line(text: "\(label): \(paid.shown) paid of \(due.shown) due - less than the amount due, so the reminder stays open.",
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

    // MARK: The question

    /// One tap under "Which card is it?": the reminder set or completed as the tap says. Nil when
    /// the button is not a bill question's.
    func choose(_ id: UUID) async -> MailOutput? {
        guard let question = state.billQuestion,
              let option = question.options.first(where: { $0.choice.id == id })
        else { return nil }
        state.setBillQuestion(nil)
        let cards = ((try? vault.all()) ?? []).filter { $0.kind == .card }
        let message = question.message
        var facts = question.facts
        var line: Line?
        switch option.action {
        case .leave:
            ledger.markHandled(message)
            return MailOutput(text: "Left it. I won't ask about that \(message.sender) mail again.", links: [Self.link(message)])
        case .card(let cardID):
            guard let card = cards.first(where: { $0.id == cardID }) else {
                return MailOutput(text: "That card is no longer saved, so nothing changed.")
            }
            facts.lastFour = facts.lastFour ?? card.lastFour[FieldKey.cardNumber.rawValue]
            // The card is settled; the amount and date may still need a question.
            var result = Check()
            await apply(message, facts: facts, card: card, into: &result)
            if let unsure = result.unsure.first {
                if let next = unsure.question { state.setBillQuestion(next) }
                return MailOutput(text: unsure.line ?? "", links: [Self.link(message)],
                                  choices: unsure.question?.options.map(\.choice) ?? [])
            }
            line = result.lines.first
            if line == nil, let problem = result.problems.first {
                return MailOutput(text: problem)
            }
        case .withoutAmount:
            let card = question.card.flatMap { id in cards.first { $0.id == id } }
            if let card {
                line = await setStatement(key: BillLedger.cardKey(card.id), label: Self.label(card, lastFour: facts.lastFour),
                                          isCard: true, facts: facts, message: message, match: card)
            } else if let biller = BillSenders.biller(sending: message) {
                line = await setStatement(key: "bill:" + biller.name.lowercased(), label: "\(biller.name) \(biller.kind.title)",
                                          isCard: false, facts: facts, message: message, match: nil)
            }
        case .dueDay(let day):
            guard let card = question.card.flatMap({ id in cards.first { $0.id == id } }) else { break }
            facts.due = CardDueReminders.nextDue(day: day, from: message.date, calendar: calendar)
            line = await setStatement(key: BillLedger.cardKey(card.id), label: Self.label(card, lastFour: facts.lastFour),
                                      isCard: true, facts: facts, message: message, match: card)
        case .markPaid:
            guard let card = question.card.flatMap({ id in cards.first { $0.id == id } }) else { break }
            line = await setPayment(key: BillLedger.cardKey(card.id), label: Self.label(card, lastFour: facts.lastFour),
                                    facts: facts, message: message, match: card, force: true)
        }
        guard let line else {
            return MailOutput(text: Self.noReminders)
        }
        let waiting = max(0, ledger.read().waiting - 1)
        ledger.update { $0.waiting = waiting }
        var text = line.text
        if waiting > 0 {
            text += "\n\(waiting) more bill mail\(waiting == 1 ? " needs" : "s need") you - say \"check my bills\"."
        }
        return MailOutput(text: text, spoken: line.changed ? "Done." : nil, links: [Self.link(message)])
    }

    // MARK: Replies

    /// "check my bills": the check, then every bill this month and the one question, if any.
    func reply() async -> MailOutput {
        let result = await check()
        if result.noAccounts {
            return MailOutput(text: MailDesk.notConnected, spoken: "Gmail isn't connected yet.")
        }
        var lines: [String] = []
        var links: [WebLink] = []
        var seen = Set<String>()
        func link(_ message: MailMessage?) {
            guard let message, seen.insert(BillLedger.mailKey(message)).inserted else { return }
            links.append(Self.link(message))
        }
        for line in result.lines {
            lines.append("• " + line.text)
            link(line.message)
        }
        // Bills set on an earlier check that are still to come or were paid lately.
        let shownNow = Set(result.lines.compactMap(\.reminderID))
        let today = calendar.startOfDay(for: now())
        let recent = ledger.read().entries
            .filter { $0.due >= today.addingTimeInterval(-7 * 24 * 60 * 60) && !shownNow.contains($0.reminderID) }
            .sorted { $0.due < $1.due }
        for entry in recent {
            let status = entry.completed ? "paid" : (entry.paid != nil ? "part paid, still open" : "open")
            lines.append("• \(entry.title): \(status).")
        }
        var question: BillQuestion?
        var choices: [MessageChoice] = []
        for unsure in result.unsure {
            link(unsure.message)
            guard let line = unsure.line else { continue }
            if let asked = unsure.question {
                // One question at a time; the rest wait for the next check.
                if question == nil {
                    question = asked
                    choices = asked.options.map(\.choice)
                }
                continue
            }
            lines.append("• " + line)
        }
        state.setBillQuestion(question)
        var text: String
        if lines.isEmpty && question == nil {
            text = "No card statement, payment or bill mail in the last \(Self.lookBackDays) days that I haven't already handled, and no bill reminder open."
        } else {
            text = lines.isEmpty ? "" : "Bills from your mail:\n" + lines.joined(separator: "\n")
        }
        if let question, let asked = result.unsure.first(where: { $0.question == question })?.line {
            text += (text.isEmpty ? "" : "\n\n") + asked
            let more = result.unsure.filter { $0.question != nil }.count - 1
            if more > 0 {
                text += "\n(\(more) more to sort after this - say \"check my bills\" again.)"
            }
        }
        if !result.problems.isEmpty {
            text += "\n" + result.problems.joined(separator: "\n")
        }
        let changed = result.lines.filter(\.changed).count
        var spoken = changed == 0 ? "No bill reminder changed." : "\(changed) bill reminder\(changed == 1 ? "" : "s") changed."
        if question != nil { spoken += " One question about a bill mail." }
        return MailOutput(text: SensitiveText.redactedForNote(text), spoken: spoken, links: links,
                          choices: choices)
    }

    /// On opening Friday: what changed, for a line in the chat; nil when nothing did. At most
    /// once every 15 minutes.
    func checkOnOpen() async -> String? {
        if let last = ledger.read().lastCheck, now().timeIntervalSince(last) < Self.openInterval { return nil }
        let result = await check()
        let changed = result.lines.filter(\.changed)
        let asking = result.unsure.filter { $0.question != nil }.count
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
