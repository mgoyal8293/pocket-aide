import Foundation

/// Gets bytes from the web. The app uses `URLSession`; tests hand back recorded feeds.
protocol NewsLoader: Sendable {
    func data(from url: URL) async throws -> Data
}

struct URLSessionNewsLoader: NewsLoader {
    func data(from url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("application/rss+xml, application/atom+xml, application/xml, text/xml, text/html;q=0.8", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NewsFetchError.status(http.statusCode)
        }
        return data
    }
}

/// Reaches nothing: every read fails as if offline. The default where nothing real is wanted.
struct OfflineNewsLoader: NewsLoader {
    func data(from url: URL) async throws -> Data {
        throw URLError(.notConnectedToInternet)
    }
}

enum NewsFetchError: Error, Equatable {
    case status(Int)
}

/// Where a list of stories came from, and which sources could not be read.
struct NewsResult: Equatable, Sendable {
    var stories: [NewsStory]
    /// "BBC News (no connection)" - each source that failed, with why.
    var failures: [String] = []
    /// The topic fell back to a Google News search because the feeds had too few stories on it.
    var searched = false
}

/// Fetches the owner's sources straight from each publisher, keeps them 15 minutes, and chooses
/// the stories shown. Code filters, removes duplicates and sorts; the model, when it is there,
/// only picks and orders from the numbered headlines; it never writes a word that is shown.
actor NewsDesk {
    static let cacheLife: TimeInterval = 15 * 60
    static let most = 8
    static let fewest = 5
    /// Fewer stories than this on a topic, and Google News is searched for it.
    static let topicMinimum = 3
    /// The model is shown at most this many headlines, to fit its small window.
    static let candidates = 30

    private let loader: any NewsLoader
    let store: any NewsSourceStore
    private let picker: any NewsPicker
    private let locale: Locale
    private let now: @Sendable () -> Date
    private var cache: [URL: (at: Date, feed: ParsedFeed)] = [:]

    init(loader: any NewsLoader, store: any NewsSourceStore, picker: any NewsPicker,
         locale: Locale, now: @escaping @Sendable () -> Date) {
        self.loader = loader
        self.store = store
        self.picker = picker
        self.locale = locale
        self.now = now
    }

    static func live(locale: Locale) -> NewsDesk {
        NewsDesk(loader: TimedNewsLoader(base: URLSessionNewsLoader()), store: DefaultsNewsSourceStore(), picker: ModelNewsPicker(),
                 locale: locale, now: { Date() })
    }

    /// The stories for "news" or "news about X". `usePicker` is off when the model is already
    /// busy with this message (the news tool), and the newest are shown in time order instead.
    func headlines(topic: String?, usePicker: Bool = true) async -> NewsResult {
        let sources = store.sources
        var failures: [String] = []
        var stories: [NewsStory] = []
        await withTaskGroup(of: (Int, Result<[NewsStory], Error>).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask { (index, await self.stories(from: source)) }
            }
            var results: [(Int, Result<[NewsStory], Error>)] = []
            for await result in group { results.append(result) }
            for (index, result) in results.sorted(by: { $0.0 < $1.0 }) {
                switch result {
                case .success(let found): stories += found
                case .failure(let error): failures.append("\(sources[index].name) (\(Self.reason(error)))")
                }
            }
        }

        let at = now()
        var pool = NewsSelection.unique(NewsSelection.newestFirst(NewsSelection.current(stories, now: at)))
        var searched = false
        let topic = topic.flatMap { NewsSelection.topicWords($0).isEmpty ? nil : $0 }
        if let topic {
            pool = NewsSelection.filter(pool, topic: topic)
            if pool.count < Self.topicMinimum {
                let search = NewsSource(name: "Google News search", kind: .feed,
                                        feedURL: GoogleNews.searchURL(query: topic, locale: locale))
                switch await self.stories(from: search) {
                case .success(let found):
                    searched = true
                    pool = NewsSelection.unique(NewsSelection.newestFirst(pool + NewsSelection.current(found, now: at)))
                case .failure(let error):
                    failures.append("Google News search for \(topic) (\(Self.reason(error)))")
                }
            }
        }

        let candidates = Array(pool.prefix(Self.candidates))
        var chosen: [NewsStory]?
        if usePicker, candidates.count > 1, let order = await picker.pick(candidates, topic: topic) {
            chosen = Self.apply(order, to: candidates)
        }
        return NewsResult(stories: chosen ?? Array(candidates.prefix(Self.most)), failures: failures, searched: searched)
    }

    /// The model's choice, kept only as positions in the list it was shown: positions out of range
    /// or repeated are dropped, at most eight are kept, and when it chose fewer than five the
    /// newest of the rest make up the five.
    static func apply(_ order: [Int], to candidates: [NewsStory]) -> [NewsStory]? {
        var seen: Set<Int> = []
        var picked: [NewsStory] = []
        for index in order where candidates.indices.contains(index) && !seen.contains(index) {
            seen.insert(index)
            picked.append(candidates[index])
            if picked.count == most { break }
        }
        guard !picked.isEmpty else { return nil }
        for (index, story) in candidates.enumerated() where picked.count < min(fewest, candidates.count) && !seen.contains(index) {
            picked.append(story)
        }
        return picked
    }

    private func stories(from source: NewsSource) async -> Result<[NewsStory], Error> {
        guard let url = source.url(locale: locale) else { return .failure(FeedParserError.notAFeed) }
        do {
            let feed = try await feed(at: url)
            return .success(feed.items.compactMap { NewsStory($0, feedSource: source.name) })
        } catch {
            return .failure(error)
        }
    }

    /// A feed read in the last 15 minutes is used again; a failed read is never kept.
    func feed(at url: URL) async throws -> ParsedFeed {
        if let kept = cache[url], now().timeIntervalSince(kept.at) < Self.cacheLife {
            return kept.feed
        }
        let data = try await loader.data(from: url)
        let feed = try FeedParser.parse(data)
        cache[url] = (now(), feed)
        return feed
    }

    // MARK: Sources

    enum AddOutcome: Equatable {
        case added(NewsSource)
        case alreadyThere(NewsSource)
        /// A name Friday has no feed for: the owner is asked for its website.
        case needsSite(String)
        case noFeedFound(site: String)
        case failed(site: String, reason: String)
    }

    /// "add news from BBC" (a name it knows), or a website, whose feed is found from the feed link
    /// the site publishes. `name` is what to call it when the owner named it before giving the site.
    func add(_ request: String, name: String? = nil) async -> AddOutcome {
        if let known = NewsDirectory.source(named: request) {
            return save(known)
        }
        guard let site = FeedDiscovery.site(from: request) else {
            return .needsSite(request)
        }
        let siteName = site.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? request
        do {
            let data = try await loader.data(from: site)
            if let feed = try? FeedParser.parse(data) {
                cache[site] = (now(), feed)
                return save(NewsSource(name: name ?? feed.title ?? siteName, kind: .feed, feedURL: site))
            }
            let html = String(decoding: data, as: UTF8.self)
            for link in FeedDiscovery.feedLinks(inHTML: html, base: site) {
                guard let feed = try? await self.feed(at: link) else { continue }
                return save(NewsSource(name: name ?? Self.shortTitle(feed.title) ?? siteName, kind: .feed, feedURL: link))
            }
            return .noFeedFound(site: siteName)
        } catch {
            return .failed(site: siteName, reason: Self.reason(error))
        }
    }

    func remove(_ name: String) -> NewsSourceList.Removed {
        let outcome = NewsSourceList.removing(name, from: store.sources)
        if case .removed(_, let rest) = outcome {
            store.save(rest)
        }
        return outcome
    }

    func sources() -> [NewsSource] {
        store.sources
    }

    private func save(_ source: NewsSource) -> AddOutcome {
        switch NewsSourceList.adding(source, to: store.sources) {
        case .added(let list):
            store.save(list)
            return .added(source)
        case .alreadyThere(let existing):
            return .alreadyThere(existing)
        }
    }

    /// Feed titles run long ("Al Jazeera – Breaking News, World News ..."); the part before the
    /// first dash or bar names the publisher.
    static func shortTitle(_ title: String?) -> String? {
        guard let title, !title.isEmpty else { return nil }
        for separator in [" - ", " \u{2013} ", " \u{2014} ", " | ", ": "] {
            if let range = title.range(of: separator) {
                let head = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !head.isEmpty { return head }
            }
        }
        return title
    }

    static func reason(_ error: Error) -> String {
        if let status = error as? NewsFetchError, case .status(let code) = status {
            return "the site answered \(code)"
        }
        if WaitError.isStop(error) {
            return "it took too long"
        }
        if let parse = error as? FeedParserError {
            return parse == .notAFeed ? "not a news feed" : "the feed could not be read"
        }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "no connection"
            case .timedOut: return "it took too long"
            case .cannotFindHost, .dnsLookupFailed: return "the site was not found"
            default: return "it could not be reached"
            }
        }
        return "it could not be reached"
    }
}

/// The news a reply shows, handed from the news tool or quick command to the reply, and the
/// source name waiting for its website.
final class NewsConversationState: @unchecked Sendable {
    private let lock = NSLock()
    private var _shown: [NewsStory] = []
    private var _spoken: String?
    private var _awaitingSite: String?
    /// The stories last shown, in order, so "open the second one" means one of them.
    private var _lastShown: [NewsStory] = []

    init() {}

    /// The stories this turn's reply shows, and the one line read aloud for them.
    func show(_ stories: [NewsStory], spoken: String) {
        lock.lock(); defer { lock.unlock() }
        _shown = stories
        _spoken = spoken
        if !stories.isEmpty {
            _lastShown = stories
        }
    }

    var lastShown: [NewsStory] {
        lock.lock(); defer { lock.unlock() }
        return _lastShown
    }

    /// Another area answered: "the second one" no longer means a story.
    func moveOn() {
        lock.lock(); defer { lock.unlock() }
        _lastShown = []
    }

    func takeTurn() -> (stories: [NewsStory], spoken: String?) {
        lock.lock(); defer { lock.unlock() }
        let turn = (_shown, _spoken)
        _shown = []
        _spoken = nil
        return turn
    }

    /// A name the owner asked to add that Friday has no feed for; his next message can be its site.
    var awaitingSite: String? {
        lock.lock(); defer { lock.unlock() }
        return _awaitingSite
    }

    func awaitSite(for name: String?) {
        lock.lock(); defer { lock.unlock() }
        _awaitingSite = name
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        _shown = []
        _spoken = nil
        _awaitingSite = nil
        _lastShown = []
    }
}

/// The words of every news reply, built in code.
enum NewsReply {
    static func count(_ n: Int) -> String {
        n == 1 ? "Here is 1 story." : "Here are \(n) stories."
    }

    /// What is shown above the cards: the count, the topic, and each source that failed.
    static func text(_ result: NewsResult, topic: String?) -> String {
        var lines: [String] = []
        let topicWords = topic.map { NewsSelection.topicWords($0).joined(separator: " ") } ?? ""
        if result.stories.isEmpty {
            lines.append(topicWords.isEmpty ? "No news came back." : "No news about \(topicWords) came back.")
        } else if topicWords.isEmpty {
            lines.append(count(result.stories.count))
        } else {
            let n = result.stories.count
            lines.append((n == 1 ? "Here is 1 story" : "Here are \(n) stories") + " about \(topicWords)"
                + (result.searched ? ", with a Google News search." : "."))
        }
        for failure in result.failures {
            lines.append("Couldn't get \(failure).")
        }
        return lines.joined(separator: "\n")
    }

    /// Read aloud: only the count. The stories are shown, not read.
    static func spoken(_ result: NewsResult, shownText: String) -> String {
        result.stories.isEmpty ? shownText : count(result.stories.count)
    }

    static func added(_ outcome: NewsDesk.AddOutcome) -> String {
        switch outcome {
        case .added(let source):
            return "Added \(source.name). Say \"news\" to see it with your other sources."
        case .alreadyThere(let source):
            return "\(source.name) is already one of your news sources."
        case .needsSite(let name):
            return "I don't know where \(name) publishes its news. What is its website? For example: \(example(name))"
        case .noFeedFound(let site):
            return "I couldn't find a news feed on \(site). If it has an RSS link, send me that address."
        case .failed(let site, let reason):
            return "I couldn't read \(site): \(reason)."
        }
    }

    static func removed(_ outcome: NewsSourceList.Removed, name: String) -> String {
        switch outcome {
        case .removed(let source, let rest):
            return "Removed \(source.name). News now comes from " + names(rest) + "."
        case .notFound:
            return "\(name) isn't one of your news sources. Say \"news sources\" to see them."
        case .lastOne(let source):
            return "\(source.name) is your only news source, so it stays. Add another first, for example: add news from BBC."
        }
    }

    static func names(_ list: [NewsSource]) -> String {
        let all = list.map(\.name)
        guard all.count > 1 else { return all.first ?? "nowhere" }
        return all.dropLast().joined(separator: ", ") + " and " + all.last!
    }

    private static func example(_ name: String) -> String {
        let word = NewsText.words(name).joined()
        return (word.isEmpty ? "example" : word) + ".com"
    }
}
