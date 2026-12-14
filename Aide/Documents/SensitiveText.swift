import Foundation

/// Numbers that must never leave their box: ID, account and card numbers, and the CVV. Code finds
/// them, masks them to the last 4 and takes them out of anything that reaches the on-device model,
/// the voice, the conversation summary or a notification.
enum SensitiveText {
    /// "•••• •••• 1234": only the last 4 characters shown, the rest as dots grouped like the original.
    static func masked(_ value: String) -> String {
        let compact = value.filter { !$0.isWhitespace && $0 != "-" }
        guard compact.count > 4 else { return String(repeating: "•", count: max(compact.count, 3)) }
        let tail = String(compact.suffix(4))
        let hidden = compact.count - 4
        var dots = ""
        for index in 0..<hidden {
            if index > 0, index % 4 == 0 { dots += " " }
            dots += "•"
        }
        return dots + " " + tail
    }

    /// The last 4 characters of a value, kept beside the document so it can be shown masked
    /// without opening the sealed box.
    static func lastFour(_ value: String) -> String {
        String(value.filter { !$0.isWhitespace && $0 != "-" }.suffix(4))
    }

    /// The CVV is never shown even masked: only dots.
    static let hiddenCVV = "•••"

    // MARK: Finding numbers in any text

    /// Whether the text holds something that looks like an Aadhaar, PAN, card or account number.
    static func containsSensitive(_ text: String) -> Bool {
        !sensitiveRanges(in: text).isEmpty
    }

    /// The text with every Aadhaar, PAN, card and long account-like number masked to its last 4.
    static func redacted(_ text: String) -> String {
        let ranges = sensitiveRanges(in: text)
        guard !ranges.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for range in ranges.reversed() {
            result.replaceCharacters(in: NSRange(range, in: text), with: masked(String(text[range])))
        }
        return result as String
    }

    /// What may be shown to the on-device model from a document's text: every digit replaced with
    /// "#", so no number of any kind - ID, card, account, policy or phone - can reach it. Words
    /// stay, so the model can still tell a bill from an insurance policy.
    static func forModel(_ text: String) -> String {
        let masked = redacted(text)
        return String(masked.map { $0.isNumber ? "#" : $0 }).replacingOccurrences(of: "•", with: "#")
    }

    // The shapes of the numbers, shared by `sensitiveRanges` and `found`.
    private static let cardPattern = "(?<![0-9])[0-9](?:[ -]?[0-9]){12,18}(?![0-9])"
    private static let aadhaarPattern = "(?<![0-9])[2-9][0-9]{3}[ -]?[0-9]{4}[ -]?[0-9]{4}(?![0-9])"
    private static let panPattern = "(?<![A-Za-z0-9])[A-Za-z]{3}[PCHFATBLJGpchfatbljg][A-Za-z][0-9]{4}[A-Za-z](?![A-Za-z0-9])"
    private static let accountPattern = "(?i)\\b(?:a/c|acc(?:ount)?|acct)(?:\\.|\\s)*(?:no\\.?|number|num|#)?[ :.-]*([0-9][0-9 -]{7,20}[0-9])"
    /// A passport number - one capital letter and 7 digits, as India writes it - counts only in
    /// text that says "passport", so a coupon code of the same shape is left alone.
    private static let passportPattern = "(?<![A-Za-z0-9])[A-Z][0-9]{7}(?![A-Za-z0-9])"

    private static func cardRanges(_ text: String) -> [Range<String.Index>] {
        matches(cardPattern, in: text).filter { Luhn.isValid(String(text[$0])) }
    }

    private static func aadhaarRanges(_ text: String) -> [Range<String.Index>] {
        matches(aadhaarPattern, in: text).filter { Verhoeff.isValid(String(text[$0])) }
    }

    private static func passportRanges(_ text: String) -> [Range<String.Index>] {
        guard text.range(of: "\\bpassport\\b", options: [.regularExpression, .caseInsensitive]) != nil else { return [] }
        return matches(passportPattern, in: text)
    }

    /// The kind of document a text's number makes it - a card, an Aadhaar, a PAN, a passport or a
    /// bank account - as Documents itself reads it (`DocumentFieldFinder`, `DocumentKind.byNumber`),
    /// so a picture is offered as the same kind it is then filed as. Only a number Documents is sure
    /// of counts: a card that passes Luhn, an Aadhaar that passes its check digit, a passport number
    /// in text that says "passport". Nil when it holds none.
    static func found(in text: String) -> DocumentKind? {
        let fields = DocumentFieldFinder.find(in: text, typed: false)
        if let kind = DocumentKind.byNumber(fields), kind == .card || fields[.number]?.sure == true {
            return kind
        }
        if fields[.accountNumber] != nil { return .bankAccount }
        // A number shaped like one that fails its check (one digit misread), on a picture whose
        // own words say what it is ("Credit Card", "Income Tax Department").
        let idKinds: [DocumentKind] = [.card, .pan, .aadhaar, .passport, .bankAccount]
        if let named = DocumentIntake.kind(inWords: text), idKinds.contains(named), redactedForNote(text) != text {
            return named
        }
        return nil
    }

    /// "a card", for "This looks like a card - save it in Documents instead?"
    static func noun(_ kind: DocumentKind) -> String {
        switch kind {
        case .card: return "a card"
        case .aadhaar: return "an Aadhaar card"
        case .pan: return "a PAN card"
        case .passport: return "a passport"
        case .bankAccount: return "a bank account"
        default: return "an ID"
        }
    }

    /// A card number's shape - 13 to 19 digits in groups, or 15 or 16 run together - and an
    /// Aadhaar's (three groups of 4), whether or not the check digit passes: text read from a
    /// picture can get one digit wrong, and the rest must not be kept in full because of it.
    private static let cardShapePattern = "(?<![0-9])(?:[0-9]{4}[ -][0-9]{4,6}[ -][0-9]{4,5}(?:[ -][0-9]{1,7})?|[0-9]{15,16})(?![0-9])"
    private static let aadhaarShapePattern = "(?<![0-9])[0-9]{4}[ -][0-9]{4}[ -][0-9]{4}(?![0-9])"
    /// A PAN's shape - five capitals, four digits, a capital - whatever its fourth letter.
    private static let panShapePattern = "(?<![A-Za-z0-9])[A-Z]{5}[0-9]{4}[A-Z](?![A-Za-z0-9])"

    /// The text with every number `redacted` masks, a passport number, and anything shaped like a
    /// card or Aadhaar number even when it fails its check, masked to its last 4: what a note
    /// saved from a picture keeps.
    static func redactedForNote(_ text: String) -> String {
        let masked = redacted(text)
        var ranges: [Range<String.Index>] = []
        let shapes = matches(cardShapePattern, in: masked) + matches(aadhaarShapePattern, in: masked)
            + matches(panShapePattern, in: masked)
        for range in passportRanges(masked) + shapes
        where !ranges.contains(where: { $0.overlaps(range) }) {
            ranges.append(range)
        }
        guard !ranges.isEmpty else { return masked }
        let result = NSMutableString(string: masked)
        for range in ranges.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            result.replaceCharacters(in: NSRange(range, in: masked), with: self.masked(String(masked[range])))
        }
        return result as String
    }

    /// Ranges of the sensitive numbers in `text`, without overlaps, in order.
    static func sensitiveRanges(in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        func add(_ range: Range<String.Index>) {
            if !found.contains(where: { $0.overlaps(range) }) {
                found.append(range)
            }
        }
        // Cards first: 13 to 19 digits that pass the Luhn check.
        for range in cardRanges(text) {
            add(range)
        }
        // Aadhaar: 12 digits, in groups of 4 or run together, that pass the Verhoeff check.
        for range in aadhaarRanges(text) {
            add(range)
        }
        // PAN: five letters, four digits, one letter.
        for range in matches(panPattern, in: text) {
            add(range)
        }
        // A CVV he typed after its label.
        for range in matches("(?i)\\b(?:cvv|cvc|cvv2|card verification(?: value| code)?)[ :=-]*([0-9]{3,4})\\b", in: text, group: 1) {
            add(range)
        }
        // An account number after its label.
        for range in matches(accountPattern, in: text, group: 1) {
            add(range)
        }
        // A PIN he typed after its label ("card pin 4321"): never kept, so never shown either. A
        // postal code ("Mumbai PIN 400069") is not one.
        for range in CardPIN.valueRanges(in: text) {
            add(range)
        }
        return found.sorted { $0.lowerBound < $1.lowerBound }
    }

    static func matches(_ pattern: String, in text: String, group: Int = 0) -> [Range<String.Index>] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: group), in: text)
        }
    }
}

/// A card, ATM or UPI PIN: Friday never keeps one anywhere - not in Documents, notes or the chat -
/// and never says one back (the owner's rule: cards in full, CVV included, but never the PIN).
enum CardPIN {
    static let reply = "I don't keep PINs anywhere - not in Documents, notes or this chat - and I won't repeat one. Keep your card PIN only in your head; no bank ever asks for it. The card's number, expiry and CVV can go in Documents, behind Face ID."

    /// "save my sbi card pin 4321", "my atm pin is 1234": a PIN is given. Not "remind me to change
    /// my atm pin tomorrow at 10" (no PIN in it), and not "Mumbai PIN 400069" (a postal code).
    static func mentioned(_ text: String) -> Bool {
        !valueRanges(in: text).isEmpty
    }

    /// Where a PIN's digits are: straight after "pin" ("pin 4321", "PIN: 4321", "pin is 4321"),
    /// 4 digits, or 6 only when the message is about a card, ATM, UPI or bank - 6 digits after
    /// "PIN" alone is how an Indian postal code is written.
    static func valueRanges(in text: String) -> [Range<String.Index>] {
        let pattern = "(?i)\\bm?pin\\b(?:\\s+(?:no\\.?|number))?(?:\\s+is)?[ :=-]*([0-9]{4}|[0-9]{6})(?![0-9])"
        let aboutCards = text.range(of: "\\b(?:card|atm|debit|credit|upi|bank|netbanking|net banking)\\b",
                                    options: [.regularExpression, .caseInsensitive]) != nil
        return SensitiveText.matches(pattern, in: text, group: 1).filter { text[$0].count == 4 || aboutCards }
    }
}

/// The Luhn check every payment card number passes.
enum Luhn {
    static func isValid(_ value: String) -> Bool {
        let digits = value.compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count), value.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }) else { return false }
        var sum = 0
        for (index, digit) in digits.reversed().enumerated() {
            if index % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }
}

/// The Verhoeff check digit, which an Aadhaar number's last digit is.
enum Verhoeff {
    private static let multiplication: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9], [1, 2, 3, 4, 0, 6, 7, 8, 9, 5],
        [2, 3, 4, 0, 1, 7, 8, 9, 5, 6], [3, 4, 0, 1, 2, 8, 9, 5, 6, 7],
        [4, 0, 1, 2, 3, 9, 5, 6, 7, 8], [5, 9, 8, 7, 6, 0, 4, 3, 2, 1],
        [6, 5, 9, 8, 7, 1, 0, 4, 3, 2], [7, 6, 5, 9, 8, 2, 1, 0, 4, 3],
        [8, 7, 6, 5, 9, 3, 2, 1, 0, 4], [9, 8, 7, 6, 5, 4, 3, 2, 1, 0],
    ]
    private static let permutation: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9], [1, 5, 7, 6, 2, 8, 3, 0, 9, 4],
        [5, 8, 0, 3, 7, 9, 6, 1, 4, 2], [8, 9, 1, 6, 0, 4, 3, 5, 2, 7],
        [9, 4, 5, 3, 1, 2, 6, 8, 7, 0], [4, 2, 8, 6, 5, 7, 3, 9, 0, 1],
        [2, 7, 9, 3, 8, 0, 6, 4, 1, 5], [7, 0, 4, 6, 9, 1, 3, 2, 5, 8],
    ]
    private static let inverse = [0, 4, 3, 2, 1, 5, 6, 7, 8, 9]

    static func isValid(_ value: String) -> Bool {
        let digits = value.compactMap(\.wholeNumberValue)
        guard !digits.isEmpty else { return false }
        var check = 0
        for (index, digit) in digits.reversed().enumerated() {
            check = multiplication[check][permutation[index % 8][digit]]
        }
        return check == 0
    }

    /// The digit that makes `value` followed by it valid.
    static func checkDigit(for value: String) -> Int {
        let digits = value.compactMap(\.wholeNumberValue)
        var check = 0
        for (index, digit) in digits.reversed().enumerated() {
            check = multiplication[check][permutation[(index + 1) % 8][digit]]
        }
        return inverse[check]
    }
}
