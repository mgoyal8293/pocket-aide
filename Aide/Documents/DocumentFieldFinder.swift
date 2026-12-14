import Foundation

/// Finds a document's fields in the text read from it and in his words, by code. The model never
/// supplies a number, a date or an amount; anything code is not sure of is asked about.
enum DocumentFieldFinder {
    /// Every field found. Words he typed or said win over the text read from the picture.
    static func find(text: String, words: String) -> [FieldKey: FoundField] {
        var found = find(in: text, typed: false)
        for (key, field) in find(in: words, typed: true) {
            found[key] = field
        }
        return found
    }

    /// The fields in one source. Only his own words can give a CVV.
    static func find(in source: String, typed: Bool) -> [FieldKey: FoundField] {
        var found: [FieldKey: FoundField] = [:]
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return found }
        let lower = source.lowercased()

        if let card = cardNumber(in: source) {
            found[.cardNumber] = FoundField(card)
        }
        if let pan = first("(?<![A-Za-z0-9])[A-Za-z]{3}[PCHFATBLJGpchfatbljg][A-Za-z][0-9]{4}[A-Za-z](?![A-Za-z0-9])", in: source) {
            found[.number] = FoundField(pan.uppercased(), idType: .pan)
        } else if let aadhaar = aadhaar(in: source) {
            found[.number] = aadhaar
        } else if let passport = first("(?<![A-Za-z0-9])[A-Z][0-9]{7}(?![A-Za-z0-9])", in: source) {
            found[.number] = FoundField(passport, sure: lower.contains("passport"), idType: .passport)
        } else if let labelled = labelled("\\b(?:licen[cs]e|dl|epic|voter id|id)\\b\\s*(?:no\\.?|number|num|#)?\\s*[:.-]?\\s*([A-Za-z]{2,3}[0-9A-Za-z -]{5,18}[0-9])", in: source) {
            found[.number] = FoundField(labelled.trimmingCharacters(in: .whitespaces))
        }
        if let ifsc = first("(?<![A-Za-z0-9])[A-Za-z]{4}0[A-Za-z0-9]{6}(?![A-Za-z0-9])", in: source),
           ifsc.contains(where: \.isNumber) {
            found[.ifsc] = FoundField(ifsc.uppercased())
        }
        if let account = labelled("(?:a/c|account|acct|acc)\\.?\\s*(?:no\\.?|number|num|#)?\\s*[:.-]?\\s*([0-9][0-9 ]{7,20}[0-9])", in: source) {
            let digits = account.filter(\.isNumber)
            if (9...18).contains(digits.count), found[.cardNumber]?.value.filter(\.isNumber) != digits {
                found[.accountNumber] = FoundField(digits)
            }
        }
        if let policy = labelled("policy\\s*(?:no\\.?|number|num|#)\\s*[:.-]?\\s*([A-Za-z0-9][A-Za-z0-9/-]{5,24})", in: source) {
            found[.policyNumber] = FoundField(policy)
        }
        if let consumer = labelled("(?:consumer|connection|customer|property|assessment|service)\\s*(?:id|no\\.?|number|num|#)\\s*[:.-]?\\s*([A-Za-z0-9][A-Za-z0-9/-]{3,24})", in: source) {
            found[.consumerNumber] = FoundField(consumer)
        }
        if typed, let cvv = labelled("\\b(?:cvv|cvc|cvv2)\\b\\s*(?:is|:|=|-)?\\s*([0-9]{3,4})\\b", in: source) {
            found[.cvv] = FoundField(cvv)
        }
        if let amount = labelled("(?:₹|(?<![a-z])rs\\.?|(?<![a-z])inr|amount(?: due| paid| payable)?|total(?: due| amount| paid)?|bill amount|premium)\\s*[:.-]?\\s*(?:₹|rs\\.?|inr)?\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)", in: source),
           amount.contains(where: { $0 != "0" && $0.isNumber }) {
            found[.amount] = FoundField("₹" + amount)
        }
        if let name = labelled("\\bname\\s*[:]\\s*([A-Za-z][A-Za-z .]{2,40}[A-Za-z])", in: source) {
            found[.name] = FoundField(name.trimmingCharacters(in: .whitespaces))
        }
        if let bank = named(Self.banks, in: source) {
            found[.bank] = FoundField(bank)
        }
        if let insurer = named(Self.insurers, in: source) {
            found[.insurer] = FoundField(insurer)
        }
        if let day = dayOfMonth(after: "statement(?: date| day| generated on| generation date)?", in: source) {
            found[.statementDay] = FoundField(day)
        }
        if let day = dayOfMonth(after: "(?:payment )?due(?: date| day| on)?", in: source) {
            found[.dueDay] = FoundField(day)
        }
        if let period = first("(?i)\\b(?:20[0-9]{2}\\s*-\\s*(?:20)?[0-9]{2}|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*[ -]*20[0-9]{2})\\b", in: source) {
            found[.period] = FoundField(period, sure: lower.contains("period") || lower.contains("month") || lower.contains("year"))
        }
        for (key, field) in labelledDates(in: source, cardFound: found[.cardNumber] != nil) where found[key] == nil {
            found[key] = field
        }
        return found
    }

    // MARK: Numbers

    /// 13 to 19 digits that pass the Luhn check, grouped in fours.
    static func cardNumber(in text: String) -> String? {
        for range in SensitiveText.matches("(?<![0-9])[0-9](?:[ -]?[0-9]){12,18}(?![0-9])", in: text) {
            let raw = String(text[range])
            if Luhn.isValid(raw) {
                return grouped(raw.filter(\.isNumber))
            }
        }
        return nil
    }

    /// 12 digits; sure only when the last digit is the Verhoeff check digit an Aadhaar number has.
    static func aadhaar(in text: String) -> FoundField? {
        let ranges = SensitiveText.matches("(?<![0-9])[2-9][0-9]{3}[ -]?[0-9]{4}[ -]?[0-9]{4}(?![0-9])", in: text)
        let candidates = ranges.map { String(text[$0]).filter(\.isNumber) }
        if let valid = candidates.first(where: Verhoeff.isValid) {
            return FoundField(grouped(valid), idType: .aadhaar)
        }
        return candidates.first.map { FoundField(grouped($0), sure: false, idType: .aadhaar) }
    }

    static func grouped(_ digits: String) -> String {
        var out = ""
        for (index, character) in digits.enumerated() {
            if index > 0, index % 4 == 0 { out += " " }
            out.append(character)
        }
        return out
    }

    // MARK: Dates

    /// Dates with the label in front of them: birth, issue, expiry, bill date. A card's "valid
    /// thru 08/29" is its expiry.
    static func labelledDates(in text: String, cardFound: Bool) -> [FieldKey: FoundField] {
        var found: [FieldKey: FoundField] = [:]
        let labels: [(FieldKey, String)] = [
            (.dateOfBirth, "(?:date of birth|dob|d\\.o\\.b\\.?|birth|year of birth|yob)"),
            (.expiry, "(?:date of expiry|expiry date|expiry|expires?(?: on)?|valid (?:thru|through|till|until|upto|up to)|good thru|exp\\.?|maturity date|policy end date|end date)"),
            (.issued, "(?:date of issue|issue date|issued on|issued|policy start date|start date|commencement date)"),
            (.billDate, "(?:bill date|bill dt\\.?|date of bill|invoice date|receipt date|payment date|paid on|date)"),
        ]
        let date = "([0-9]{1,2}[/.-][0-9]{1,2}[/.-][0-9]{2,4}|[0-9]{1,2}(?:st|nd|rd|th)?[ -](?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\\.?,?[ -][0-9]{4}|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\\.? [0-9]{1,2},? [0-9]{4}|(?:0[1-9]|1[0-2]) ?/ ?(?:[0-9]{2}|20[0-9]{2})|(?:19|20)[0-9]{2})"
        for (key, label) in labels {
            if let value = labelled("\\b\(label)\\s*[:.-]?\\s*\(date)", in: text) {
                found[key] = FoundField(value)
            }
        }
        // A card's expiry with no label: the only MM/YY on it.
        if cardFound, found[.expiry] == nil,
           let value = first("(?<![0-9/])(?:0[1-9]|1[0-2]) ?/ ?[0-9]{2}(?![0-9/])", in: text) {
            found[.expiry] = FoundField(value, sure: false)
        }
        return found
    }

    /// "due on the 25th", "statement date 5", "payment due date 25/12/2026" - the day of the month.
    static func dayOfMonth(after label: String, in text: String) -> String? {
        guard let value = labelled("\\b\(label)\\s*(?:is|on|:|-)?\\s*(?:the\\s*)?([0-9]{1,2})(?:st|nd|rd|th)?(?![0-9])", in: text),
              let day = Int(value), (1...31).contains(day)
        else { return nil }
        return String(day)
    }

    // MARK: Names

    static let banks = [
        "HDFC Bank", "HDFC", "ICICI Bank", "ICICI", "State Bank of India", "SBI", "Axis Bank", "Axis",
        "Kotak Mahindra Bank", "Kotak", "Yes Bank", "IndusInd", "IDFC First", "IDFC", "Bank of Baroda",
        "Punjab National Bank", "PNB", "Canara Bank", "Union Bank", "AU Small Finance", "RBL", "Federal Bank",
        "Standard Chartered", "HSBC", "Citibank", "Citi", "American Express", "Amex", "OneCard", "Bank of India",
        "Indian Bank", "Central Bank", "IDBI", "TD", "RBC", "Scotiabank", "BMO", "CIBC",
    ]

    static let insurers = [
        "LIC", "Life Insurance Corporation", "HDFC Life", "ICICI Prudential", "ICICI Lombard", "Max Life", "SBI Life",
        "Star Health", "Niva Bupa", "Care Health", "Tata AIG", "Tata AIA", "Bajaj Allianz", "HDFC Ergo",
        "New India Assurance", "Aditya Birla", "Kotak Life", "PNB MetLife", "Digit", "Acko",
    ]

    /// The first name from `names` in the text, as it is written there.
    static func named(_ names: [String], in text: String) -> String? {
        for name in names {
            let pattern = "(?i)(?<![A-Za-z])" + NSRegularExpression.escapedPattern(for: name) + "(?![A-Za-z])"
            if let found = first(pattern, in: text) {
                return found
            }
        }
        return nil
    }

    // MARK: Matching

    static func first(_ pattern: String, in text: String) -> String? {
        SensitiveText.matches(pattern, in: text).first.map { String(text[$0]) }
    }

    /// The first capture of a case-insensitive pattern.
    static func labelled(_ pattern: String, in text: String) -> String? {
        SensitiveText.matches("(?i)" + pattern, in: text, group: 1).first.map { String(text[$0]) }
    }
}

/// The never-invent check: a field is kept only when its value is in the text read from the
/// document or in his words.
enum DocumentFacts {
    /// Letters and digits only, lowercased, so "1234 5678" is found in "1234-5678".
    static func normalized(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func appears(_ value: String, in sources: [String]) -> Bool {
        let needle = normalized(value)
        guard !needle.isEmpty else { return false }
        return sources.contains { normalized($0).contains(needle) }
    }

    /// The fields whose values appear in a source; the rest are dropped and named.
    static func checked(_ fields: [FieldKey: String], sources: [String]) -> (kept: [FieldKey: String], dropped: [FieldKey]) {
        var kept: [FieldKey: String] = [:]
        var dropped: [FieldKey] = []
        for (key, value) in fields {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if appears(trimmed, in: sources) {
                kept[key] = trimmed
            } else {
                dropped.append(key)
            }
        }
        return (kept, dropped.sorted { $0.rawValue < $1.rawValue })
    }
}

/// Dates in a document's fields, read as days.
enum DocumentDates {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// "12/05/2030" (day first), "12 May 2030", "May 12, 2030", "05/30" (a card: the month's last
    /// day), "May 2030", "2026-27" (a tax year from 1 April), "2030".
    static func parse(_ raw: String, calendar: Calendar) -> Date? {
        let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        func make(_ year: Int, _ month: Int, _ day: Int) -> Date? {
            guard (1...12).contains(month), (1...31).contains(day), (1900...2200).contains(year) else { return nil }
            return calendar.date(from: DateComponents(year: year, month: month, day: day))
        }
        func fullYear(_ value: Int) -> Int { value < 100 ? 2000 + value : value }
        func month(_ word: String) -> Int? {
            months.firstIndex { word.hasPrefix($0) }.map { $0 + 1 }
        }
        let numbers = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        let words = text.split(whereSeparator: { !$0.isLetter }).map(String.init)
        if let monthWord = words.compactMap(month).first {
            if numbers.count >= 2 {
                let year = numbers.first(where: { $0 > 31 }) ?? fullYear(numbers[1])
                let day = numbers.first(where: { $0 <= 31 }) ?? 1
                return make(fullYear(year), monthWord, day)
            }
            if let year = numbers.first {
                return make(fullYear(year), monthWord, 1)
            }
            return nil
        }
        if text.range(of: "^20[0-9]{2}\\s*-\\s*(20)?[0-9]{2}$", options: .regularExpression) != nil, let first = numbers.first {
            return make(first, 4, 1)
        }
        switch numbers.count {
        case 3:
            return make(fullYear(numbers[2]), numbers[1], numbers[0])
        case 2 where text.contains("/"):
            // A card's MM/YY: good to the month's last day.
            guard let start = make(fullYear(numbers[1]), numbers[0], 1),
                  let next = calendar.date(byAdding: .month, value: 1, to: start)
            else { return nil }
            return calendar.date(byAdding: .day, value: -1, to: next)
        case 1 where numbers[0] > 1900:
            return make(numbers[0], 1, 1)
        default:
            return nil
        }
    }
}
