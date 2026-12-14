import XCTest
@testable import Aide

/// Records what was searched for, and returns what it was given - the network is never touched.
final class FakeWebSearch: WebSearching, @unchecked Sendable {
    private let lock = NSLock()
    private var _queries: [String] = []
    private let sources: [WebSource]
    private let failure: Error?

    init(_ sources: [WebSource] = [], failure: Error? = nil) {
        self.sources = sources
        self.failure = failure
    }

    var queries: [String] {
        lock.lock(); defer { lock.unlock() }
        return _queries
    }

    func search(_ query: String) async throws -> [WebSource] {
        lock.lock()
        _queries.append(query)
        lock.unlock()
        if let failure { throw failure }
        return sources
    }
}

/// Returns a fixed rewording, as the on-device model might.
struct FakeSummarizer: WebSummarizing {
    let text: String?

    func summarize(question: String, passage: String) async -> String? { text }
}

private func samples(_ json: String) throws -> [WebSource] {
    try WikipediaSearch.parse(Data(json.utf8))
}

/// Web answers: the recorded responses parsed, the answer picked from them, every number and name
/// of a reworded answer checked against the source, "I couldn't find that", and the routing.
final class WebAnswerTests: XCTestCase {
    // MARK: Parsing the recorded responses

    func testWikipediaResultsAreReadInSearchOrderWithTheirPages() throws {
        let sources = try samples(WebSamples.wikipediaOunce)
        XCTAssertEqual(sources.map(\.title), ["Troy weight", "Ounce", "Gram"])
        XCTAssertEqual(sources[1].url.absoluteString, "https://en.wikipedia.org/wiki/Ounce")
        XCTAssertTrue(sources[1].text.contains("The avoirdupois ounce (exactly 28.349523125 g)"), sources[1].text)
    }

    func testWikipediaWithNoHitsGivesNoSources() throws {
        XCTAssertEqual(try samples(WebSamples.wikipediaNothing), [])
    }

    func testInstantAnswerAbstractIsReadWithItsPage() throws {
        let sources = try InstantAnswerSearch.parse(Data(WebSamples.instantLima.utf8))
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(sources.first?.title, "Lima")
        XCTAssertEqual(sources.first?.url.absoluteString, "https://en.wikipedia.org/wiki/Lima")
        XCTAssertTrue(sources.first?.text.hasPrefix("Lima is the capital and largest city of Peru") ?? false)
    }

    func testInstantAnswerWithNothingGivesNoSources() throws {
        XCTAssertEqual(try InstantAnswerSearch.parse(Data(WebSamples.instantNothing.utf8)), [])
    }

    func testTheRequestsCarryOnlyTheSearchWords() throws {
        let wiki = try XCTUnwrap(WikipediaSearch.request("capital peru").url)
        XCTAssertEqual(wiki.host(), "en.wikipedia.org")
        let wikiItems = try XCTUnwrap(URLComponents(url: wiki, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(wikiItems.first { $0.name == "gsrsearch" }?.value, "capital peru")

        let instant = try XCTUnwrap(InstantAnswerSearch.request("capital peru").url)
        XCTAssertEqual(instant.host(), "api.duckduckgo.com")
        let instantItems = try XCTUnwrap(URLComponents(url: instant, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(instantItems.first { $0.name == "q" }?.value, "capital peru")
    }

    func testOneServiceFailingStillGivesTheOther() async throws {
        let combined = CombinedWebSearch(
            instant: FakeWebSearch(failure: URLError(.notConnectedToInternet)),
            wikipedia: FakeWebSearch(try samples(WebSamples.wikipediaPeru)))
        let sources = try await combined.search("capital peru")
        XCTAssertEqual(sources.map(\.title), ["Capital punishment in Peru", "Lima", "Peru"])
    }

    func testTheSamePageFromBothServicesIsKeptOnce() async throws {
        let instant = try InstantAnswerSearch.parse(Data(WebSamples.instantLima.utf8))
        let combined = CombinedWebSearch(
            instant: FakeWebSearch(instant),
            wikipedia: FakeWebSearch(try samples(WebSamples.wikipediaPeru)))
        let sources = try await combined.search("capital peru")
        XCTAssertEqual(sources.map(\.title), ["Lima", "Capital punishment in Peru", "Peru"])
    }

    // MARK: Picking the answer

    func testTheOunceAnswerComesFromTheOuncePage() throws {
        let pick = try XCTUnwrap(WebAnswerPicker.pick(question: "how many grams in an ounce", from: try samples(WebSamples.wikipediaOunce)))
        XCTAssertEqual(pick.passage, "The avoirdupois ounce (exactly 28.349523125 g) is 1\u{2044}16 avoirdupois pound; this is the United States customary and British imperial ounce.")
        XCTAssertEqual(pick.links.map(\.title), ["Ounce", "Troy weight"])
    }

    func testTheCapitalOfPeruNamesLima() throws {
        let pick = try XCTUnwrap(WebAnswerPicker.pick(question: "What is the capital of Peru?", from: try samples(WebSamples.wikipediaPeru)))
        XCTAssertEqual(pick.passage, "Peru has a population of over 32 million, and its capital and largest city is Lima.")
        XCTAssertEqual(pick.links.map(\.title), ["Peru", "Capital punishment in Peru", "Lima"])
        XCTAssertLessThanOrEqual(pick.links.count, WebAnswerPicker.maximumLinks)
    }

    func testPagesThatDoNotMentionWhatWasAskedGiveNoAnswer() throws {
        XCTAssertNil(WebAnswerPicker.pick(question: "how tall is the eiffel tower", from: try samples(WebSamples.wikipediaPeru)))
        XCTAssertNil(WebAnswerPicker.pick(question: "qzxwvplk frobnicate", from: []))
    }

    // MARK: The source check

    private let limaPassage = "Lima is the capital and largest city of Peru. The 2023 census projection indicates that the city of Lima has an estimated population of 10,092,000 inhabitants."

    func testAClaimWhoseNumbersAndNamesAreInTheSourcePasses() {
        XCTAssertEqual(SourceCheck.unsupported("Lima, the capital of Peru, has about 10,092,000 people.", in: limaPassage), [])
        XCTAssertEqual(SourceCheck.unsupported("Lima has 10092000 inhabitants.", in: limaPassage), [])
    }

    func testAMadeUpNumberNameOrDateIsCaught() {
        XCTAssertEqual(SourceCheck.unsupported("Lima has 11 million people.", in: limaPassage), ["11", "million"])
        XCTAssertEqual(SourceCheck.unsupported("Cusco is the capital of Peru.", in: limaPassage), ["Cusco"])
        XCTAssertEqual(SourceCheck.unsupported("Lima became the capital in 1535.", in: limaPassage), ["1535"])
        XCTAssertEqual(SourceCheck.unsupported("It was counted in March 2023.", in: limaPassage), ["March"])
        XCTAssertEqual(SourceCheck.unsupported("Lima has about thirty million people.", in: limaPassage), ["thirty", "million"])
    }

    func testOnlyTheSupportedSentencesOfASummaryAreKept() {
        XCTAssertEqual(
            SourceCheck.supported("Lima is the capital of Peru. It was founded in 1535.", in: limaPassage),
            "Lima is the capital of Peru.")
        XCTAssertNil(SourceCheck.supported("Cusco is the capital. It has 11 million people.", in: limaPassage))
    }

    // MARK: The answer as a whole

    private let longSource = WebSource(
        title: "Ounce",
        url: URL(string: "https://en.wikipedia.org/wiki/Ounce")!,
        text: "The avoirdupois ounce, which is the ounce most commonly meant when people speak of grams and ounces in cooking and trade, is exactly 28.349523125 grams and is one sixteenth of the avoirdupois pound.")

    func testARewordingWithAMadeUpNumberIsDroppedForTheSourceText() async {
        let tool = WebAnswerTool(search: FakeWebSearch([longSource]), summarizer: FakeSummarizer(text: "An ounce is 28.35 grams."))
        let answer = await tool.answer("how many grams in an ounce")
        XCTAssertEqual(answer.text, longSource.text)
        XCTAssertEqual(answer.links.map(\.url), [longSource.url])
    }

    func testACheckedRewordingIsUsed() async {
        let tool = WebAnswerTool(search: FakeWebSearch([longSource]), summarizer: FakeSummarizer(text: "An avoirdupois ounce is exactly 28.349523125 grams."))
        let answer = await tool.answer("how many grams in an ounce")
        XCTAssertEqual(answer.text, "An avoirdupois ounce is exactly 28.349523125 grams.")
    }

    func testNothingRelevantSaysICouldNotFindThat() async throws {
        let empty = await WebAnswerTool(search: FakeWebSearch(), summarizer: FakeSummarizer(text: "Made up.")).answer("what is a qzxwvplk")
        XCTAssertEqual(empty, WebAnswer(text: "I couldn't find that.", links: []))

        let offTopic = WebAnswerTool(search: FakeWebSearch(try samples(WebSamples.wikipediaPeru)), summarizer: NoWebSummary())
        let unrelated = await offTopic.answer("how tall is the eiffel tower")
        XCTAssertEqual(unrelated, WebAnswer(text: "I couldn't find that.", links: []))
    }

    private let matchStory = NewsHeadlineSearch.source(NewsStory(
        headline: "India beat Australia by five wickets in the final match",
        link: URL(string: "https://www.example.com/sport/india-australia-final")!,
        source: "Example Sport", published: nil,
        description: "Chasing 241, India got home with four balls to spare."))

    func testLastNightsResultIsAnsweredFromTheNewsHeadlines() async {
        let encyclopedia = FakeWebSearch([longSource])
        let news = FakeWebSearch([matchStory])
        let tool = WebAnswerTool(search: encyclopedia, recent: news, summarizer: NoWebSummary())
        let answer = await tool.answer("who won the match last night")
        XCTAssertEqual(answer.text, "India beat Australia by five wickets in the final match.")
        XCTAssertEqual(answer.links.map(\.url.absoluteString), ["https://www.example.com/sport/india-australia-final"])
        XCTAssertEqual(news.queries, ["won match"], "Only the question's words, without its time words")
        XCTAssertEqual(encyclopedia.queries, [], "An encyclopedia cannot say who won last night")
    }

    func testARecentQuestionWithNoMatchingStorySaysICouldNotFindThat() async {
        let unrelated = NewsHeadlineSearch.source(NewsStory(
            headline: "Snow closes schools across the region", link: URL(string: "https://www.example.com/snow")!,
            source: "Example News", published: nil))
        let tool = WebAnswerTool(search: FakeWebSearch(), recent: FakeWebSearch([unrelated]), summarizer: NoWebSummary())
        let answer = await tool.answer("who won the match last night")
        XCTAssertEqual(answer, WebAnswer(text: "I couldn't find that.", links: []))
    }

    func testTimelessQuestionsWithEverydayWordsAreSearched() async {
        let search = FakeWebSearch()
        let tool = WebAnswerTool(search: search, recent: FakeWebSearch(), summarizer: NoWebSummary())
        _ = await tool.answer("where do penguins live?")
        _ = await tool.answer("what is a perfect score in bowling?")
        XCTAssertEqual(search.queries, ["penguins live", "perfect score bowling"])
    }

    func testANewsStoryBecomesASourceWithItsHeadlineAndArticle() {
        XCTAssertEqual(matchStory.title, "Example Sport: India beat Australia by five wickets in the final match")
        XCTAssertEqual(matchStory.text, "India beat Australia by five wickets in the final match.\nChasing 241, India got home with four balls to spare.")
    }

    func testNoConnectionSaysSo() async {
        let tool = WebAnswerTool(search: FakeWebSearch(failure: URLError(.notConnectedToInternet)), summarizer: NoWebSummary())
        let answer = await tool.answer("what is the capital of Peru")
        XCTAssertEqual(answer.text, WebAnswer.unreachable)
        XCTAssertEqual(answer.links, [])
    }

    func testOnlyTheAnswerIsSpokenNotTheLinks() throws {
        let pick = try XCTUnwrap(WebAnswerPicker.pick(question: "what is the capital of Peru", from: try samples(WebSamples.wikipediaPeru)))
        let spoken = try XCTUnwrap(SpokenReply.line(for: pick.passage))
        XCTAssertEqual(spoken, pick.passage)
        XCTAssertFalse(spoken.contains("http"))
    }

    // MARK: Routing

    func testPlainFactualQuestionsGoToTheWeb() {
        for question in [
            "what is the capital of Peru", "How many grams in an ounce?", "who won the match last night",
            "Who wrote Pride and Prejudice?", "when is Diwali", "what is the capital of the US",
            "where do penguins live?", "how long do cats live?", "who is Bill Gates",
        ] {
            XCTAssertNotNil(ToolRouter.webQuestion(in: question), question)
        }
    }

    func testSearchTheWebForAlwaysGoesToTheWeb() {
        XCTAssertEqual(ToolRouter.webQuestion(in: "search the web for metformin side effects"), "metformin side effects")
        XCTAssertEqual(ToolRouter.webQuestion(in: "Search the web for reminders app history"), "reminders app history")
        XCTAssertEqual(ToolRouter.webQuestion(in: "google capital of peru"), "capital of peru")
        XCTAssertEqual(ToolRouter.webQuestion(in: "look up Machu Picchu online"), "machu picchu")
        XCTAssertEqual(ToolRouter.webQuestion(in: "can you look up the tallest building on the web?"), "the tallest building")
    }

    func testFridaysOwnAreasKeepTheirPaths() {
        for message in [
            "remind me to call mom at 5pm", "what's due tomorrow", "show today's reminders",
            "when did I last buy oil", "what was the electricity consumption last month", "note: plumber is Ravi",
            "medicines", "how many tablets of metformin are left", "refill it with 30",
            "what's the news", "any headlines?",
            "what about tomorrow?", "and Friday?", "who wrote that?", "delete it", "yes",
            "what time is it", "what's the weather", "how are you",
            "what's on Friday?", "what's on next week?", "what's on Dec 20?", "what's coming up?", "what's pending?",
            "when is the dentist appointment?", "anything at 5pm?", "what is on the 20th of December", "what can you do", "what did I have on Friday?",
        ] {
            XCTAssertNil(ToolRouter.webQuestion(in: message), message)
        }
    }

    func testTheSearchWordsComeOnlyFromTheQuestion() {
        XCTAssertEqual(WebQuery.searchText("What is the capital of Peru?"), "capital peru")
        XCTAssertEqual(WebQuery.searchText("how many grams in an ounce"), "grams ounce")
    }
}

/// The web inside the running conversation: only the question's words are searched for, his notes
/// are never added, and Friday's own commands never reach the search.
@MainActor
final class WebConversationTests: XCTestCase {
    private let notes = MemoryNoteStore()

    private func session(_ search: FakeWebSearch) -> AideSession {
        AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            noteStore: notes,
            webSearch: search
        ))
    }

    func testAWebQuestionIsAnsweredWithLinksAndOnlyItsWordsAreSearched() async throws {
        let search = FakeWebSearch(try samples(WebSamples.wikipediaPeru))
        let aide = session(search)
        _ = await aide.reply(to: "note: paid gas bill 1250 on 3rd")
        _ = await aide.reply(to: "remember that the plumber is Ravi")

        let reply = await aide.reply(to: "What is the capital of Peru?")
        XCTAssertEqual(reply.text, "Peru has a population of over 32 million, and its capital and largest city is Lima.")
        XCTAssertEqual(reply.links.first?.url.absoluteString, "https://en.wikipedia.org/wiki/Peru")
        XCTAssertEqual(search.queries, ["capital peru"])
        for word in ["gas", "1250", "plumber", "ravi"] {
            XCTAssertFalse(search.queries.joined(separator: " ").contains(word), word)
        }
    }

    func testFridaysOwnCommandsNeverReachTheSearch() async {
        let search = FakeWebSearch()
        let aide = session(search)
        _ = await aide.reply(to: "note: paid gas bill 1250 on 3rd")
        _ = await aide.reply(to: "when did I last pay the gas bill")
        _ = await aide.reply(to: "remind me to stretch at 5pm")
        _ = await aide.reply(to: "show today's reminders")
        XCTAssertEqual(search.queries, [])
    }

    func testAQuestionAboutASavedNoteStaysWithTheNotes() async {
        let aide = session(FakeWebSearch())
        XCTAssertTrue(aide.answersWithoutModel("who is the plumber"), "No note yet: a web question")
        _ = await aide.reply(to: "remember that the plumber is Ravi")
        XCTAssertFalse(aide.answersWithoutModel("who is the plumber"), "His note answers it, not the web")
    }

    func testNothingFoundSaysSoWithoutTheModel() async {
        let aide = session(FakeWebSearch())
        XCTAssertTrue(aide.answersWithoutModel("search the web for qzxwvplk"))
        let reply = await aide.reply(to: "search the web for qzxwvplk")
        XCTAssertEqual(reply.text, "I couldn't find that.")
        XCTAssertEqual(reply.links, [])
    }
}
