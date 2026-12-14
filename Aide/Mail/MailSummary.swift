import Foundation

/// The "what did I miss?" reply, built in code from the cached one-line digests: needs-you first,
/// grouped by person, then other mail while it fits in about 120 words, with a link to every
/// message listed. Every line is a digest line, so every name, date and amount in it was copied
/// from the message and checked when the digest was made.
enum MailSummary {
    static let wordLimit = 120

    struct Counts: Equatable, Sendable {
        /// Messages read into digests for this summary.
        var read: Int
        /// Messages there were to read (outside Promotions and Social), as Gmail counted them.
        var total: Int
        /// Promotions and Social, counted but left out.
        var bulk: Int
        var accounts: Int
    }

    struct Built: Equatable, Sendable {
        var text: String
        var spoken: String
        var links: [WebLink]
        var needYou: Int
    }

    static func build(_ digests: [MailDigest], counts: Counts, since: String,
                      signedOut: [String], failed: [String], calendar: Calendar, locale: Locale) -> Built {
        let newestFirst = digests.sorted { $0.date > $1.date }
        let needs = newestFirst.filter(\.needsYou)
        let others = newestFirst.filter { !$0.needsYou }

        var lines: [String] = []
        var links: [WebLink] = []
        let accounts = counts.accounts == 1 ? "1 account" : "\(counts.accounts) accounts"
        let read = "read \(counts.read) of \(max(counts.total, counts.read))"
        lines.append("\(since) - \(read) across \(accounts).")

        var footer: [String] = []
        if counts.bulk > 0 {
            footer.append("Left out: \(counts.bulk) promotions and social.")
        }
        for account in signedOut {
            footer.append(signInAgain(account))
        }
        for problem in failed {
            footer.append(problem)
        }

        func words(_ text: String) -> Int {
            text.split(whereSeparator: { $0 == " " || $0 == "\n" }).count
        }
        var used = words(lines.joined(separator: " ")) + words(footer.joined(separator: " "))

        if needs.isEmpty {
            lines.append(digests.isEmpty ? "Nothing new." : "Nothing needs you.")
            used += 3
        } else {
            lines.append("Needs you (\(needs.count)):")
            used += 3
            // Grouped by person, the person with the newest mail first.
            var order: [String] = []
            var groups: [String: [MailDigest]] = [:]
            for digest in needs {
                let key = digest.sender.lowercased()
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(digest)
            }
            var left = needs.count
            for key in order {
                guard let group = groups[key], let first = group.first else { continue }
                let label = group.count == 1 ? first.sender : "\(first.sender) (\(group.count))"
                let line = "• \(label): " + group.map(\.line).joined(separator: "; ")
                // The first needs-you line always shows; later ones while they fit.
                if used + words(line) > wordLimit, lines.count > 2 { break }
                lines.append(line)
                used += words(line)
                left -= group.count
                links += group.map { link($0) }
            }
            if left > 0 {
                lines.append("...and \(left) more that need you.")
                used += 6
            }
        }

        if !others.isEmpty {
            var shown: [String] = []
            for digest in others {
                let line = "• \(digest.sender): \(digest.line)"
                guard used + words(line) + 3 <= wordLimit else { break }
                shown.append(line)
                used += words(line)
                links.append(link(digest))
            }
            if shown.isEmpty {
                lines.append("Also \(others.count) other mail\(others.count == 1 ? "" : "s").")
            } else {
                lines.append("Other mail (\(others.count)):")
                lines += shown
                if others.count > shown.count {
                    lines.append("...and \(others.count - shown.count) more.")
                }
            }
        }
        lines += footer

        let spoken: String
        switch needs.count {
        case 0: spoken = digests.isEmpty ? "Nothing new in your mail." : "Nothing in your mail needs you."
        case 1: spoken = "1 mail needs you."
        default: spoken = "\(needs.count) mails need you."
        }
        return Built(text: lines.joined(separator: "\n"), spoken: spoken, links: links, needYou: needs.count)
    }

    /// The link under a summary line: who it is from and its line, opening the message in Gmail.
    static func link(_ digest: MailDigest) -> WebLink {
        WebLink(title: "\(digest.sender): \(MailFacts.shortened(digest.line, to: 48))", url: digest.webLink)
    }

    /// "Since 9:05 AM", "Since yesterday 6:10 PM", "Since Mon 14 Dec"; or "In the last day" the
    /// first time.
    static func since(_ date: Date?, now: Date, calendar: Calendar, locale: Locale) -> String {
        guard let date else { return "In the last day" }
        let time = DateFormatter()
        time.locale = locale
        time.timeZone = calendar.timeZone
        time.setLocalizedDateFormatFromTemplate("jmm")
        if calendar.isDate(date, inSameDayAs: now) {
            return "Since \(time.string(from: date))"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Since yesterday \(time.string(from: date))"
        }
        let day = DateFormatter()
        day.locale = locale
        day.timeZone = calendar.timeZone
        day.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return "Since \(day.string(from: date))"
    }

    static let settingsPath = "... at the top right > Gmail"

    static func signInAgain(_ account: String) -> String {
        "Sign in to \(account) again: \(settingsPath), then Sign in again. Google ends test sign-ins after 7 days."
    }
}
