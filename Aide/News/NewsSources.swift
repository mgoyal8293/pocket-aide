import Foundation

/// A place news comes from: Google News top stories for the phone's region, or a publisher's feed.
struct NewsSource: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Google News top stories, its address built from the phone's language and region each time.
        case googleTopStories
        case feed
    }

    var name: String
    var kind: Kind
    var feedURL: URL?

    static let googleNews = NewsSource(name: "Google News", kind: .googleTopStories, feedURL: nil)

    static func feed(_ name: String, _ url: String) -> NewsSource {
        NewsSource(name: name, kind: .feed, feedURL: URL(string: url)!)
    }

    func url(locale: Locale) -> URL? {
        switch kind {
        case .googleTopStories: return GoogleNews.topStoriesURL(locale: locale)
        case .feed: return feedURL
        }
    }
}

/// Google News feeds for the phone's own edition: `hl` the language (with the region for English,
/// as Google's own editions are named: en-IN, en-CA), `gl` the region, `ceid` region:language.
enum GoogleNews {
    struct Edition: Equatable {
        let hl: String
        let gl: String
        let ceid: String
    }

    static func edition(locale: Locale) -> Edition {
        let language = locale.language.languageCode?.identifier.lowercased() ?? "en"
        let region = locale.region?.identifier.uppercased() ?? "US"
        let hl = language == "en" ? "en-\(region)" : language
        return Edition(hl: hl, gl: region, ceid: "\(region):\(language)")
    }

    static func topStoriesURL(locale: Locale) -> URL {
        url(path: "/rss", query: nil, locale: locale)
    }

    /// Google News search for a topic, in the same edition.
    static func searchURL(query: String, locale: Locale) -> URL {
        url(path: "/rss/search", query: query, locale: locale)
    }

    private static func url(path: String, query: String?, locale: Locale) -> URL {
        let edition = edition(locale: locale)
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "news.google.com"
        parts.path = path
        var items: [URLQueryItem] = []
        if let query { items.append(URLQueryItem(name: "q", value: query)) }
        items += [
            URLQueryItem(name: "hl", value: edition.hl),
            URLQueryItem(name: "gl", value: edition.gl),
            URLQueryItem(name: "ceid", value: edition.ceid),
        ]
        parts.queryItems = items
        return parts.url!
    }
}

/// Publishers Friday knows the feed of by name. Any other name is asked about: its website is
/// read for the feed link it publishes.
enum NewsDirectory {
    private static let entries: [(names: [String], source: NewsSource)] = [
        (["bbc", "bbc news"], .feed("BBC News", "https://feeds.bbci.co.uk/news/rss.xml")),
        (["guardian", "the guardian"], .feed("The Guardian", "https://www.theguardian.com/international/rss")),
        (["npr"], .feed("NPR", "https://feeds.npr.org/1001/rss.xml")),
        (["al jazeera", "aljazeera"], .feed("Al Jazeera", "https://www.aljazeera.com/xml/rss/all.xml")),
        (["the hindu", "hindu"], .feed("The Hindu", "https://www.thehindu.com/feeder/default.rss")),
        (["ndtv"], .feed("NDTV", "https://feeds.feedburner.com/ndtvnews-top-stories")),
        (["google news", "google"], .googleNews),
    ]

    static func source(named name: String) -> NewsSource? {
        let key = NewsSourceList.key(name)
        return entries.first { entry in entry.names.contains { NewsSourceList.key($0) == key } }?.source
    }
}

/// The owner's list of sources and the edits he can ask for. Pure, so the edits are tested
/// without a phone.
enum NewsSourceList {
    static let defaults: [NewsSource] = [.googleNews]

    enum Added: Equatable {
        case added([NewsSource])
        case alreadyThere(NewsSource)
    }

    enum Removed: Equatable {
        case removed(NewsSource, [NewsSource])
        case notFound
        /// The last source stays, so "news" always has somewhere to look.
        case lastOne(NewsSource)
    }

    static func adding(_ source: NewsSource, to list: [NewsSource]) -> Added {
        if let existing = list.first(where: { same($0, source) }) {
            return .alreadyThere(existing)
        }
        return .added(list + [source])
    }

    static func removing(_ name: String, from list: [NewsSource]) -> Removed {
        guard let index = list.firstIndex(where: { key($0.name) == key(name) }) else { return .notFound }
        guard list.count > 1 else { return .lastOne(list[index]) }
        var rest = list
        let gone = rest.remove(at: index)
        return .removed(gone, rest)
    }

    /// "Here are your news sources" in code, one per line.
    static func reply(_ list: [NewsSource]) -> String {
        guard !list.isEmpty else { return "You have no news sources." }
        let lines = list.map { "• " + $0.name }
        let count = list.count == 1 ? "1 news source:" : "\(list.count) news sources:"
        return ([count] + lines).joined(separator: "\n")
    }

    private static func same(_ lhs: NewsSource, _ rhs: NewsSource) -> Bool {
        if lhs.kind == .googleTopStories && rhs.kind == .googleTopStories { return true }
        if let l = lhs.feedURL, let r = rhs.feedURL, l == r { return true }
        return key(lhs.name) == key(rhs.name)
    }

    /// Names compared without case, "the" or a closing "news": "bbc" is "BBC News".
    static func key(_ name: String) -> String {
        var words = NewsText.words(name)
        if words.first == "the" { words.removeFirst() }
        if words.count > 1, words.last == "news" { words.removeLast() }
        return words.joined(separator: " ")
    }
}

/// Where the list is kept on the phone.
protocol NewsSourceStore: Sendable {
    /// Nil until the owner first changes the list.
    func load() -> [NewsSource]?
    func save(_ sources: [NewsSource])
}

extension NewsSourceStore {
    var sources: [NewsSource] { load() ?? NewsSourceList.defaults }
}

/// The list as JSON in the app's own settings on the phone.
final class DefaultsNewsSourceStore: NewsSourceStore, @unchecked Sendable {
    static let key = "newsSources"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [NewsSource]? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode([NewsSource].self, from: data)
    }

    func save(_ sources: [NewsSource]) {
        if let data = try? JSONEncoder().encode(sources) {
            defaults.set(data, forKey: Self.key)
        }
    }
}

final class MemoryNewsSourceStore: NewsSourceStore, @unchecked Sendable {
    private let lock = NSLock()
    private var list: [NewsSource]?

    init(_ list: [NewsSource]? = nil) {
        self.list = list
    }

    func load() -> [NewsSource]? {
        lock.lock(); defer { lock.unlock() }
        return list
    }

    func save(_ sources: [NewsSource]) {
        lock.lock(); defer { lock.unlock() }
        list = sources
    }
}

/// A website named by the owner, and the feed it advertises in its page head.
enum FeedDiscovery {
    /// "bbc.co.uk", "www.example.com/news" or a full address; nil when the text is not one.
    static func site(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?")))
        guard !trimmed.isEmpty, !trimmed.contains(" "), trimmed.contains(".") else { return nil }
        let full = trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://")
            ? trimmed : "https://" + trimmed
        guard let url = URL(string: full), let host = url.host, host.contains("."),
              let last = host.split(separator: ".").last, last.count >= 2, last.allSatisfy(\.isLetter)
        else { return nil }
        return url
    }

    /// The `<link rel="alternate" type="application/rss+xml" href="...">` feed links in an HTML
    /// page, resolved against the page's address, RSS and Atom alike, in page order.
    static func feedLinks(inHTML html: String, base: URL) -> [URL] {
        guard let tag = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        var found: [URL] = []
        for match in tag.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let element = ns.substring(with: match.range)
            guard let rel = attribute("rel", in: element)?.lowercased(), rel.split(separator: " ").contains("alternate"),
                  let type = attribute("type", in: element)?.lowercased(),
                  type.contains("rss+xml") || type.contains("atom+xml"),
                  let href = attribute("href", in: element),
                  let url = URL(string: NewsText.decodeEntities(href), relativeTo: base)?.absoluteURL,
                  !found.contains(url)
            else { continue }
            found.append(url)
        }
        return found
    }

    private static func attribute(_ name: String, in element: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: element, range: NSRange(element.startIndex..., in: element))
        else { return nil }
        for group in 1...3 {
            if let range = Range(match.range(at: group), in: element) {
                return String(element[range])
            }
        }
        return nil
    }
}
