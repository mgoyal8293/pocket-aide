import Foundation

/// Words compared with typos tolerated: "aadhar", "adhaar" and "aadhaar" are one word, and so are
/// "brothr" and "brother".
enum FuzzyWords {
    /// Lowercased words, with "'s" taken off ("brother's" is "brother").
    static func tokens(_ text: String) -> [String] {
        let lower = text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "'s\\b", with: "", options: .regularExpression)
            .replacingOccurrences(of: "s'\\B", with: "s", options: .regularExpression)
        return lower.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// Edits between two words: insert, delete, change or swap two neighbours.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { table[i][0] = i }
        for j in 0...b.count { table[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                table[i][j] = min(table[i - 1][j] + 1, table[i][j - 1] + 1, table[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    table[i][j] = min(table[i][j], table[i - 2][j - 2] + 1)
                }
            }
        }
        return table[a.count][b.count]
    }

    /// Short words must match exactly; longer ones may be one or two letters off.
    static func close(_ word: String, _ target: String) -> Bool {
        if word == target { return true }
        let shorter = min(word.count, target.count)
        // Words of 4 letters or fewer must match exactly ("card" is not "hard"), plurals aside.
        if shorter <= 4 { return word == target + "s" || target == word + "s" }
        let allowed = shorter <= 6 ? 1 : 2
        return abs(word.count - target.count) <= allowed && distance(word, target) <= allowed
    }

    /// Where the phrase's words appear one after another in `tokens`, typos tolerated.
    static func find(_ phrase: String, in tokens: [String], avoiding used: Set<Int> = []) -> Range<Int>? {
        let words = Self.tokens(phrase)
        guard !words.isEmpty, tokens.count >= words.count else { return nil }
        for start in 0...(tokens.count - words.count) {
            let range = start..<(start + words.count)
            if used.isDisjoint(with: range),
               zip(tokens[range], words).allSatisfy({ close($0, $1) }) {
                return start..<(start + words.count)
            }
        }
        return nil
    }
}

/// What he asked for: "give me my aadhar details", "brother's PAN", "water bill for November",
/// "which cards expire next month". Read in code; nil when the message is not about documents.
struct DocumentRequest: Equatable, Sendable {
    enum Intent: Equatable, Sendable {
        case find
        /// "save my passport", "add a card": adding happens in the Documents screen.
        case add
    }

    var intent: Intent = .find
    var kinds: Set<DocumentKind>
    /// Whose: "me" unless someone was named (Aegis's rule: naming nobody means his own).
    var person: String
    /// "everyone's", "family", "all": every person's.
    var everyone = false
    /// Other words that may pick one out by its title, bank or insurer ("HDFC").
    var titleWords: [String] = []
    /// "for November": the first day of that month.
    var month: Date?
    /// "expire next month": the days to look in.
    var expiring: DateInterval?
    /// Whether the kind came only from a general word ("bills", "documents"): then nothing found
    /// leaves the message to the rest of Friday (a picture note may be the bill he means).
    var generalOnly = false

    private static let notDocuments = [
        "gift card", "gift cards", "birthday card", "greeting card", "greetings card", "sim card", "memory card",
        "sd card", "business card", "visiting card", "report card", "id card photo", "wild card",
    ]
    private static let personal = ["my", "mine", "me", "our", "ours", "i"]
    private static let verbs = [
        "show", "give", "find", "open", "share", "send", "get", "display", "need", "where", "wheres",
        "which", "list", "all", "details", "detail", "number", "numbers", "copy", "expire", "expires",
        "expiring", "expiry", "expired", "renew", "renewal", "due", "pull", "bring", "fetch", "see", "view",
    ]
    private static let addWords = ["save", "add", "scan", "store", "keep", "upload", "import", "new"]
    private static let everyoneWords = ["family", "everyone", "everybody", "all of us", "whole family"]
    private static let otherAreas = [
        "remind", "reminder", "reminders", "note", "notes", "photo", "photos", "picture", "pictures", "album",
        "albums", "news", "whatsapp", "medicine", "medicines", "tablet", "tablets", "screenshot", "screenshots",
        "pic", "pics", "image", "images", "video", "videos", "coupon", "coupons", "voucher", "vouchers",
    ]
    private static let stopWords: Set<String> = [
        "the", "a", "an", "of", "for", "to", "me", "my", "mine", "is", "are", "what", "whats", "please", "can",
        "you", "your", "it", "its", "this", "that", "and", "or", "in", "on", "at", "with", "next", "last",
        "month", "year", "week", "soon", "card", "cards", "details", "detail", "number", "show", "give", "find",
        "open", "share", "send", "get", "which", "all", "expire", "expires", "expiring", "due", "copy", "need",
    ]
    private static let monthNames = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december",
    ]

    /// The request in `message`, or nil when it is not one.
    static func read(_ message: String, people: [String], now: Date, calendar: Calendar) -> DocumentRequest? {
        let lower = message.lowercased()
        let tokens = FuzzyWords.tokens(message)
        guard !tokens.isEmpty else { return nil }
        if notDocuments.contains(where: { lower.contains($0) }) { return nil }
        // "When did I last pay the gas bill?" is a question for his notes.
        if lower.contains("when did") || lower.contains("last time") { return nil }
        if tokens.contains(where: { otherAreas.contains($0) }) { return nil }

        // The kind: a specific word ("aadhar", "PAN", "HDFC card") or a general one ("bills").
        // Longer phrases first, each word used once: "adhaar card" is an Aadhaar, not also a card.
        var kinds: Set<DocumentKind> = []
        var used = Set<Int>()
        var specific = false
        let phrases = DocumentKind.allCases
            .flatMap { kind in kind.words.map { word in (kind: kind, phrase: word, length: FuzzyWords.tokens(word).count) } }
            .sorted { $0.length > $1.length }
        for candidate in phrases {
            guard let range = FuzzyWords.find(candidate.phrase, in: tokens, avoiding: used) else { continue }
            kinds.insert(candidate.kind)
            used.formUnion(range)
            if ![.otherBill, .other].contains(candidate.kind) { specific = true }
        }
        // "bank" names a bank account only when no card was named ("HDFC bank card").
        if kinds.contains(.card) { kinds.remove(.bankAccount) }
        let saysDocuments = tokens.contains { ["document", "documents", "docs", "ids", "id"].contains($0) }
        if kinds.isEmpty && !saysDocuments { return nil }

        // Whose.
        let all = people.isEmpty ? [DocumentPeople.me] : people
        var person = DocumentPeople.me
        var named = false
        for candidate in all where candidate.lowercased() != DocumentPeople.me {
            if let range = FuzzyWords.find(candidate, in: tokens) {
                person = candidate
                named = true
                used.formUnion(range)
                break
            }
        }
        let everyone = everyoneWords.contains { lower.contains($0) }
            || (tokens.contains("all") && !tokens.contains { personal.contains($0) } && !named)

        // It must sound like asking for one: whose it is, a verb, "details" or "number", a month
        // ("water bill for November"), or nothing but the document's name ("aadhaar", "brother pan").
        let askedMonth = Self.month(in: tokens, now: now, calendar: calendar)
        let onlyItsName = tokens.indices.allSatisfy { used.contains($0) || stopWords.contains(tokens[$0]) }
        let asks = named || everyone || askedMonth != nil || onlyItsName
            || tokens.contains { personal.contains($0) || verbs.contains($0) }
        guard asks else { return nil }

        var request = DocumentRequest(kinds: kinds, person: person, everyone: everyone)
        request.generalOnly = !specific
        if tokens.first.map({ addWords.contains($0) }) == true
            || tokens.contains("scan") || tokens.contains("upload") || tokens.contains("import") {
            request.intent = .add
        }
        request.month = askedMonth
        if tokens.contains(where: { $0.hasPrefix("expir") || $0.hasPrefix("renew") }) {
            request.expiring = expiryWindow(tokens, month: request.month, now: now, calendar: calendar)
            request.month = nil
        }
        request.titleWords = tokens.enumerated()
            .filter { item in
                !used.contains(item.offset) && item.element.count >= 3 && !stopWords.contains(item.element)
                    && !monthNames.contains(where: { name in name.hasPrefix(item.element) }) && Int(item.element) == nil
                    && !all.contains(where: { $0.lowercased() == item.element })
            }
            .map(\.element)
        return request
    }

    /// "for November", "nov 2026", "this month", "last month": the first day of that month.
    static func month(in tokens: [String], now: Date, calendar: Calendar) -> Date? {
        let year = tokens.compactMap { Int($0) }.first { (2000...2100).contains($0) }
        let current = calendar.dateComponents([.year, .month], from: now)
        for (index, token) in tokens.enumerated() {
            if token == "month", index > 0 {
                let before = tokens[index - 1]
                let shift: Int?
                switch before {
                case "last", "previous": shift = -1
                case "next": shift = 1
                case "this": shift = 0
                default: shift = nil
                }
                if let shift, let start = calendar.date(from: current) {
                    return calendar.date(byAdding: .month, value: shift, to: start)
                }
            }
            guard token.count >= 3, let monthIndex = monthNames.firstIndex(where: { name in name.hasPrefix(token) }) else { continue }
            if token == "may", year == nil, !tokens.contains("for"), !tokens.contains("in") { continue }
            let number = monthIndex + 1
            // No year given: the latest such month up to now.
            var chosen = year ?? current.year ?? 2026
            if year == nil, let thisMonth = current.month, number > thisMonth { chosen -= 1 }
            return calendar.date(from: DateComponents(year: chosen, month: number, day: 1))
        }
        return nil
    }

    /// "expire next month": that month; "expire in March": March ahead; otherwise the next 60 days.
    static func expiryWindow(_ tokens: [String], month: Date?, now: Date, calendar: Calendar) -> DateInterval {
        if var start = month {
            // A month named without a year is the next one to come: "expire in March".
            let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
            if start < thisMonth, !tokens.contains(where: { Int($0) != nil }),
               let ahead = calendar.date(byAdding: .year, value: 1, to: start) {
                start = ahead
            }
            let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start
            return DateInterval(start: start, end: end)
        }
        let start = calendar.startOfDay(for: now)
        return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 60, to: start) ?? start)
    }

    /// The documents that answer it, newest first.
    func matching(_ documents: [StoredDocument], calendar: Calendar) -> [StoredDocument] {
        var found = documents.filter { document in
            (kinds.isEmpty || kinds.contains(document.kind))
                && (everyone || document.person.lowercased() == person.lowercased())
        }
        if let month {
            found = found.filter { document in
                guard let day = document.billDate ?? document.expiry else { return false }
                return calendar.isDate(day, equalTo: month, toGranularity: .month)
            }
        }
        if let expiring {
            found = found.filter { document in
                guard let expiry = document.expiry else { return false }
                return expiring.contains(expiry)
            }
        }
        // His other words pick one out by title, bank or insurer - only when they match something.
        if !titleWords.isEmpty {
            let narrowed = found.filter { document in
                let words = FuzzyWords.tokens([document.title, document.field(.bank) ?? "", document.field(.insurer) ?? "",
                                               document.field(.name) ?? ""].joined(separator: " "))
                return titleWords.contains { asked in words.contains { FuzzyWords.close(asked, $0) } }
            }
            if !narrowed.isEmpty { found = narrowed }
        }
        return found.sorted { ($0.billDate ?? $0.updatedAt) > ($1.billDate ?? $1.updatedAt) }
    }
}
