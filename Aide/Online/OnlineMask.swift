import Foundation

/// The request's words as they may leave the phone: every number that could identify him or an
/// account replaced with a placeholder ("[N1]"), and the originals kept here, on the phone, to put
/// back into what comes back.
///
/// Masked: any run of 6 or more digits (spaces and hyphens between them allowed, a leading + too),
/// which covers card, Aadhaar, account and phone numbers; anything shaped like a PAN; and the number
/// after an account label even when it is shorter.
struct OnlineMask: Equatable, Sendable {
    /// What is sent.
    let text: String
    /// Placeholder to the original, in the order they appear.
    let originals: [(placeholder: String, original: String)]

    static func == (lhs: OnlineMask, rhs: OnlineMask) -> Bool {
        lhs.text == rhs.text && lhs.originals.map(\.placeholder) == rhs.originals.map(\.placeholder)
            && lhs.originals.map(\.original) == rhs.originals.map(\.original)
    }

    /// A PAN's shape: five letters, four digits, a letter, in either case.
    private static let panShape = "(?<![A-Za-z0-9])[A-Za-z]{5}[0-9]{4}[A-Za-z](?![A-Za-z0-9])"
    /// The number after "a/c", "account no", "acct": 4 digits or more.
    /// Group 1 is the number.
    private static let labelledAccount = "(?i)\\b(?:a/c|acc|account|acct)(?:\\.|\\s)*(?:no\\.?|number|num|#)?[ :.-]*([0-9][0-9 -]{2,24}[0-9])"
    /// A run of 6 or more digits, single spaces or hyphens between them allowed, a leading + too.
    private static let longRun = "(?<![0-9])\\+?[0-9](?:[ -]?[0-9]){5,}(?![0-9])"

    /// The words with every such number replaced, numbered in the order they appear.
    static func mask(_ raw: String, startingAt first: Int = 1) -> OnlineMask {
        var ranges: [Range<String.Index>] = []
        for (pattern, group) in [(panShape, 0), (labelledAccount, 1), (longRun, 0)] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
                guard let range = Range(match.range(at: group), in: raw),
                      !ranges.contains(where: { $0.overlaps(range) })
                else { continue }
                ranges.append(range)
            }
        }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var text = ""
        var originals: [(placeholder: String, original: String)] = []
        var cursor = raw.startIndex
        for (offset, range) in ranges.enumerated() {
            let placeholder = "[N\(first + offset)]"
            text += raw[cursor..<range.lowerBound]
            text += placeholder
            originals.append((placeholder: placeholder, original: String(raw[range])))
            cursor = range.upperBound
        }
        text += raw[cursor...]
        return OnlineMask(text: text, originals: originals)
    }

    /// `value` with every placeholder put back as he wrote it. A model that dropped the brackets
    /// ("N1") is read the same.
    func restore(_ value: String) -> String {
        var result = value
        for (placeholder, original) in originals.reversed() {
            result = result.replacingOccurrences(of: placeholder, with: original)
            let bare = String(placeholder.dropFirst().dropLast())
            result = result.replacingOccurrences(of: "(?<![A-Za-z0-9\\[])" + bare + "(?![0-9\\]])", with: original,
                                                 options: .regularExpression)
        }
        return result
    }

    /// Whether anything that looks like a placeholder is still in `value` - one the model made up.
    static func hasPlaceholder(_ value: String) -> Bool {
        value.range(of: "\\[N[0-9]+\\]", options: .regularExpression) != nil
    }
}
