import Foundation

/// A stretch of days a mail search is limited to.
enum MailPeriod: String, Equatable, Sendable {
    case today
    case yesterday
    case thisWeek = "this week"
    case lastWeek = "last week"
    case thisMonth = "this month"

    /// The start and end of the period on the phone's calendar.
    func range(now: Date, calendar: Calendar) -> (start: Date, end: Date?) {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .today:
            return (today, nil)
        case .yesterday:
            return (calendar.date(byAdding: .day, value: -1, to: today) ?? today, today)
        case .thisWeek:
            return (calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today, nil)
        case .lastWeek:
            let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
            return (calendar.date(byAdding: .day, value: -7, to: thisWeek) ?? thisWeek, thisWeek)
        case .thisMonth:
            return (calendar.dateInterval(of: .month, for: now)?.start ?? today, nil)
        }
    }
}

/// A search he asked for: "mails from HDFC this week", "show the Uber receipt".
struct MailSearch: Equatable, Sendable {
    var from: String?
    var words: [String] = []
    var period: MailPeriod?
    /// "show the Uber receipt": one mail is opened, not listed.
    var openOne = false
}

/// What a message asks of mail, read in code.
enum MailRequest: Equatable, Sendable {
    /// "what did I miss?", "any important mail", "check my office gmail" (with the word that
    /// may name an account).
    case summary(account: String?)
    case search(MailSearch)
    /// "anything about card bills".
    case bills
    /// "email Rahul I'll be late": everything after the command, as he said it.
    case send(String)
}

/// Reads mail requests in code. Anything it does not read completely is left to the rest of
/// Friday.
enum MailWords {
    static let mailWord = "(?:mails?|e-?mails?|gmail|inbox)"
    private static let periodWords = "(today|yesterday|this week|last week|this month)"

    /// Words after "check my ..." that describe the mail, not an account.
    private static let notAccounts: Set<String> = ["new", "latest", "recent", "unread", "important", "all", "the", "my", "last"]

    static func request(_ raw: String) -> MailRequest? {
        let text = normalized(raw)
        guard !text.isEmpty else { return nil }
        // Reminders and notes about mail ("remind me to check mail at 6") are theirs.
        if text.range(of: "\\bremind|\\breminders?\\b|^notes?\\b|^remember\\b|^save\\b", options: .regularExpression) != nil {
            return nil
        }
        if isBills(text) { return .bills }
        if let search = search(text) { return .search(search) }
        if let summary = summary(text) { return summary }
        if isBillsQuestion(text) { return .bills }
        if let rest = sendRest(raw) { return .send(rest) }
        return nil
    }

    // MARK: Summary

    private static func summary(_ text: String) -> MailRequest? {
        if text.range(of: "^(?:so |ok |okay )?what (?:did|have) i miss(?:ed)?(?: (?:in|on) (?:my )?\(mailWord))?(?: today)?$", options: .regularExpression) != nil {
            return .summary(account: nil)
        }
        if text.range(of: "^(?:any|anything|are there any|do i have any|got any|is there any|any new|any important)(?: new| important| urgent| unread)? \(mailWord)(?: today| for me)?$", options: .regularExpression) != nil
            || text.range(of: "^(?:anything|something) (?:important|new|urgent) in (?:my )?\(mailWord)$", options: .regularExpression) != nil
            || text.range(of: "^(?:my )?\(mailWord) summary$|^summary of (?:my )?\(mailWord)$|^summari[sz]e (?:my )?\(mailWord)$", options: .regularExpression) != nil
            || text.range(of: "^what(?:'s| is) (?:new )?in (?:my )?\(mailWord)$", options: .regularExpression) != nil {
            return .summary(account: nil)
        }
        let pattern = "^(?:please )?(?:check|read|show|open|go through|look at|see)(?: me)?(?: my| the)?((?: [a-z0-9@._+-]+){0,2}) \(mailWord)(?: (?:account|summary))?(?: (?:once|now|please))?$"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        let words = Range(match.range(at: 1), in: text).map { String(text[$0]) } ?? ""
        let named = words.split(separator: " ").map(String.init).filter { !notAccounts.contains($0) }
        return .summary(account: named.isEmpty ? nil : named.joined(separator: " "))
    }

    // MARK: Search

    private static let stopWords: Set<String> = [
        "the", "a", "an", "my", "any", "done", "is", "has", "have", "did", "i", "me", "about", "for", "of", "to",
        "mail", "mails", "email", "emails", "e-mail", "e-mails", "gmail", "inbox", "from", "came", "come", "arrived",
        "received", "got", "get", "there", "some", "that", "this", "please", "show", "find", "open", "read", "in", "on",
    ]

    private static func search(_ text: String) -> MailSearch? {
        // "mails from HDFC this week", "show me emails from amazon".
        if let groups = groups("^(?:please )?(?:show|find|list|get|any|search|check|read)?(?: me)?(?: (?:all|my|the|new|recent|latest))? ?\(mailWord) from (.+?)(?: \(periodWords))?$", text) {
            return MailSearch(from: cleanedName(groups[0] ?? ""), period: groups[1].flatMap(MailPeriod.init(rawValue:)))
        }
        // "did amazon mail me", "has hdfc sent me anything this week".
        if let groups = groups("^(?:did|has|have) (.+?) (?:e-?mailed|mailed|e-?mail|mail|written to|write to|sent|send)(?: me)?(?: (?:anything|something|a mail|an e-?mail|any mail))?(?: \(periodWords))?$", text) {
            return MailSearch(from: cleanedName(groups[0] ?? ""), period: groups[1].flatMap(MailPeriod.init(rawValue:)))
        }
        // "any mail from Rahul", "did I get an email about the flat".
        if let groups = groups("^(?:any|is there (?:a|an|any)|did i get (?:a|an|any)|have i got (?:a|an|any)|got (?:a|an|any))(?: new)? \(mailWord) (from|about|regarding|on) (.+?)(?: \(periodWords))?$", text) {
            let period = groups[2].flatMap(MailPeriod.init(rawValue:))
            if groups[0] == "from" {
                return MailSearch(from: cleanedName(groups[1] ?? ""), period: period)
            }
            return keywords(groups[1] ?? "").isEmpty ? nil : MailSearch(words: keywords(groups[1] ?? ""), period: period)
        }
        // "hdfc payment done mail came?".
        if let groups = groups("^(.+?) \(mailWord) (?:came|come|arrived|received|come in|has come|has arrived)(?: \(periodWords))?$", text) {
            let words = keywords(groups[0] ?? "")
            return words.isEmpty ? nil : MailSearch(words: words, period: groups[1].flatMap(MailPeriod.init(rawValue:)))
        }
        // "search my mail for the lease", "find the lease in my email".
        if let groups = groups("^(?:search|look in|look through|find in)(?: my)? \(mailWord) (?:for )?(.+)$", text) {
            let words = keywords(groups[0] ?? "")
            return words.isEmpty ? nil : MailSearch(words: words)
        }
        // "show the Uber receipt", "open the amazon invoice mail".
        if let groups = groups("^(?:please )?(?:show|open|read|find|get)(?: me)? (?:the|my|that|last|latest|the last|the latest) (.+?)$", text) {
            let rest = groups[0] ?? ""
            let mailNoun = "\\b(?:receipt|invoice|statement|order confirmation|booking confirmation|e-?mail|mail)\\b"
            let otherThing = "\\b(?:album|photos?|pictures?|screenshots?|notes?|reminders?|contacts?|coupon|news|medicines?)\\b"
            guard rest.range(of: mailNoun, options: .regularExpression) != nil,
                  rest.range(of: otherThing, options: .regularExpression) == nil
            else { return nil }
            let words = keywords(rest).filter { $0 != "mail" && $0 != "email" }
            return words.isEmpty ? nil : MailSearch(words: words, openOne: true)
        }
        return nil
    }

    // MARK: Bills

    /// "anything about card bills", "check my bills", "any bills in my mail", "are my card bills
    /// paid": the bills read from mail. "show my bills" stays with Documents.
    static func isBills(_ text: String) -> Bool {
        let mailPlace = "(?: (?:in|from|on) (?:my )?(?:mails?|e-?mails?|gmail|inbox))?"
        let patterns = [
            "^(?:anything|any|is there anything|any mail|any e-?mail|check|show|did i get any)(?: new)? (?:about|on|for|regarding|from)? ?(?:my )?(?:credit )?card (?:bills?|statements?)(?: (?:mails?|e-?mails?|came))?$",
            "^(?:please )?(?:check|scan|update|refresh|look at|go through)(?: my| the| all)?(?: credit)?(?: card)? (?:bills?|bill mails?|bill e-?mails?|statements?|card payments?)\(mailPlace)(?: (?:now|please|once|again|today))?$",
            "^(?:any|anything|did i get any|have i got any|got any)(?: new)?(?: card)? (?:bills?|bill mails?|statements?)\(mailPlace)(?: (?:today|this week|this month))?$",
            "^(?:did|has|have) (?:my |the )?(?:card )?(?:bills?|statements?) (?:come|came|arrived?)(?: in)?(?: (?:today|this week|this month))?$",
            "^(?:are|is|were|was) (?:my |the |all )?(?:my )?(?:card )?bills? paid(?: (?:this month|yet))?$",
            "^(?:my )?(?:card )?bills? status$|^status of (?:my )?(?:card )?bills?$|^bills? from (?:my )?(?:mails?|e-?mails?|gmail)$",
        ]
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// A question about bills in his own words, however it is put: "can you check if any of
    /// credit card bill that I have not paid in emails?", "any credit card bill pending?", "did I
    /// pay my HDFC card", "unpaid bills in my mail", "which bills are due this week". It names a
    /// card or bills together with mail, a bill, due, paid, unpaid or pending - and that makes it
    /// about bills from mail, even when it names a card. Asking to see a card ("show my HDFC
    /// card", "what is my Amex card number") stays with Documents, and saying he paid ("paid the
    /// hdfc bill") or asking for a reminder is not a question about bills.
    static func isBillsQuestion(_ text: String) -> Bool {
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        // Saying, not asking: "paid the hdfc bill", "pay the bill", "add new card", "save card ...".
        let saying = "^(?:i |i've |ive |i have |just )?(?:paid|pay|add|save|store|keep|scan|upload|import|delete|remove|move|set|create|make|cancel|mark|note|send|share|forward|whats ?app|text|message|e-?mail|mail)\\b"
        guard !has(saying) else { return false }
        // "When did we last pay the gas bill?" is a question for his notes, as Documents leaves it.
        guard !has("\\bwhen (?:did|was|were)\\b|\\blast time\\b") else { return false }
        // A card's own details are Documents' to show, behind Face ID.
        guard !has("\\b(?:numbers?|cvv|cvc|pin|expiry|expires?|expiring|details?|reveal|limit)\\b") else { return false }
        guard !has("\\b(?:gift|sim|memory|sd|business|visiting|report|greeting|greetings|birthday) cards?\\b") else { return false }
        let card = has("\\bcards?\\b")
        let bills = has("\\b(?:bills?|statements?)\\b")
        let mail = has("\\b(?:mails?|e-?mails?|gmail|inbox)\\b")
        let paidOrDue = has("\\b(?:due|dues|paid|unpaid|not paid|pay|payments?|pending|outstanding|overdue|status)\\b")
        if card && (bills || mail || paidOrDue) { return true }
        if bills && (mail || paidOrDue) { return true }
        return mail && has("\\b(?:unpaid|overdue|outstanding)\\b")
    }

    // MARK: Send

    /// "email Rahul I'll be late" -> "Rahul I'll be late", in his own words and case.
    static func sendRest(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2019}", with: "'")
        let pattern = "^(?:please )?(?:send (?:an? )?e-?mail to|send (?:an? )?mail to|write (?:an? )?e-?mail to|drop (?:an? )?(?:mail|e-?mail) to|e-?mail|mail)\\s+(.+)$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        let rest = String(text[range]).trimmingCharacters(in: .whitespaces)
        let first = rest.split(separator: " ").first.map { $0.lowercased() } ?? ""
        let notNames: Set<String> = ["from", "about", "summary", "me", "the", "my", "inbox", "app", "settings", "account", "accounts", "for", "of", "to", "is", "was"]
        guard !notNames.contains(first), rest.split(separator: " ").count >= 2 || rest.contains("@") else { return nil }
        return rest
    }

    // MARK: Helpers

    static func normalized(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: "?!.").union(.whitespacesAndNewlines))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    /// The search words in a phrase, without the small words.
    static func keywords(_ phrase: String) -> [String] {
        phrase.split(whereSeparator: { $0 == " " || $0 == "," })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
            .filter { !$0.isEmpty && !stopWords.contains($0) }
    }

    private static func cleanedName(_ name: String) -> String? {
        let words = name.split(separator: " ").map(String.init).filter { !["the", "my", "a", "an"].contains($0) }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// The capture groups of `pattern` in `text`, nil for a group that did not take part.
    private static func groups(_ pattern: String, _ text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<max(match.numberOfRanges, 2)).map { index in
            guard index < match.numberOfRanges else { return nil }
            return Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
