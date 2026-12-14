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
/// the model's own memory.
struct WebAnswerTool {
    let search: any WebSearching
    let summarizer: any WebSummarizing

    /// A passage this short is shown as it is, without asking the model to shorten it.
    static let shortEnough = 160

    func answer(_ question: String) async -> WebAnswer {
        let query = WebQuery.searchText(question)
        guard !query.isEmpty, !WebQuery.isAboutRecentEvents(question) else {
            return WebAnswer(text: WebAnswer.notFound, links: [])
        }
        let sources: [WebSource]
        do {
            sources = try await search.search(query)
        } catch {
            return WebAnswer(text: WebAnswer.unreachable, links: [])
        }
        guard let pick = WebAnswerPicker.pick(question: question, from: sources) else {
            return WebAnswer(text: WebAnswer.notFound, links: [])
        }
        var text = pick.passage
        if text.count > Self.shortEnough,
           let summary = await summarizer.summarize(question: question, passage: pick.passage),
           let checked = SourceCheck.supported(summary, in: pick.passage) {
            text = checked
        }
        return WebAnswer(text: text, links: pick.links)
    }
}
