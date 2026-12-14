import Foundation
import FoundationModels

/// Today's news, or news about a topic, for a request worded so the quick commands did not catch
/// it. The stories are shown as cards built from the feeds; the model is told only the count.
struct NewsTool: Tool {
    let name = "getNews"
    let description = "Gets the latest news headlines from the owner's news sources, optionally only about one topic, such as cricket or the election."

    @Generable
    struct Arguments {
        @Guide(description: "The topic the owner asked about, in their words, for example: cricket. Leave empty for the top stories.")
        var topic: String?
    }

    let desk: NewsDesk
    let state: NewsConversationState
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        ToolReplyText.shown(await perform(topic: arguments.topic, usePicker: false))
    }

    /// The tool's work, apart from the model's argument type. Inside the model's own turn the
    /// model is busy, so the stories are the newest in time order (`usePicker` false).
    func perform(topic: String?, usePicker: Bool) async -> String {
        let cleaned = topic?.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = (cleaned?.isEmpty ?? true) ? nil : cleaned
        let result = await desk.headlines(topic: wanted, usePicker: usePicker)
        let text = NewsReply.text(result, topic: wanted)
        state.show(result.stories, spoken: NewsReply.spoken(result, shownText: text))
        board.post(text)
        return text
    }
}
