import Foundation

/// The text work on a story, all in code: the description made plain and cut to two lines, the
/// age, and Google's " - Publisher" ending taken off a headline. Headline words are never changed.
enum NewsText {
    /// About two lines of the card's description at the phone's width; the card also limits it
    /// to two lines on screen.
    static let summaryLimit = 110

    /// Feed descriptions are often HTML. Tags are dropped, the common entities decoded and the
    /// spacing collapsed. This is for a description's display text only; the feed itself is read
    /// by `XMLParser`.
    static func plain(_ html: String) -> String {
        guard html.contains("<") || html.contains("&") else { return collapsed(html) }
        var text = html.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        text = decodeEntities(text)
        return collapsed(text)
    }

    /// Whether text holds HTML tags: a closing tag, or an opening one such as `<b>` or `<a href=...>`.
    static func looksLikeMarkup(_ text: String) -> Bool {
        text.range(of: "</[a-zA-Z]+\\s*>|<[a-zA-Z][a-zA-Z0-9]*(\\s+[^<>]*)?/?>", options: .regularExpression) != nil
    }

    static func collapsed(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "rsquo": "\u{2019}", "lsquo": "\u{2018}", "ldquo": "\u{201C}", "rdquo": "\u{201D}",
        "mdash": "\u{2014}", "ndash": "\u{2013}", "hellip": "\u{2026}", "pound": "\u{00A3}",
        "euro": "\u{20AC}", "rupee": "\u{20B9}",
    ]

    static func decodeEntities(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);") else { return text }
        let ns = text as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let body = ns.substring(with: match.range(at: 1))
            var replacement: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                replacement = UInt32(String(body.dropFirst(2)), radix: 16).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
            } else if body.hasPrefix("#") {
                replacement = UInt32(String(body.dropFirst()), radix: 10).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
            } else {
                replacement = named[body.lowercased()]
            }
            result += replacement ?? ns.substring(with: match.range)
            last = match.range.location + match.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    /// The description cut at a word to about two lines, ending in "…" when cut. Empty when the
    /// description only repeats the headline (Google News items do), so nothing is shown twice.
    static func summary(_ description: String, headline: String, limit: Int = summaryLimit) -> String {
        let text = collapsed(description)
        if text.isEmpty || comparable(text).hasPrefix(comparable(headline)) {
            return ""
        }
        guard text.count > limit else { return text }
        var cut = String(text.prefix(limit))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > limit / 2 {
            cut = String(cut[..<space])
        }
        cut = cut.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;:-\u{2013}\u{2014}")))
        return cut + "\u{2026}"
    }

    /// Google News titles end in " - Publisher", repeating its `<source>`. That ending is taken
    /// off only when it is exactly the source's name; the publisher's own words stay as they are.
    static func headline(_ title: String, source: String?) -> String {
        let clean = collapsed(title)
        guard let source, !source.isEmpty else { return clean }
        for separator in [" - ", " \u{2013} ", " | "] {
            let ending = separator + source
            if clean.hasSuffix(ending), clean.count > ending.count {
                return String(clean.dropLast(ending.count))
            }
        }
        return clean
    }

    /// "now", "5m", "2h", "3d"; nil when the feed gave no date.
    static func age(of date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 60 else { return "now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        return "\(hours / 24)d"
    }

    /// Lower case, accents folded, punctuation as spaces: for comparing, never for showing.
    static func comparable(_ text: String) -> String {
        words(text).joined(separator: " ")
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }
}
