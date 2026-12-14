import Foundation

/// What a contact request was read as, in code.
enum ContactCommand: Equatable {
    /// "save Rahul 98765 43210, plumber".
    case save(ContactParse)
    /// "what's Rahul's number?", "Rahul's email".
    case ask(query: String, field: ContactField)
    /// "find the plumber", "search contacts for Acme". `explicit` when the words name contacts;
    /// a bare "find X" is only taken when a contact matches (`ContactDesk` checks).
    case find(query: String, explicit: Bool)
    /// "add his email too: rahul@example.com" - about the contact last talked about. `value` is
    /// nil when he did not say it yet.
    case addDetail(ContactField, value: String?)
}

/// The parts of a contact a request can name.
enum ContactField: Equatable, Sendable {
    case phone
    case email
    case company
    case note
}

/// A save request as read: each part copied from his words. A missing name or number is asked for.
struct ContactParse: Equatable, Sendable {
    var name: String?
    var phones: [String] = []
    var emails: [String] = []
    var company = ""
    var note = ""
    /// He said "contact", so the request is a contact even with no number yet.
    var explicit = false

    var draft: ContactDraft? {
        guard let name else { return nil }
        return ContactDraft(name: name, phones: phones, emails: emails, company: company, note: note)
    }
}

/// Reads contact requests. Anything it cannot read completely is left to the rest of Friday.
enum ContactWords {
    static let emailPattern = "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"
    /// A run of digits with the spaces, dashes, dots and brackets people put in a number.
    static let phonePattern = "\\+?\\(?\\d[\\d ().-]*\\d"

    /// Phone numbers in `text` as written, trimmed: 7 to 15 digits each.
    static func phones(in text: String) -> [String] {
        matches(phonePattern, in: text)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .-")) }
            .filter { (7...15).contains(ContactNumber.digits($0).count) }
    }

    static func emails(in text: String) -> [String] {
        matches(emailPattern, in: text)
    }

    // MARK: Reading a request

    static func command(_ raw: String) -> ContactCommand? {
        let text = raw.replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "?!"))
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if let detail = addDetail(text) {
            return detail
        }
        if let parse = save(text) {
            return .save(parse)
        }
        if let question = ask(text) {
            return question
        }
        return find(text)
    }

    /// Only "his", "her" or "their" point at the contact last talked about; "the note ..." is not.
    private static let pronoun = "(?:his|her|their)"
    private static let fieldWords = "(e-?mail(?: address| id)?|mail id|(?:phone |mobile |cell |contact )?number|phone|mobile|cell|company|office|work|note|job)"

    /// "add his email too: x@y.com", "his number is 98765 43210", "also add her company Acme".
    static func addDetail(_ text: String) -> ContactCommand? {
        let patterns = [
            "^(?:also |and )?(?:please )?(?:add|save|put in|include) \(pronoun) \(fieldWords)(?: too| as well| also)?(?: is| as|:| -)?(?: (.*))?$",
            "^(?:also |and )?\(pronoun) \(fieldWords) is (.+)$",
        ]
        for pattern in patterns {
            guard let groups = captures(pattern, in: text), let kindWord = groups.first ?? nil else { continue }
            let field = self.field(kindWord)
            let rest = (groups.count > 1 ? groups[1] : nil)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            return .addDetail(field, value: value(of: field, in: rest))
        }
        return nil
    }

    private static func field(_ word: String) -> ContactField {
        let lower = word.lowercased()
        if lower.contains("mail") { return .email }
        if ["company", "office", "work"].contains(lower) { return .company }
        if ["note", "job"].contains(lower) { return .note }
        return .phone
    }

    /// The value of a field in an answer or a follow-up: the email or number in it, or for a
    /// company or note the words themselves; nil when there is none.
    static func value(of field: ContactField, in raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case .email: return emails(in: text).first
        case .phone: return phones(in: text).first
        case .company, .note:
            var words = text
            for tail in [" too", " as well", " also"] where words.lowercased().hasSuffix(tail) {
                words = String(words.dropLast(tail.count))
            }
            let cleaned = clean(words)
            return cleaned.isEmpty ? nil : cleaned
        }
    }

    private static let savePattern =
        "^(?:please )?(?:can you |could you )?(?:save|add|create|store|make)(?: a)?(?: new)?( contacts?(?: for| called| named)?)?(?: |:|$)(.*)$"

    /// "save Rahul 98765 43210, plumber", "add contact Rahul, rahul@example.com at Acme",
    /// "save 98765 43210 as Rahul". A save needs a number or an email, or the word contact.
    static func save(_ text: String) -> ContactParse? {
        guard let groups = captures(savePattern, in: text) else { return nil }
        let explicit = groups[0] != nil
        var rest = (groups[1] ?? "").trimmingCharacters(in: .whitespaces)
        for tail in ["to my contacts", "to contacts", "in my contacts", "in contacts", "as a new contact", "as a contact", "as contact"]
        where rest.lowercased().hasSuffix(tail) {
            rest = String(rest.dropLast(tail.count)).trimmingCharacters(in: .whitespaces)
        }
        let foundEmails = emails(in: rest)
        var remaining = rest
        for email in foundEmails {
            remaining = remaining.replacingOccurrences(of: email, with: ",")
        }
        let foundPhones = phones(in: remaining)
        guard explicit || !foundPhones.isEmpty || !foundEmails.isEmpty else { return nil }
        for phone in foundPhones {
            if let range = remaining.range(of: phone) {
                remaining.replaceSubrange(range, with: ",")
            }
        }

        var parse = ContactParse(phones: foundPhones, emails: foundEmails, explicit: explicit)
        var notes: [String] = []
        let segments = remaining
            .replacingOccurrences(of: " - ", with: ",")
            .components(separatedBy: CharacterSet(charactersIn: ",;\n"))
        for (index, raw) in segments.enumerated() {
            var segment = clean(raw)
            let lower = segment.lowercased()
            if segment.isEmpty { continue }
            if let name = strip(segment, prefixes: ["as ", "for ", "under ", "called ", "named ", "name is ", "name: ", "name "]) {
                if parse.name == nil { parse.name = name } else { notes.append(segment) }
                continue
            }
            if let company = strip(segment, prefixes: ["works at ", "working at ", "at ", "from ", "company: ", "company ", "of "]) {
                if parse.company.isEmpty { parse.company = company } else { notes.append(segment) }
                continue
            }
            if let note = strip(segment, prefixes: ["note: ", "notes: ", "note ", "notes "]) {
                notes.append(note)
                continue
            }
            if index == 0 && parse.name == nil {
                // "Rahul from Acme 98765 43210": the company follows the name.
                for joiner in [" works at ", " working at ", " at ", " from "] {
                    if let range = segment.range(of: joiner, options: .caseInsensitive) {
                        let company = clean(String(segment[range.upperBound...]))
                        if parse.company.isEmpty, !company.isEmpty {
                            parse.company = company
                            segment = String(segment[..<range.lowerBound])
                        }
                        break
                    }
                }
                segment = nameText(segment)
                if !segment.isEmpty { parse.name = segment }
                continue
            }
            if lower == "and" || lower == "also" { continue }
            notes.append(segment)
        }
        parse.note = notes.joined(separator: ", ")
        if let name = parse.name, !isName(name) {
            // Not clearly a name ("save it 98765 43210"): asked for rather than guessed.
            parse.name = nil
        }
        return parse
    }

    /// The name part, without "'s number", "number", "on" and similar around it.
    private static func nameText(_ raw: String) -> String {
        var words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        let fillers: Set<String> = ["number", "phone", "mobile", "cell", "no", "no.", "num", "is", "as", "on", "with",
                                    "email", "e-mail", "mail", "id", "contact", "details", "and"]
        while let last = words.last, fillers.contains(last.lowercased()) {
            words.removeLast()
        }
        while let first = words.first, ["contact", "number", "for", "the"].contains(first.lowercased()) {
            words.removeFirst()
        }
        if let last = words.last, last.lowercased().hasSuffix("'s") {
            words[words.count - 1] = String(last.dropLast(2))
        }
        return words.joined(separator: " ")
    }

    /// A name: one to four words of letters (with . ' - inside), not a pronoun.
    static func isName(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (1...4).contains(words.count), text.count <= 60 else { return false }
        let pronouns: Set<String> = ["it", "this", "that", "him", "her", "his", "them", "their", "me", "my", "you", "he", "she", "they"]
        return words.allSatisfy { word in
            !pronouns.contains(word.lowercased())
                && word.contains(where: \.isLetter)
                && word.allSatisfy { $0.isLetter || "'.-".contains($0) }
        }
    }

    private static let askPatterns = [
        "^(?:what(?:'s| is) |whats |tell me |give me |send me |get me |show me |read me |i need |do you have |do i have )?(.+?)'s? (phone number|mobile number|cell number|contact number|number|phone|mobile|cell|e-?mail(?: address| id)?)$",
        // "The number for the plumber", "the phone number of Rahul". A bare "number of" ("the
        // number of moons of Jupiter") is a count, never a contact.
        "^(?:what(?:'s| is) |whats |tell me |give me |get me |show me )?(?:the |his |her )?(phone number|mobile number|contact number|e-?mail(?: address| id)?) (?:of|for) (.+)$",
        "^(?:what(?:'s| is) |whats |tell me |give me |get me |show me )?(?:the )?(number) for (.+)$",
        // "raju number", "mom no": a name of one or two words and the field, typed fast.
        "^([\\p{L}]+(?: [\\p{L}]+)?) (number|mobile number|phone number|mobile)$",
    ]

    /// "what's Rahul's number?", "Rahul's email", "the number for the plumber".
    static func ask(_ text: String) -> ContactCommand? {
        for (index, pattern) in askPatterns.enumerated() {
            guard let groups = captures(pattern, in: text), groups.count == 2,
                  let first = groups[0], let second = groups[1] else { continue }
            let (who, fieldWord) = index == 0 || index == 3 ? (first, second) : (second, first)
            let query = queryText(who)
            guard !query.isEmpty, !["my", "your", "the", "his", "her", "their", "its", "this", "that"].contains(query.lowercased()) else { continue }
            return .ask(query: query, field: fieldWord.lowercased().contains("mail") ? .email : .phone)
        }
        return nil
    }

    private static let explicitFindPatterns = [
        "^(?:please )?(?:find|search|search for|look up|lookup|show|show me|get|open)(?: me)? (?:the |my )?(?:contacts?|contact details|contact card) (?:for |of |named |called )?(.+)$",
        "^(?:please )?(?:find|search(?: for)?|look up|look for)(?: me)? (.+?) in (?:my )?contacts$",
        "^(?:please )?search (?:my )?contacts (?:for )?(.+)$",
        "^(?:who is|who's|whos) my (.+)$",
        "^do i have (?:a |an )?(.+?)(?:'s)? (?:number|contact)$",
    ]

    private static let looseFindPattern = "^(?:please )?(?:find|look up)(?: me)? (.+)$"

    static func find(_ text: String) -> ContactCommand? {
        for pattern in explicitFindPatterns {
            if let groups = captures(pattern, in: text), let who = groups.first ?? nil {
                let query = queryText(who)
                if !query.isEmpty { return .find(query: query, explicit: true) }
            }
        }
        if let groups = captures(looseFindPattern, in: text), let who = groups.first ?? nil {
            let query = queryText(who)
            let count = query.split(separator: " ").count
            if (1...3).contains(count) { return .find(query: query, explicit: false) }
        }
        return nil
    }

    /// The words that name who is meant, without "the", "my" or a trailing "'s".
    static func queryText(_ raw: String) -> String {
        var words = clean(raw).split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first, ["the", "my", "a", "an", "our"].contains(first.lowercased()) {
            words.removeFirst()
        }
        if let last = words.last, last.lowercased().hasSuffix("'s") {
            words[words.count - 1] = String(last.dropLast(2))
        }
        return words.joined(separator: " ")
    }

    // MARK: Answers to a question Friday asked

    static func isCancel(_ text: String) -> Bool {
        let bare = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!? "))
        return ["cancel", "never mind", "nevermind", "forget it", "no", "stop", "don't save it", "dont save it"].contains(bare)
    }

    // MARK: Text

    static func clean(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:-.")))
    }

    private static func strip(_ text: String, prefixes: [String]) -> String? {
        let lower = text.lowercased()
        for prefix in prefixes where lower.hasPrefix(prefix) {
            let rest = clean(String(text.dropFirst(prefix.count)))
            return rest.isEmpty ? nil : rest
        }
        return nil
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    /// The capture groups of a whole-text, case-insensitive match; nil for a group that took no part.
    private static func captures(_ pattern: String, in text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}

/// The code check that no saved field was made up: every name, number, email, company and note
/// must appear in the owner's own words.
enum ContactCheck {
    /// The fields of `draft` that do not appear in `said`, as he would recognise them.
    static func unsupported(_ draft: ContactDraft, in said: String) -> [String] {
        var missing: [String] = []
        if !nameAppears(draft.name, in: said) { missing.append(draft.name) }
        missing += draft.phones.filter { !phoneAppears($0, in: said) }
        missing += draft.emails.filter { !emailAppears($0, in: said) }
        if !draft.company.isEmpty, !wordsAppear(draft.company, in: said) { missing.append(draft.company) }
        if !draft.note.isEmpty, !wordsAppear(draft.note, in: said) { missing.append(draft.note) }
        return missing
    }

    /// Every word of the name is a word he said ("Rahul's" counts as "Rahul").
    static func nameAppears(_ name: String, in said: String) -> Bool {
        let saidWords = Set(words(said).flatMap { [$0, $0.hasSuffix("'s") ? String($0.dropLast(2)) : $0] })
        let nameWords = words(name)
        return !nameWords.isEmpty && nameWords.allSatisfy(saidWords.contains)
    }

    /// The same digits as a number he said.
    static func phoneAppears(_ phone: String, in said: String) -> Bool {
        let digits = ContactNumber.digits(phone)
        return !digits.isEmpty && ContactWords.phones(in: said).contains { ContactNumber.digits($0) == digits }
    }

    /// The number as he wrote it, when he said one with the same digits.
    static func spokenForm(_ phone: String, in said: String) -> String? {
        let digits = ContactNumber.digits(phone)
        return ContactWords.phones(in: said).first { ContactNumber.digits($0) == digits }
    }

    static func emailAppears(_ email: String, in said: String) -> Bool {
        ContactWords.emails(in: said).contains { $0.caseInsensitiveCompare(email) == .orderedSame }
    }

    /// The words, in order, somewhere in what he said, ignoring case and punctuation.
    static func wordsAppear(_ value: String, in said: String) -> Bool {
        let wanted = words(value).joined(separator: " ")
        return !wanted.isEmpty && (" " + words(said).joined(separator: " ") + " ").contains(" " + wanted + " ")
    }

    private static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'@.+-")).inverted)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-")) }
            .filter { !$0.isEmpty }
    }
}

/// Finds contacts by name, partial name, company or note words.
enum ContactMatcher {
    private static let ignored: Set<String> = ["the", "my", "a", "an", "contact", "contacts", "number", "phone", "details", "for", "of"]

    /// Each word he used must begin a word of the contact's name, company or note. Contacts whose
    /// name holds every word come first, an exact name before all.
    /// Family words that name the same person however he says them: "mom" finds "Mummy".
    static let relations: [[String]] = [
        ["mom", "mother", "mum", "mummy", "mumma", "mommy", "maa", "ma", "amma", "mamma"],
        ["dad", "father", "papa", "pappa", "daddy", "pa", "pitaji", "dady"],
        ["brother", "bhaiya", "bhai", "bro", "bhaiyya"],
        ["sister", "didi", "sis", "behen", "dii"],
        ["wife", "biwi", "missus"],
        ["husband", "hubby", "pati"],
        ["grandma", "grandmother", "dadi", "nani"],
        ["grandpa", "grandfather", "dada", "nana"],
    ]

    /// The word and, for a family word, every other way of saying it.
    static func alternatives(_ word: String) -> [String] {
        relations.first { $0.contains(word) } ?? [word]
    }

    static func matches(_ query: String, in contacts: [SavedContact]) -> [SavedContact] {
        let wanted = words(query).filter { !ignored.contains($0) }
        guard !wanted.isEmpty else { return [] }
        let full = wanted.joined(separator: " ")
        func has(_ pool: [String], _ word: String) -> Bool {
            let options = alternatives(word)
            return pool.contains { part in options.contains { option in option == word ? part.hasPrefix(word) : part == option } }
        }
        let ranked: [(Int, SavedContact)] = contacts.compactMap { contact in
            let name = words(contact.name)
            let other = words(contact.company + " " + contact.note)
            guard wanted.allSatisfy({ word in has(name + other, word) }) else { return nil }
            if name.joined(separator: " ") == full { return (0, contact) }
            if wanted.allSatisfy({ word in has(name, word) }) { return (1, contact) }
            return (2, contact)
        }
        return ranked.enumerated()
            .sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }
            .map(\.element.1)
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "'s", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
