import Foundation

/// A page a web answer came from, shown as a link under the reply that opens in Safari.
struct WebLink: Identifiable, Equatable, Sendable {
    let title: String
    let url: URL

    var id: URL { url }
}

/// The reply to a web question: one or two lines, spoken, and the links, shown only.
struct WebAnswer: Equatable, Sendable {
    let text: String
    let links: [WebLink]

    static let notFound = "I couldn't find that."
    static let unreachable = "I couldn't reach the web just now. Please try again in a moment."
    static let tookTooLong = "The web search took too long, so I stopped waiting. Please try again in a moment."
}

/// The words of a question, as they are searched for and matched. Only words of the question
/// itself are ever searched for.
enum WebQuery {
    /// Words that carry no subject: question words, little words, and the words of the request.
    static let stopWords: Set<String> = [
        "a", "an", "the", "of", "in", "on", "at", "to", "for", "is", "are", "was", "were", "be", "been",
        "being", "am", "what", "whats", "who", "whos", "whom", "whose", "which", "when", "where", "wheres",
        "why", "how", "hows", "many", "much", "do", "does", "did", "can", "could", "would", "should", "will",
        "it", "its", "this", "that", "these", "those", "there", "and", "or", "by", "with", "from", "about",
        "into", "as", "than", "s", "please", "tell", "me", "us", "give", "find", "show", "know", "you",
        "your", "search", "web", "internet", "online", "google", "look", "up", "wikipedia", "quick",
        "i", "my", "we", "our", "define", "meaning", "mean", "means", "called", "name",
    ]

    /// Phrases that tie a question to the last day or so. An encyclopedia cannot say who won last
    /// night, so such a question is searched in the news headlines instead.
    private static let recentPatterns = [
        "\\blast night\\b", "\\byesterday\\b", "\\btonight\\b", "\\btoday\\b",
        "\\bthis (?:morning|evening|afternoon|week|weekend)\\b", "\\blast (?:week|weekend)\\b",
        "\\bright now\\b", "\\bjust now\\b",
    ]

    /// The words of those phrases, left out of a recent question's search words.
    static let recentWords: Set<String> = [
        "last", "night", "yesterday", "tonight", "today", "this", "morning", "evening", "afternoon",
        "week", "weekend", "right", "now", "just",
    ]

    /// Lower case, accents dropped, curly quotes straightened.
    static func fold(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .lowercased()
    }

    /// Every word and number, folded, apostrophes dropped ("what's" is "whats").
    static func words(_ text: String) -> [String] {
        fold(text)
            .replacingOccurrences(of: "'", with: "")
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
    }

    /// The question's subject words, in order.
    static func keywords(_ question: String) -> [String] {
        var seen = Set<String>()
        return words(question).filter { !stopWords.contains($0) && seen.insert($0).inserted }
    }

    /// What is sent to the search services: the question's own subject words, nothing else. For
    /// a question about the last day or so, its time words are left out ("won match").
    static func searchText(_ question: String) -> String {
        let recent = isAboutRecentEvents(question)
        return keywords(question).filter { !recent || !recentWords.contains($0) }.joined(separator: " ")
    }

    static func isAboutRecentEvents(_ question: String) -> Bool {
        let text = fold(question)
        return recentPatterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// Whether a question asks for a number, so a sentence with one is a better answer.
    static func asksForNumber(_ question: String) -> Bool {
        fold(question).range(of: "\\bhow (?:many|much|far|long|old|tall|big|high|heavy|deep)\\b|\\bwhat year\\b|\\bwhen\\b",
                             options: .regularExpression) != nil
    }

    /// The form a word is compared in: plural dropped, unit symbols spelled out, a win however it
    /// is worded.
    static func base(_ word: String) -> String {
        var word = word
        if word.count > 4, word.hasSuffix("ies") {
            word = String(word.dropLast(3)) + "y"
        } else if word.count > 4, ["ches", "shes", "sses", "xes"].contains(where: { word.hasSuffix($0) }) {
            word = String(word.dropLast(2))
        } else if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") {
            word = String(word.dropLast())
        }
        return unitNames[word] ?? word
    }

    private static let unitNames: [String: String] = [
        "g": "gram", "gramme": "gram", "kg": "kilogram", "kilogramme": "kilogram", "mg": "milligram",
        "oz": "ounce", "lb": "pound", "lbs": "pound", "km": "kilometre", "kilometer": "kilometre",
        "meter": "metre", "cm": "centimetre", "centimeter": "centimetre", "mm": "millimetre",
        "millimeter": "millimetre", "ft": "foot", "feet": "foot", "liter": "litre", "ml": "millilitre",
        "milliliter": "millilitre",
        // A result is reported as won, beaten or defeated alike.
        "won": "win", "winner": "win", "beat": "win", "beaten": "win", "defeat": "win",
        "defeated": "win", "victory": "win",
    ]
}

/// Picks the answer out of what the search returned, in code: the sentence that best matches the
/// question, from a page that mentions what was asked about. Nothing relevant, no answer.
enum WebAnswerPicker {
    struct Pick: Equatable {
        /// One sentence, word for word from the source.
        let passage: String
        let links: [WebLink]
    }

    static let maximumLinks = 3

    static func pick(question: String, from sources: [WebSource]) -> Pick? {
        var keys = WebQuery.keywords(WebQuery.searchText(question)).map(WebQuery.base)
        // "what time is the match": the answer is a time, so "time" is what is asked, not a word
        // the page must hold.
        let asksTime = WebQuery.fold(question).range(of: "^(?:what|which) (?:time|date|day)\\b", options: .regularExpression) != nil
        if asksTime, keys.count > 1 {
            keys.removeAll { ["time", "date", "day"].contains($0) }
        }
        guard !keys.isEmpty else { return nil }
        let questionWords = Set(WebQuery.words(question).map(WebQuery.base))
        let wantsNumber = WebQuery.asksForNumber(question) || asksTime
            || WebQuery.fold(question).range(of: "\\b(?:score|price|rate|number|cost|fare|timings?)\\b", options: .regularExpression) != nil
        // Every subject word for a short question; most of them - two of three, three of four -
        // for a longer one.
        let needed = keys.count <= 2 ? keys.count : Int((Double(keys.count) * 0.75).rounded())

        var relevant: [WebSource] = []
        var best: (score: Int, passage: String, source: WebSource)?
        for source in sources {
            let pageWords = Set(WebQuery.words(source.title + " " + source.text).map(WebQuery.base))
            guard keys.filter { pageWords.contains($0) }.count >= needed else { continue }
            relevant.append(source)
            let titleWords = WebQuery.keywords(source.title).map(WebQuery.base)
            let titleAsked = !titleWords.isEmpty && titleWords.allSatisfy { questionWords.contains($0) }
            for sentence in sentences(source.text) {
                for passage in clauses(sentence) {
                    let words = Set(WebQuery.words(passage).map(WebQuery.base))
                    var score = keys.filter { words.contains($0) }.count
                    guard score > 0 else { continue }
                    if titleAsked { score += 2 }
                    if wantsNumber, passage.contains(where: \.isNumber) { score += 1 }
                    if best == nil || score > best!.score {
                        best = (score, passage, source)
                    }
                }
            }
        }
        guard let best else { return nil }
        var links = [WebLink(title: best.source.title, url: best.source.url)]
        for source in relevant where links.count < maximumLinks && !links.contains(where: { $0.url == source.url }) {
            links.append(WebLink(title: source.title, url: source.url))
        }
        return Pick(passage: best.passage, links: links)
    }

    /// Sentences, split after . ! or ? where the next one starts with a capital or a number.
    static func sentences(_ text: String) -> [String] {
        let marked = text.replacingOccurrences(
            of: "([.!?])\\s+(?=[\\p{Lu}0-9\"(])", with: "$1\u{1}", options: .regularExpression)
        return marked
            .components(separatedBy: CharacterSet(charactersIn: "\u{1}\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count > 1 }
    }

    /// A long sentence is also tried in its parts between semicolons, so the answer stays short.
    private static func clauses(_ sentence: String) -> [String] {
        guard sentence.count > 220, sentence.contains("; ") else { return [sentence] }
        let parts = sentence.components(separatedBy: "; ").map { $0.trimmingCharacters(in: .whitespaces) }
        return [sentence] + parts.filter { $0.count > 20 }.map { part in
            ".!?".contains(part.last ?? " ") ? part : part + "."
        }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }
}

/// Checks a reworded answer against the text it came from: every number and every name (a word
/// with a capital) must be in the source. A sentence with one that is not is dropped.
enum SourceCheck {
    /// Capitalised words that are not names.
    private static let commonWords: Set<String> = [
        "the", "a", "an", "it", "its", "in", "on", "at", "this", "that", "these", "those", "there", "he",
        "she", "they", "his", "her", "their", "i", "yes", "no", "according", "about", "also", "and", "but",
        "so", "as", "by", "for", "from", "of", "to", "with", "is", "was", "are", "were", "one", "some",
        "after", "before", "today", "based", "approximately", "around", "roughly", "nearly",
        "over", "under", "more", "less", "here", "however", "both", "each", "all", "if",
    ]

    /// Numbers written as words; one in a claim must be in the source as written.
    private static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
        "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred",
        "thousand", "million", "billion", "trillion", "dozen", "half", "third", "quarter",
        "first", "second", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
        "once", "twice", "double", "triple",
    ]

    /// The numbers and names in `claim` that are not in `source`.
    static func unsupported(_ claim: String, in source: String) -> [String] {
        let sourceNumbers = Set(numbers(source))
        let sourceWords = Set(WebQuery.words(source))
        var missing: [String] = []
        for number in numbers(claim) where !sourceNumbers.contains(number) {
            missing.append(number)
        }
        let words = WebQuery.words(claim)
        for word in words where numberWords.contains(word) && !sourceWords.contains(word) {
            missing.append(word)
        }
        for name in names(claim) {
            let parts = WebQuery.words(name)
            if parts.isEmpty || !parts.allSatisfy { sourceWords.contains($0) } {
                missing.append(name)
            }
        }
        return missing
    }

    /// The sentences of `summary` whose numbers and names are all in `source`; nil when none are.
    static func supported(_ summary: String, in source: String) -> String? {
        let kept = WebAnswerPicker.sentences(summary).filter { unsupported($0, in: source).isEmpty }
        let text = kept.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Numbers as written, thousands commas dropped: "10,092,000" is "10092000".
    static func numbers(_ text: String) -> [String] {
        matches(of: "\\d+(?:[.,]\\d+)*", in: text).map { number in
            var digits = number
            if digits.range(of: "^\\d{1,3}(?:,\\d{3})+(?:\\.\\d+)?$", options: .regularExpression) != nil {
                digits = digits.replacingOccurrences(of: ",", with: "")
            }
            return digits
        }
    }

    /// Words that start with a capital letter and are not common words, possessive dropped.
    static func names(_ text: String) -> [String] {
        matches(of: "\\b\\p{Lu}[\\p{L}\\p{M}'\u{2019}-]*", in: text)
            .map { $0.replacingOccurrences(of: "\u{2019}", with: "'") }
            .map { $0.hasSuffix("'s") ? String($0.dropLast(2)) : $0 }
            .filter { !commonWords.contains(WebQuery.fold($0)) }
    }

    private static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }
}
