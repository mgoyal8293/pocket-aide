import Foundation

/// Decides which notes a question is about, in code.
///
/// The question's words are reduced to the ones that name something: "when did I last buy oil"
/// is {buy, oil}. Words that only say what was done (buy, pay, use, ...) are light; the rest are
/// heavy. A note matches when every heavy word is in it - so "the water bill" never matches a
/// note about the gas bill - and, when the question has no heavy word, every light one. Words
/// are compared after folding the common forms together ("bought" is "buy", "paid" is "pay",
/// "bills" is "bill"), so his wording then and now need not agree exactly.
enum NoteMatcher {
    /// Words that carry no subject in a question about notes.
    static let stopWords: Set<String> = [
        "when", "did", "do", "does", "done", "i", "we", "me", "us", "my", "our", "you", "your",
        "the", "a", "an", "last", "lastly", "time", "times", "what", "whats", "what's", "was",
        "were", "is", "are", "how", "much", "many", "of", "on", "in", "at", "for", "to", "that",
        "this", "it", "its", "again", "ever", "recently", "most", "recent", "note", "notes",
        "about", "any", "anything", "have", "has", "had", "show", "find", "tell", "from", "with",
        "and", "or", "there", "some", "all", "which", "day", "date", "please", "previous",
        "remember", "remind", "saved", "save", "said", "kept", "by", "be", "been", "so", "far",
    ]

    /// Folded forms that only say what was done.
    static let lightWords: Set<String> = [
        "buy", "pay", "use", "get", "spend", "cost", "read", "amount", "total", "make", "take",
        "put", "fill", "change", "do", "go",
    ]

    /// Irregular and common forms folded to one word.
    private static let folds: [String: String] = [
        "bought": "buy", "buying": "buy", "buys": "buy", "purchase": "buy", "purchased": "buy",
        "purchasing": "buy", "puchased": "buy", "puchase": "buy",
        "paid": "pay", "paying": "pay", "pays": "pay", "payment": "pay",
        "used": "use", "using": "use", "uses": "use", "usage": "use", "consumption": "use",
        "consumed": "use", "consume": "use", "cnsumption": "use",
        "got": "get", "getting": "get", "gets": "get",
        "spent": "spend", "spending": "spend", "costs": "cost", "costing": "cost",
        "reading": "read", "readings": "read",
        "made": "make", "took": "take", "taken": "take", "filled": "fill", "changed": "change",
        "went": "go", "gone": "go",
        "elctricity": "electricity", "electric": "electricity", "power": "electricity",
        "litre": "litre", "liter": "litre", "liters": "litre", "ltr": "litre",
    ]

    /// The words of `text` that name something, folded.
    static func queryWords(_ text: String) -> [String] {
        words(text).filter { !stopWords.contains($0) }
    }

    /// Every word of `text`, lowercased and folded.
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .map(fold)
    }

    static func fold(_ word: String) -> String {
        if let folded = folds[word] { return folded }
        var stem = word
        if stem.count > 4, stem.hasSuffix("ies") {
            stem = String(stem.dropLast(3)) + "y"
        } else if stem.count > 3, stem.hasSuffix("s"), !stem.hasSuffix("ss") {
            stem = String(stem.dropLast())
        }
        return folds[stem] ?? stem
    }

    /// Whether a note with `noteText` answers a question whose subject words are `query`.
    static func matches(query: [String], noteText: String) -> Bool {
        guard !query.isEmpty else { return false }
        let noteWords = Set(words(noteText))
        let heavy = query.filter { !lightWords.contains($0) }
        let needed = heavy.isEmpty ? query : heavy
        return needed.allSatisfy { word in
            noteWords.contains(word) || (word.count >= 4 && noteWords.contains { $0.hasPrefix(word) })
        }
    }
}

/// Amounts written in a note - "1250", "212 units", "$40.50", "5 litres" - copied as written.
/// Numbers that are part of its date ("on the 3rd", "3 days ago", "2026-12-03") or a clock time
/// ("7pm") are not amounts.
enum NoteAmounts {
    private static let pattern =
        "(?<![\\w.,:/-])((?:[$\u{20B9}\u{20AC}\u{00A3}] ?)?\\d+(?:[.,]\\d+)*)(?![\\d:]|st\\b|nd\\b|rd\\b|th\\b| ?(?:am|pm)\\b)((?: ?(?:units?|kwh|litres?|liters?|ltrs?|kg|kgs|grams?|rs\\.?|rupees|dollars|cad|inr|%)\\b)?)"

    /// The amounts in `text`, leaving out anything inside `dateRange` - the note's date words, as
    /// `NoteDateReader.locate` found them in this same text.
    static func amounts(in text: String, excluding dateRange: Range<String.Index>?) -> [String] {
        var source = text
        if let dateRange {
            // Blanked to the same length, so what is left keeps its place and its spelling.
            source.replaceSubrange(dateRange, with: String(repeating: " ", count: text[dateRange].count))
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let whole = NSRange(source.startIndex..., in: source)
        return regex.matches(in: source, range: whole).compactMap { result in
            guard let range = Range(result.range, in: source) else { return nil }
            return String(source[range]).trimmingCharacters(in: .whitespaces)
        }
    }
}
