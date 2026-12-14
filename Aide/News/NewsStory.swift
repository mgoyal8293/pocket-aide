import Foundation

/// One story as it is shown: the publisher's headline, who published it, when, its link and its
/// description, all copied from the feed.
struct NewsStory: Equatable, Sendable, Identifiable {
    var id: String { link.absoluteString }
    let headline: String
    let link: URL
    let source: String
    let published: Date?
    /// The feed's description as plain text, before it is cut to two lines.
    let description: String

    /// A feed item becomes a story when it has a link to open. Google News items name their
    /// publisher in `<source>`; a publisher's own feed is named after the source in his list.
    init?(_ item: FeedItem, feedSource: String) {
        guard let link = item.link, let scheme = link.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        self.link = link
        source = item.sourceName ?? feedSource
        headline = NewsText.headline(item.title, source: item.sourceName)
        published = item.published
        description = item.summary
    }

    init(headline: String, link: URL, source: String, published: Date?, description: String = "") {
        self.headline = headline
        self.link = link
        self.source = source
        self.published = published
        self.description = description
    }
}

/// A story as one card in the chat: headline, "Source · 2h", two lines of description, and the
/// link that opens in Safari.
struct NewsCard: Equatable, Sendable, Identifiable, Codable {
    var id: String { link.absoluteString }
    let headline: String
    let byline: String
    let summary: String
    let link: URL

    init(_ story: NewsStory, now: Date) {
        headline = story.headline
        byline = [story.source, NewsText.age(of: story.published, now: now)]
            .compactMap { $0 }
            .joined(separator: " \u{00B7} ")
        summary = NewsText.summary(story.description, headline: story.headline)
        link = story.link
    }
}

/// Code's own share of choosing: the topic filter, duplicates, and newest first.
enum NewsSelection {
    /// Words left out of a topic: "news about the election" is about "election".
    private static let ignored: Set<String> = [
        "the", "a", "an", "of", "in", "on", "and", "about", "latest", "news", "today", "for", "to", "with",
    ]

    static func topicWords(_ topic: String) -> [String] {
        NewsText.words(topic).filter { !ignored.contains($0) }
    }

    /// Whether a story's headline or description mentions the topic: the topic as written, or
    /// every word of it (a word also matches its plural and longer forms, "election" in "elections").
    static func mentions(_ story: NewsStory, topic: String) -> Bool {
        let wanted = topicWords(topic)
        guard !wanted.isEmpty else { return true }
        let text = NewsText.words(story.headline + " " + story.description)
        return wanted.allSatisfy { word in
            let stem = word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word
            return text.contains { $0 == word || $0.hasPrefix(stem) }
        }
    }

    static func filter(_ stories: [NewsStory], topic: String) -> [NewsStory] {
        stories.filter { mentions($0, topic: topic) }
    }

    /// Newest first; stories with no date after those with one, in feed order.
    static func newestFirst(_ stories: [NewsStory]) -> [NewsStory] {
        stories.enumerated().sorted { lhs, rhs in
            switch (lhs.element.published, rhs.element.published) {
            case let (l?, r?): return l == r ? lhs.offset < rhs.offset : l > r
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// The first of each set of duplicates is kept: the same link, the same headline, or headlines
    /// sharing most of their words (one story carried by two sources). Pass newest first.
    static func unique(_ stories: [NewsStory]) -> [NewsStory] {
        var kept: [NewsStory] = []
        var keptWords: [Set<String>] = []
        var links: Set<String> = []
        for story in stories {
            let link = linkKey(story.link)
            guard !links.contains(link) else { continue }
            let words = Set(NewsText.words(story.headline))
            let duplicate = keptWords.contains { other in
                if words == other { return true }
                guard words.count >= 4, other.count >= 4 else { return false }
                let shared = Double(words.intersection(other).count)
                return shared / Double(words.union(other).count) >= 0.7
            }
            guard !duplicate else { continue }
            kept.append(story)
            keptWords.append(words)
            links.insert(link)
        }
        return kept
    }

    private static func linkKey(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        parts.fragment = nil
        parts.scheme = "https"
        parts.host = parts.host?.lowercased()
        return parts.string ?? url.absoluteString
    }

    /// Stories older than this are not news any more, when a feed carries old items.
    static let maximumAge: TimeInterval = 3 * 24 * 3600

    static func current(_ stories: [NewsStory], now: Date) -> [NewsStory] {
        stories.filter { story in
            guard let published = story.published else { return true }
            return now.timeIntervalSince(published) <= maximumAge
        }
    }
}
