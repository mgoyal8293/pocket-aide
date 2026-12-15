import Foundation

/// What code reads from a message's headers and snippet: the sender, the amounts and due dates,
/// the card's last four digits, and whether it needs him. Every fact is copied from the message's
/// own words and checked against them before it is shown.
enum MailFacts {
    // MARK: Headers

    /// `"HDFC Bank" <alerts@bank.example>` -> ("HDFC Bank", "alerts@bank.example").
    static func sender(_ header: String) -> (name: String, address: String) {
        let text = header.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
            let address = String(text[text.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
            var name = String(text[..<open]).trimmingCharacters(in: .whitespaces)
            name = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return (name, address)
        }
        return ("", text)
    }

    /// Gmail's snippet comes HTML-escaped ("don&#39;t").
    static func decoded(_ text: String) -> String {
        var result = text
        let named = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&nbsp;": " "]
        for (entity, value) in named {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        // Numeric entities: &#8377; (₹), &#x20B9;.
        guard let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") else { return result }
        let source = result as NSString
        var output = ""
        var last = 0
        for match in regex.matches(in: result, range: NSRange(location: 0, length: source.length)) {
            output += source.substring(with: NSRange(location: last, length: match.range.location - last))
            let hex = source.substring(with: match.range(at: 1)) == "x"
            let digits = source.substring(with: match.range(at: 2))
            if let value = UInt32(digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(value) {
                output += String(Character(scalar))
            } else {
                output += source.substring(with: match.range)
            }
            last = match.range.location + match.range.length
        }
        output += source.substring(from: last)
        return output
    }

    // MARK: Facts

    /// An amount with its currency: "₹12,340", "Rs. 1,250.50", "$40". Bill mail reads with it too.
    static let amountPattern = "(?:₹|Rs\\.?|INR|\\$|USD|€|EUR|£|GBP)\\s?[0-9](?:[0-9,]*[0-9])?(?:\\.[0-9]{1,2})?"
    private static let monthName = "(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\\.?"
    private static var datePattern: String {
        "(?:\\d{1,2}(?:st|nd|rd|th)?\\s+\(monthName)(?:,?\\s+\\d{4})?|\(monthName)\\s+\\d{1,2}(?:st|nd|rd|th)?(?:,?\\s+\\d{4})?|\\d{1,2}[/-]\\d{1,2}[/-]\\d{2,4})"
    }

    /// Amounts as written in the message: "₹12,340", "Rs. 1,250.50", "$40".
    static func amounts(_ text: String) -> [String] {
        unique(all(amountPattern, in: text))
    }

    /// A due date as written: "due 5 Jan", "due by Jan 5, 2027", "payment due date: 05/01/2027".
    static func dueDate(_ text: String) -> String? {
        let pattern = "\\b(?:due(?: date)?|pay by|payable by|due on|due by|before)\\s*(?:on|by|date)?\\s*:?\\s*(\(datePattern))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }

    /// The card's last four digits, when the message names them: "card ending 4321", "XX4321".
    static func cardEnding(_ text: String) -> String? {
        let pattern = "(?:ending(?: in| with)?|ends(?: in| with)?|xx+|\\*{2,}|x{4}[ -]?x{4}[ -]?x{4}[ -]?)\\s*(\\d{4})\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }

    /// Whether every number in `line` is copied from `source`: names and subjects are copied
    /// whole, so this catches any date or amount that was not.
    static func checked(_ line: String, against source: String) -> Bool {
        let flatSource = squeezed(source)
        return all("\\d[\\d,.:/]*\\d|\\d", in: line).allSatisfy { flatSource.contains($0) }
    }

    // MARK: One line per message

    /// The digest's one line: the subject, with the due date and amount from the message added
    /// when the subject does not already say them. Nothing of the body beyond these facts.
    static func line(subject: String, snippet: String) -> String {
        var line = shortened(subject.isEmpty ? "(no subject)" : subject, to: 70)
        let source = subject + " " + snippet
        var facts: [String] = []
        if let due = dueDate(source), !line.lowercased().contains(due.lowercased()) {
            facts.append("due \(due)")
        }
        if let amount = amounts(source).first, !line.contains(amount) {
            facts.append(amount)
        }
        if !facts.isEmpty {
            line += " - " + facts.joined(separator: ", ")
        }
        return checked(line, against: source) ? line : shortened(subject, to: 70)
    }

    /// Words that ask him to do something.
    private static let actionWords = [
        "\\bdue\\b", "\\bpay\\b", "\\bpayment\\b", "\\bstatement\\b", "\\bbill\\b", "\\binvoice\\b", "\\boverdue\\b",
        "\\bplease\\b", "\\breply\\b", "\\brespond\\b", "\\bconfirm", "\\bverify\\b", "\\baction required\\b",
        "\\bdeadline\\b", "\\brsvp\\b", "\\bapprove", "\\bsign\\b", "\\brequest", "\\burgent\\b", "\\bexpir",
        "\\breminder\\b", "\\bmeeting\\b", "\\bcan you\\b", "\\bcould you\\b",
    ]

    /// Whether a message needs him: never Promotions or Social; otherwise one Gmail marked
    /// important, one from a person (no category label, not a no-reply sender), or one that
    /// asks him to do something.
    static func needsYou(_ message: MailMessage) -> Bool {
        if message.isBulk { return false }
        let text = (message.subject + " " + message.snippet).lowercased()
        let asks = message.subject.contains("?") || actionWords.contains { text.range(of: $0, options: .regularExpression) != nil }
        if asks { return true }
        let automated = message.fromAddress.lowercased().range(of: "no-?reply|notification|alerts?@|news(letter)?@|updates?@|mailer", options: .regularExpression) != nil
        let categorised = message.labels.contains { $0.hasPrefix("CATEGORY_") && $0 != "CATEGORY_PERSONAL" }
        if message.labels.contains("IMPORTANT") && !automated { return true }
        return !categorised && !automated
    }

    // MARK: Helpers

    static func shortened(_ text: String, to limit: Int) -> String {
        let flat = squeezed(text)
        guard flat.count > limit else { return flat }
        let cut = flat.prefix(limit)
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > limit / 2 {
            return String(cut[..<space]) + "..."
        }
        return String(cut) + "..."
    }

    static func squeezed(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func all(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    private static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
