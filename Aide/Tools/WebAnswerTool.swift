import Foundation
import FoundationModels

/// Shortens a passage from the web into a one-line answer. Whatever it writes is checked against
/// the passage before it is shown (`SourceCheck`).
protocol WebSummarizing: Sendable {
    func summarize(question: String, passage: String) async -> String?
}

/// No rewording: the passage is shown as it was found.
struct NoWebSummary: WebSummarizing {
    func summarize(question: String, passage: String) async -> String? { nil }
}

/// The on-device model, given only the question and the passage - no tools, no conversation, no
/// notes, reminders or medicines.
struct OnDeviceWebSummarizer: WebSummarizing {
    static let instructions = """
        Answer the question in one short sentence, using only the passage given. Copy every \
        number, name and date exactly as the passage writes it. Do not add anything the passage \
        does not say. If the passage does not answer the question, repeat its most relevant \
        sentence word for word.
        """

    func summarize(question: String, passage: String) async -> String? {
        guard case .available = SystemLanguageModel.default.availability else { return nil }
        let session = LanguageModelSession(instructions: Self.instructions)
        do {
            let response = try await session.respond(to: "Question: \(question)\n\nPassage: \(passage)")
            let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        } catch {
            return nil
        }
    }
}

/// Answers a question the owner's own tools do not cover from the web, in code: only the
/// question's words are searched for, the answer is picked from what came back, and any
/// rewording is checked against it. Nothing found, "I couldn't find that" - never an answer from
/// the model's own memory. A question about the last day or so ("who won the match last night")
/// is searched in the news headlines (`recent`) instead of the encyclopedia.
struct WebAnswerTool {
    let search: any WebSearching
    var recent: any WebSearching = NoWebSearch()
    let summarizer: any WebSummarizing
    /// The search is a network wait; the shortening is a model call. Past its limit the search
    /// says so, and the shortening is skipped and the passage shown as found.
    var limits: WaitLimits = .standard

    /// A passage this short is shown as it is, without asking the model to shorten it.
    static let shortEnough = 160

    func answer(_ question: String) async -> WebAnswer {
        let query = WebQuery.searchText(question)
        guard !query.isEmpty else {
            return WebAnswer(text: WebAnswer.notFound, links: [])
        }
        let service = WebQuery.isAboutRecentEvents(question) ? recent : search
        let sources: [WebSource]
        do {
            sources = try await Wait.run(within: limits.other) { try await service.search(query) }
        } catch {
            return WebAnswer(text: WaitError.isStop(error) ? WebAnswer.tookTooLong : WebAnswer.unreachable, links: [])
        }
        var found = WebAnswerPicker.pick(question: question, from: sources)
        // The headlines had nothing on it: the web search is asked too.
        if found == nil, WebQuery.isAboutRecentEvents(question) {
            let search = self.search
            if let more = try? await Wait.run(within: limits.other, { try await search.search(query) }) {
                found = WebAnswerPicker.pick(question: question, from: more)
            }
        }
        guard let pick = found else {
            return WebAnswer(text: WebAnswer.notFound, links: [])
        }
        var text = pick.passage
        let summarizer = self.summarizer
        let passage = pick.passage
        if text.count > Self.shortEnough,
           // `try?` flattens the summary's own nil into one optional.
           let summary = try? await Wait.run(within: limits.model, { await summarizer.summarize(question: question, passage: passage) }),
           let checked = SourceCheck.supported(summary, in: passage) {
            text = checked
        }
        return WebAnswer(text: text, links: pick.links)
    }
}

/// The news headlines as a search for a recent question: the owner's own sources first, then a
/// Google News search for the question's words when they have too few stories on it - the same
/// keyless feeds "news about X" uses. Each story is a source: its headline and description, and
/// the article it links to.
struct NewsHeadlineSearch: WebSearching {
    let desk: NewsDesk

    func search(_ query: String) async throws -> [WebSource] {
        let result = await desk.headlines(topic: query, usePicker: false)
        if result.stories.isEmpty, !result.failures.isEmpty {
            throw WebSearchError.badResponse
        }
        return result.stories.map(Self.source)
    }

    static func source(_ story: NewsStory) -> WebSource {
        let headline = story.headline.trimmingCharacters(in: .whitespacesAndNewlines)
        let ended = ".!?".contains(headline.last ?? ".") ? headline : headline + "."
        let text = story.description.isEmpty ? ended : ended + "\n" + story.description
        return WebSource(title: "\(story.source): \(headline)", url: story.link, text: text)
    }
}
