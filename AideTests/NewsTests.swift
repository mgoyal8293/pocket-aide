import XCTest
@testable import Aide

/// Recorded sample feeds from the test bundle, and a loader that serves them instead of the web.
enum FeedFixtures {
    private final class Marker {}

    static func data(_ name: String, _ ext: String = "xml") -> Data {
        let bundle = Bundle(for: Marker.self)
        guard let url = bundle.url(forResource: name, withExtension: ext), let data = try? Data(contentsOf: url) else {
            XCTFail("Missing sample feed \(name).\(ext) in the test bundle")
            return Data()
        }
        return data
    }

    static var googleTopURL: URL { GoogleNews.topStoriesURL(locale: TestClock.locale) }
    static let heraldURL = URL(string: "https://www.sample-herald.test/rss.xml")!
    static let weeklyURL = URL(string: "https://sample-weekly.test/feed.atom")!
    static var cricketSearchURL: URL { GoogleNews.searchURL(query: "cricket", locale: TestClock.locale) }
}

final class FakeNewsLoader: NewsLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var pages: [URL: Data]
    private var failures: [URL: Error]
    private var _requests: [URL] = []

    init(pages: [URL: Data] = [:], failures: [URL: Error] = [:]) {
        self.pages = pages
        self.failures = failures
    }

    var requests: [URL] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    func data(from url: URL) async throws -> Data {
        lock.lock()
        _requests.append(url)
        let page = pages[url]
        let failure = failures[url]
        lock.unlock()
        if let failure { throw failure }
        guard let page else { throw NewsFetchError.status(404) }
        return page
    }
}

/// A picker that answers with fixed positions, recording what it was shown.
final class FixedPicker: NewsPicker, @unchecked Sendable {
    let order: [Int]?
    private let lock = NSLock()
    private var _shown: [[NewsStory]] = []

    init(_ order: [Int]?) {
        self.order = order
    }

    var shown: [[NewsStory]] {
        lock.lock(); defer { lock.unlock() }
        return _shown
    }

    func pick(_ stories: [NewsStory], topic: String?) async -> [Int]? {
        lock.lock(); _shown.append(stories); lock.unlock()
        return order
    }
}

/// A clock tests can move forward.
final class TestNow: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date = TestClock.now) {
        self.value = value
    }

    var date: Date {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        value = value.addingTimeInterval(seconds)
    }
}

// MARK: - Parsing

final class FeedParserTests: XCTestCase {
    func testGoogleNewsRSS() throws {
        let feed = try FeedParser.parse(FeedFixtures.data("google-top"))
        XCTAssertEqual(feed.title, "Top stories - Google News")
        XCTAssertEqual(feed.items.count, 5)
        let first = feed.items[0]
        XCTAssertEqual(first.title, "City council approves new river bridge after long debate - Example Times")
        XCTAssertEqual(first.sourceName, "Example Times")
        XCTAssertEqual(first.link, URL(string: "https://news.google.com/rss/articles/sample-bridge?oc=5"))
        XCTAssertEqual(first.published, TestClock.date(2026, 12, 14, 7, 5), "12:05 GMT is 07:05 in Toronto")
        XCTAssertTrue(first.summary.hasPrefix("City council approves new river bridge after long debate Example Times"),
                      "The escaped HTML is made plain: \(first.summary)")
    }

    func testPublisherRSS() throws {
        let feed = try FeedParser.parse(FeedFixtures.data("publisher-rss"))
        XCTAssertEqual(feed.title, "Sample Herald - Top Stories")
        XCTAssertEqual(feed.items.count, 5)
        let bridge = feed.items[0]
        XCTAssertNil(bridge.sourceName)
        XCTAssertEqual(bridge.summary, "The vote ends three years of argument over where the crossing should go, and work could start in spring.")
        XCTAssertEqual(bridge.published, TestClock.date(2026, 12, 14, 6, 45), "17:15 +05:30 is 06:45 in Toronto")

        let rail = feed.items[2]
        XCTAssertEqual(rail.title, "Rail line & station upgrade \u{2013} what changes for commuters")
        XCTAssertEqual(rail.link, URL(string: "https://www.sample-herald.test/news/rail"), "A permalink guid stands in for a missing link")
        XCTAssertEqual(rail.summary, "Timetables change from Monday \u{2014} here is what to expect.")
        XCTAssertEqual(rail.published, TestClock.date(2026, 12, 14, 9, 0))
    }

    func testAtom() throws {
        let feed = try FeedParser.parse(FeedFixtures.data("publisher-atom"))
        XCTAssertEqual(feed.title, "Sample Weekly")
        XCTAssertEqual(feed.items.count, 2)
        let library = feed.items[0]
        XCTAssertEqual(library.title, "New library opens with a rooftop reading garden")
        XCTAssertEqual(library.link, URL(string: "https://sample-weekly.test/2026/12/library"), "The alternate link, not self")
        XCTAssertEqual(library.published, TestClock.date(2026, 12, 14, 6, 30), "published wins over updated")
        XCTAssertEqual(library.summary, "The three-storey building holds 200,000 books.")

        let cave = feed.items[1]
        XCTAssertEqual(cave.title, "Scientists map the deepest cave in the region", "The nested source's title is not the entry's")
        XCTAssertEqual(cave.link, URL(string: "https://sample-weekly.test/2026/12/cave"))
        XCTAssertEqual(cave.published, TestClock.date(2026, 12, 14, 3, 15), "updated, with its +01:00 offset")
        XCTAssertEqual(cave.summary, "A team spent eleven days underground.", "xhtml content reaches the summary")
        XCTAssertNil(cave.sourceName)
    }

    func testAnHTMLPageIsNotAFeed() {
        XCTAssertThrowsError(try FeedParser.parse(FeedFixtures.data("site-home", "html"))) { error in
            XCTAssertEqual(error as? FeedParserError, .notAFeed)
        }
        XCTAssertThrowsError(try FeedParser.parse(Data("not xml at all".utf8)))
    }

    func testFeedDates() {
        XCTAssertNotNil(FeedDate.parse("Mon, 14 Dec 2026 09:00:00 GMT"))
        XCTAssertNotNil(FeedDate.parse("Mon, 14 Dec 2026 09:00:00 +0530"))
        XCTAssertNotNil(FeedDate.parse("2026-12-14T09:00:00Z"))
        XCTAssertNotNil(FeedDate.parse("2026-12-14T09:00:00.123+05:30"))
        XCTAssertNil(FeedDate.parse("yesterday"))
    }
}

// MARK: - Text: trim, age, headline

final class NewsTextTests: XCTestCase {
    func testSummaryIsCutAtAWordToAboutTwoLines() {
        let long = "Stall holders say mild weather and new opening hours brought more visitors than any December since the markets began, with some selling out."
        let trimmed = NewsText.summary(long, headline: "Farmers' markets see record winter crowds")
        XCTAssertTrue(trimmed.hasSuffix("\u{2026}"))
        XCTAssertLessThanOrEqual(trimmed.count, NewsText.summaryLimit + 1)
        XCTAssertTrue(long.hasPrefix(String(trimmed.dropLast())), "Cut, never reworded")
        XCTAssertFalse(trimmed.dropLast().hasSuffix(" "))

        XCTAssertEqual(NewsText.summary("Short and whole.", headline: "Other"), "Short and whole.")
    }

    func testSummaryThatRepeatsTheHeadlineIsDropped() {
        XCTAssertEqual(NewsText.summary("Museum reopens after two-year restoration Example Times", headline: "Museum reopens after two-year restoration"), "")
    }

    func testAge() {
        let now = TestClock.now
        XCTAssertEqual(NewsText.age(of: now.addingTimeInterval(-20), now: now), "now")
        XCTAssertEqual(NewsText.age(of: now.addingTimeInterval(-45 * 60), now: now), "45m")
        XCTAssertEqual(NewsText.age(of: now.addingTimeInterval(-2 * 3600 - 59 * 60), now: now), "2h")
        XCTAssertEqual(NewsText.age(of: now.addingTimeInterval(-50 * 3600), now: now), "2d")
        XCTAssertEqual(NewsText.age(of: now.addingTimeInterval(300), now: now), "now", "A clock a little ahead is not negative")
        XCTAssertNil(NewsText.age(of: nil, now: now))
    }

    func testGooglesPublisherEndingIsTakenOffOnlyWhenItIsTheSource() {
        XCTAssertEqual(NewsText.headline("Storm brings heavy snow - Sample Daily", source: "Sample Daily"), "Storm brings heavy snow")
        XCTAssertEqual(NewsText.headline("Q&A - the answers", source: "Sample Daily"), "Q&A - the answers")
        XCTAssertEqual(NewsText.headline("Storm brings heavy snow - Sample Daily", source: nil), "Storm brings heavy snow - Sample Daily")
    }

    func testCardShowsHeadlineSourceAgeAndLink() throws {
        let item = try FeedParser.parse(FeedFixtures.data("google-top")).items[1]
        let story = try XCTUnwrap(NewsStory(item, feedSource: "Google News"))
        let card = NewsCard(story, now: TestClock.now)
        XCTAssertEqual(card.headline, "Storm brings heavy snow to the north, schools closed")
        XCTAssertEqual(card.byline, "Sample Daily \u{00B7} 45m")
        XCTAssertEqual(card.summary, "", "Google's description only repeats the headline")
        XCTAssertEqual(card.link, URL(string: "https://news.google.com/rss/articles/sample-storm?oc=5"))
    }

    func testAPlainTitleKeepsAngleBrackets() throws {
        let xml = """
            <rss version="2.0"><channel><title>T</title>
            <item><title>Index falls &lt;2% as rates rise &gt; forecast</title><link>https://a.test/1</link></item>
            <item><title>&lt;b&gt;Bold&lt;/b&gt; headline</title><link>https://a.test/2</link></item>
            </channel></rss>
            """
        let items = try FeedParser.parse(Data(xml.utf8)).items
        XCTAssertEqual(items.map(\.title), ["Index falls <2% as rates rise > forecast", "Bold headline"])
    }

    func testPlainText() {
        XCTAssertEqual(NewsText.plain("<p>A &amp; B&nbsp;&#8212; C&#x2019;s</p>"), "A & B \u{2014} C\u{2019}s")
        XCTAssertEqual(NewsText.plain("Tom &unknown; Jerry"), "Tom &unknown; Jerry")
    }
}

// MARK: - Topic filter and duplicates

final class NewsSelectionTests: XCTestCase {
    private func story(_ headline: String, _ link: String, hoursAgo: Double, description: String = "") -> NewsStory {
        NewsStory(headline: headline, link: URL(string: link)!, source: "Test",
                  published: TestClock.now.addingTimeInterval(-hoursAgo * 3600), description: description)
    }

    func testTopicMatchesHeadlineOrDescription() {
        let stories = [
            story("Home side wins the cricket test", "https://a.test/1", hoursAgo: 1),
            story("Young bowler called up", "https://a.test/2", hoursAgo: 2, description: "A Cricket board statement said"),
            story("Rates held steady", "https://a.test/3", hoursAgo: 3),
            story("Election results due tonight", "https://a.test/4", hoursAgo: 4),
        ]
        XCTAssertEqual(NewsSelection.filter(stories, topic: "cricket").map(\.link.absoluteString), ["https://a.test/1", "https://a.test/2"])
        XCTAssertEqual(NewsSelection.filter(stories, topic: "the elections").count, 1, "Plural and \"the\" still match")
        XCTAssertEqual(NewsSelection.filter(stories, topic: "interest rates").count, 0, "Every word must be there")
        XCTAssertEqual(NewsSelection.filter(stories, topic: "news").count, 4, "No topic words: nothing filtered")
    }

    func testDuplicatesAcrossSourcesAreRemovedKeepingTheFirst() {
        let stories = [
            story("City council approves new river bridge after long debate", "https://news.google.com/1", hoursAgo: 1),
            story("City council approves new river bridge after a long debate", "https://herald.test/bridge", hoursAgo: 2),
            story("Storm brings heavy snow", "https://herald.test/storm", hoursAgo: 3),
            story("Storm brings heavy snow", "https://other.test/storm", hoursAgo: 4),
            story("Something else entirely", "https://herald.test/storm#comments", hoursAgo: 5),
            story("Bridge opens", "https://x.test/a", hoursAgo: 6),
        ]
        XCTAssertEqual(NewsSelection.unique(stories).map(\.link.absoluteString),
                       ["https://news.google.com/1", "https://herald.test/storm", "https://x.test/a"])
    }

    func testNewestFirstWithUndatedLast() {
        let undated = NewsStory(headline: "Undated", link: URL(string: "https://a.test/u")!, source: "T", published: nil)
        let sorted = NewsSelection.newestFirst([story("Old", "https://a.test/o", hoursAgo: 5), undated, story("New", "https://a.test/n", hoursAgo: 1)])
        XCTAssertEqual(sorted.map(\.headline), ["New", "Old", "Undated"])
    }

    func testModelChoiceIsKeptOnlyAsValidPositions() {
        let candidates = (0..<10).map { story("Story \($0)", "https://a.test/\($0)", hoursAgo: Double($0)) }
        let picked = NewsDesk.apply([3, 3, 42, -1, 0], to: candidates)
        XCTAssertEqual(picked?.map(\.headline), ["Story 3", "Story 0", "Story 1", "Story 2", "Story 4"],
                       "Repeats and out-of-range numbers dropped; topped up to five with the newest")
        XCTAssertEqual(NewsDesk.apply(Array((0..<10).reversed()), to: candidates)?.count, 8, "At most eight")
        XCTAssertNil(NewsDesk.apply([99], to: candidates), "Nothing usable: time order instead")
    }
}

// MARK: - Fetching, cache, failures, topic fallback

final class NewsDeskTests: XCTestCase {
    private func desk(loader: FakeNewsLoader, sources: [NewsSource]? = nil, picker: any NewsPicker = TimeOrderPicker(),
                      clock: TestNow = TestNow()) -> NewsDesk {
        NewsDesk(loader: loader, store: MemoryNewsSourceStore(sources), picker: picker,
                 locale: TestClock.locale, now: { clock.date })
    }

    private var bothFeeds: [URL: Data] {
        [
            FeedFixtures.googleTopURL: FeedFixtures.data("google-top"),
            FeedFixtures.heraldURL: FeedFixtures.data("publisher-rss"),
        ]
    }

    private let herald = NewsSource(name: "Sample Herald", kind: .feed, feedURL: FeedFixtures.heraldURL)

    func testDefaultIsGoogleNewsForThePhonesRegion() async {
        let loader = FakeNewsLoader(pages: bothFeeds)
        let result = await desk(loader: loader).headlines(topic: nil)
        XCTAssertEqual(loader.requests, [URL(string: "https://news.google.com/rss?hl=en-US&gl=US&ceid=US:en")!])
        XCTAssertEqual(result.stories.count, 5)
        XCTAssertEqual(result.stories.first?.headline, "Storm brings heavy snow to the north, schools closed", "Newest first without the model")
        XCTAssertEqual(result.failures, [])
    }

    func testWithoutTheModelTheNewestAreShownInTimeOrderAcrossSourcesWithoutDuplicates() async {
        let loader = FakeNewsLoader(pages: bothFeeds)
        let result = await desk(loader: loader, sources: [.googleNews, herald]).headlines(topic: nil)
        XCTAssertEqual(result.stories.count, NewsDesk.most)
        let dates = result.stories.compactMap(\.published)
        XCTAssertEqual(dates, dates.sorted(by: >))
        XCTAssertEqual(result.stories.filter { $0.headline.contains("river bridge") }.count, 1, "The bridge story once, not twice")
        XCTAssertFalse(result.stories.contains { $0.headline.contains("no longer news") }, "Ten days old is not current")
        XCTAssertEqual(result.stories[0].headline, "Rail line & station upgrade \u{2013} what changes for commuters")
        XCTAssertEqual(result.stories[0].source, "Sample Herald")
    }

    func testTheModelOnlyPicksAndOrdersByPosition() async {
        let picker = FixedPicker([2, 0])
        let result = await desk(loader: FakeNewsLoader(pages: bothFeeds), sources: [.googleNews, herald], picker: picker).headlines(topic: nil)
        let shown = picker.shown.first ?? []
        XCTAssertEqual(result.stories.prefix(2).map(\.headline), [shown[2].headline, shown[0].headline])
        XCTAssertEqual(result.stories.count, 5, "Topped up to five")
        XCTAssertTrue(result.stories.allSatisfy { story in shown.contains(story) }, "Every story is one the feeds gave, unchanged")
    }

    func testRepeatedAsksWithinFifteenMinutesUseTheCache() async {
        let loader = FakeNewsLoader(pages: bothFeeds)
        let clock = TestNow()
        let news = desk(loader: loader, clock: clock)
        _ = await news.headlines(topic: nil)
        clock.advance(14 * 60)
        _ = await news.headlines(topic: nil)
        XCTAssertEqual(loader.requests.count, 1)
        clock.advance(2 * 60)
        _ = await news.headlines(topic: nil)
        XCTAssertEqual(loader.requests.count, 2, "After 15 minutes the feed is read again")
    }

    func testAFailedSourceIsNamedAndTheOthersStillShow() async {
        let loader = FakeNewsLoader(pages: [FeedFixtures.googleTopURL: FeedFixtures.data("google-top")],
                                    failures: [FeedFixtures.heraldURL: URLError(.notConnectedToInternet)])
        let result = await desk(loader: loader, sources: [.googleNews, herald]).headlines(topic: nil)
        XCTAssertEqual(result.failures, ["Sample Herald (no connection)"])
        XCTAssertEqual(result.stories.count, 5)
        let text = NewsReply.text(result, topic: nil)
        XCTAssertEqual(text, "Here are 5 stories.\nCouldn't get Sample Herald (no connection).")
        XCTAssertEqual(NewsReply.spoken(result, shownText: text), "Here are 5 stories.", "Only the count is spoken")
    }

    func testAFailedFetchIsNotCached() async {
        let loader = FakeNewsLoader(failures: [FeedFixtures.googleTopURL: URLError(.timedOut)])
        let news = desk(loader: loader)
        let first = await news.headlines(topic: nil)
        XCTAssertEqual(first.failures, ["Google News (it took too long)"])
        XCTAssertEqual(NewsReply.text(first, topic: nil), "No news came back.\nCouldn't get Google News (it took too long).")
        _ = await news.headlines(topic: nil)
        XCTAssertEqual(loader.requests.count, 2)
    }

    func testTopicKeepsOnlyStoriesThatMentionIt() async {
        let loader = FakeNewsLoader(pages: bothFeeds)
        let result = await desk(loader: loader, sources: [.googleNews, herald]).headlines(topic: "cricket")
        XCTAssertEqual(result.stories.map(\.headline), [
            "Home side wins the cricket test by six wickets",
            "Cricket: young bowler called up to the national squad",
        ], "Newest first")
        XCTAssertFalse(result.searched, "Two is fewer than three, but the search could not be read")
        XCTAssertEqual(result.failures, ["Google News search for cricket (the site answered 404)"])
    }

    func testTopicFallsBackToGoogleNewsSearchWhenTheFeedsHaveFewerThanThree() async {
        var pages = bothFeeds
        pages[FeedFixtures.cricketSearchURL] = FeedFixtures.data("google-search-cricket")
        let loader = FakeNewsLoader(pages: pages)
        let result = await desk(loader: loader).headlines(topic: "cricket")
        XCTAssertTrue(result.searched)
        XCTAssertEqual(loader.requests.last, URL(string: "https://news.google.com/rss/search?q=cricket&hl=en-US&gl=US&ceid=US:en")!)
        XCTAssertEqual(result.stories.map(\.headline), [
            "Rain delays the second day of the cricket test",
            "Captain names squad for the one-day series",
            "Home side wins the cricket test by six wickets",
        ], "The search's stories join the feed's, the shared one once")
        XCTAssertEqual(NewsReply.text(result, topic: "cricket"), "Here are 3 stories about cricket, with a Google News search.")
    }

    func testEditionComesFromTheLocale() {
        XCTAssertEqual(GoogleNews.topStoriesURL(locale: Locale(identifier: "en_IN")).absoluteString,
                       "https://news.google.com/rss?hl=en-IN&gl=IN&ceid=IN:en")
        XCTAssertEqual(GoogleNews.topStoriesURL(locale: Locale(identifier: "en_CA")).absoluteString,
                       "https://news.google.com/rss?hl=en-CA&gl=CA&ceid=CA:en")
        XCTAssertEqual(GoogleNews.topStoriesURL(locale: Locale(identifier: "hi_IN")).absoluteString,
                       "https://news.google.com/rss?hl=hi&gl=IN&ceid=IN:hi")
        XCTAssertEqual(GoogleNews.searchURL(query: "stock market", locale: Locale(identifier: "en_IN")).absoluteString,
                       "https://news.google.com/rss/search?q=stock%20market&hl=en-IN&gl=IN&ceid=IN:en")
    }
}

// MARK: - The sources list

final class NewsSourceTests: XCTestCase {
    private func desk(_ loader: FakeNewsLoader = FakeNewsLoader(), store: MemoryNewsSourceStore = MemoryNewsSourceStore()) -> NewsDesk {
        NewsDesk(loader: loader, store: store, picker: TimeOrderPicker(), locale: TestClock.locale, now: { TestClock.now })
    }

    func testListStartsWithGoogleNews() {
        let store = MemoryNewsSourceStore()
        XCTAssertEqual(store.sources, [.googleNews])
        XCTAssertEqual(NewsSourceList.reply(store.sources), "1 news source:\n• Google News")
    }

    func testAddingAKnownPublisherByName() async {
        let store = MemoryNewsSourceStore()
        let outcome = await desk(store: store).add("bbc")
        XCTAssertEqual(outcome, .added(.feed("BBC News", "https://feeds.bbci.co.uk/news/rss.xml")))
        XCTAssertEqual(store.sources.map(\.name), ["Google News", "BBC News"])
        XCTAssertEqual(NewsReply.added(outcome), "Added BBC News. Say \"news\" to see it with your other sources.")

        let again = await desk(store: store).add("BBC News")
        XCTAssertEqual(again, .alreadyThere(.feed("BBC News", "https://feeds.bbci.co.uk/news/rss.xml")))
        XCTAssertEqual(store.sources.count, 2)
    }

    func testRemovingBySpokenName() async {
        let store = MemoryNewsSourceStore([.googleNews, .feed("BBC News", "https://feeds.bbci.co.uk/news/rss.xml")])
        let news = desk(store: store)
        let removed = await news.remove("google news")
        XCTAssertEqual(NewsReply.removed(removed, name: "google news"), "Removed Google News. News now comes from BBC News.")
        XCTAssertEqual(store.sources.map(\.name), ["BBC News"])

        let last = await news.remove("bbc")
        XCTAssertEqual(last, .lastOne(.feed("BBC News", "https://feeds.bbci.co.uk/news/rss.xml")), "The last source stays")
        XCTAssertEqual(store.sources.count, 1)

        let missing = await news.remove("Daily Planet")
        XCTAssertEqual(missing, .notFound)
    }

    func testAnUnknownNameAsksForTheSite() async {
        let outcome = await desk().add("Sample Herald")
        XCTAssertEqual(outcome, .needsSite("Sample Herald"))
        XCTAssertEqual(NewsReply.added(outcome),
                       "I don't know where Sample Herald publishes its news. What is its website? For example: sampleherald.com")
    }

    func testASiteIsReadForTheFeedLinkItPublishes() async {
        let home = URL(string: "https://www.sample-herald.test")!
        let loader = FakeNewsLoader(pages: [
            home: FeedFixtures.data("site-home", "html"),
            FeedFixtures.heraldURL: FeedFixtures.data("publisher-rss"),
        ])
        let store = MemoryNewsSourceStore()
        let outcome = await desk(loader, store: store).add("www.sample-herald.test", name: "Sample Herald")
        XCTAssertEqual(outcome, .added(NewsSource(name: "Sample Herald", kind: .feed, feedURL: FeedFixtures.heraldURL)))
        XCTAssertEqual(loader.requests, [home, FeedFixtures.heraldURL], "The page, then the first feed it links")
        XCTAssertEqual(store.sources.count, 2)
    }

    func testASiteWithNoFeedSaysSo() async {
        let home = URL(string: "https://nofeed.test")!
        let loader = FakeNewsLoader(pages: [home: Data("<html><head><title>x</title></head></html>".utf8)])
        let outcome = await desk(loader).add("nofeed.test")
        XCTAssertEqual(outcome, .noFeedFound(site: "nofeed.test"))
    }

    func testFeedLinksInAPage() {
        let html = String(decoding: FeedFixtures.data("site-home", "html"), as: UTF8.self)
        let links = FeedDiscovery.feedLinks(inHTML: html, base: URL(string: "https://www.sample-herald.test/")!)
        XCTAssertEqual(links.map(\.absoluteString), ["https://www.sample-herald.test/rss.xml", "https://www.sample-herald.test/feed.atom"])
    }

    func testWhatCountsAsASite() {
        XCTAssertEqual(FeedDiscovery.site(from: "bbc.co.uk")?.absoluteString, "https://bbc.co.uk")
        XCTAssertEqual(FeedDiscovery.site(from: "https://example.test/news.")?.absoluteString, "https://example.test/news")
        XCTAssertNil(FeedDiscovery.site(from: "Sample Herald"))
        XCTAssertNil(FeedDiscovery.site(from: "3.5"))
    }

    func testTheListIsKeptOnThePhone() {
        let defaults = UserDefaults(suiteName: "NewsSourceTests")!
        defaults.removePersistentDomain(forName: "NewsSourceTests")
        let store = DefaultsNewsSourceStore(defaults: defaults)
        XCTAssertNil(store.load())
        store.save([.googleNews, .feed("NPR", "https://feeds.npr.org/1001/rss.xml")])
        XCTAssertEqual(DefaultsNewsSourceStore(defaults: defaults).sources.map(\.name), ["Google News", "NPR"])
        defaults.removePersistentDomain(forName: "NewsSourceTests")
    }
}

// MARK: - Commands and the conversation

final class NewsCommandTests: XCTestCase {
    private func parse(_ text: String) -> FastCommand? {
        FastPath.parse(text, now: TestClock.now, calendar: TestClock.calendar)
    }

    func testNewsCommands() {
        XCTAssertEqual(parse("news"), .news(topic: nil))
        XCTAssertEqual(parse("News?"), .news(topic: nil))
        XCTAssertEqual(parse("what's the news"), .news(topic: nil))
        XCTAssertEqual(parse("What\u{2019}s the latest news today?"), .news(topic: nil))
        XCTAssertEqual(parse("show me the headlines"), .news(topic: nil))
        XCTAssertEqual(parse("today's news"), .news(topic: nil))
        XCTAssertEqual(parse("news about cricket"), .news(topic: "cricket"))
        XCTAssertEqual(parse("what's the news on the Budget"), .news(topic: "the Budget"))
        XCTAssertEqual(parse("cricket news"), .news(topic: "cricket"))
        XCTAssertEqual(parse("stock market news"), .news(topic: "stock market"))
    }

    func testSourceCommands() {
        XCTAssertEqual(parse("news sources"), .newsSources)
        XCTAssertEqual(parse("which news sources"), .newsSources)
        XCTAssertEqual(parse("Add news from BBC"), .addNewsSource("BBC"))
        XCTAssertEqual(parse("add The Hindu to my news"), .addNewsSource("The Hindu"))
        XCTAssertEqual(parse("add news from www.sample-herald.test"), .addNewsSource("www.sample-herald.test"))
        XCTAssertEqual(parse("remove Google News"), .removeNewsSource("Google News"))
        XCTAssertEqual(parse("remove BBC from my news sources"), .removeNewsSource("BBC"))
        XCTAssertEqual(parse("stop news from NDTV"), .removeNewsSource("NDTV"))
    }

    func testOtherSentencesAreNotNews() {
        XCTAssertNil(parse("delete the news"))
        XCTAssertNil(parse("what's the weather like"))
        XCTAssertEqual(parse("when did I last read the news"), .lastTime(subject: "read the news"))
        XCTAssertEqual(parse("note: watched the evening news"), .note("watched the evening news"))
        XCTAssertNil(parse("did you see the news"))
        XCTAssertNil(parse("That\u{2019}s great news!"), "A remark, for the model")
        XCTAssertNil(parse("good news"))
        XCTAssertNil(parse("bad news"))
        XCTAssertNil(parse("so much sad news"))
        XCTAssertNil(parse("it's news to me"))
    }

    func testRouting() {
        XCTAssertEqual(ToolRouter.domains(for: "anything in the news about the floods?"), [.news])
        XCTAssertEqual(ToolRouter.domains(for: "remind me to read the news tomorrow"), ToolDomain.all.union([.news]))
        XCTAssertEqual(ToolRouter.domains(for: "delete it"), ToolDomain.all)
        XCTAssertFalse(ToolDomain.all.contains(.news), "News takes room only when asked for")
    }

    @MainActor
    func testNewsReplyShowsCardsAndSpeaksOnlyTheCount() async {
        let loader = FakeNewsLoader(pages: [FeedFixtures.googleTopURL: FeedFixtures.data("google-top")])
        var dependencies = ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(), calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now })
        dependencies.newsDesk = NewsDesk(loader: loader, store: MemoryNewsSourceStore(), picker: TimeOrderPicker(),
                                         locale: TestClock.locale, now: { TestClock.now })
        let aide = AideSession(dependencies: dependencies)
        XCTAssertTrue(aide.answersWithoutModel("news"), "News works while the model is unavailable")

        let reply = await aide.reply(to: "news")
        XCTAssertEqual(reply.text, "Here are 5 stories.")
        XCTAssertEqual(reply.spoken, "Here are 5 stories.")
        XCTAssertEqual(reply.news.count, 5)
        XCTAssertEqual(reply.news.first?.byline, "Sample Daily \u{00B7} 45m")

        let next = await aide.reply(to: "news sources")
        XCTAssertEqual(next.text, "1 news source:\n• Google News")
        XCTAssertTrue(next.news.isEmpty, "Cards belong to the reply that fetched them")
    }

    @MainActor
    func testAnUnknownSourceIsAskedAboutAndTheNextMessageGivesItsSite() async {
        let home = URL(string: "https://www.sample-herald.test")!
        let loader = FakeNewsLoader(pages: [
            home: FeedFixtures.data("site-home", "html"),
            FeedFixtures.heraldURL: FeedFixtures.data("publisher-rss"),
        ])
        let store = MemoryNewsSourceStore()
        var dependencies = ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(), calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now })
        dependencies.newsDesk = NewsDesk(loader: loader, store: store, picker: TimeOrderPicker(),
                                         locale: TestClock.locale, now: { TestClock.now })
        let aide = AideSession(dependencies: dependencies)

        let ask = await aide.reply(to: "add news from Sample Herald")
        XCTAssertTrue(ask.text.hasPrefix("I don't know where Sample Herald publishes its news."), ask.text)
        XCTAssertTrue(aide.answersWithoutModel("www.sample-herald.test"))

        let added = await aide.reply(to: "www.sample-herald.test")
        XCTAssertEqual(added.text, "Added Sample Herald. Say \"news\" to see it with your other sources.")
        XCTAssertEqual(store.sources.map(\.name), ["Google News", "Sample Herald"])
    }
}
