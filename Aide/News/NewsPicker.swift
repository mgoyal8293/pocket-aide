import Foundation
import FoundationModels

/// Chooses which stories to show and in what order, by their positions in the list it is given.
/// Nil means no choice was made, and the newest are shown in time order.
protocol NewsPicker: Sendable {
    func pick(_ stories: [NewsStory], topic: String?) async -> [Int]?
}

/// No model: the newest stories in time order.
struct TimeOrderPicker: NewsPicker {
    func pick(_ stories: [NewsStory], topic: String?) async -> [Int]? { nil }
}

/// The on-device model picks. It sees numbered headlines and answers with numbers only, so it
/// cannot reword a headline: the cards are built from the feed's own text by position.
struct ModelNewsPicker: NewsPicker {
    /// The model is skipped after this long, and the newest are shown instead.
    static let timeLimit: Duration = .seconds(8)

    @Generable
    struct Choice {
        @Guide(description: "The numbers of the chosen headlines, most important first. Between 5 and 8 numbers. When two headlines report the same event, include only one of them.")
        var numbers: [Int]
    }

    static let instructions = """
        You choose which news headlines to show. You are given numbered headlines, each with its \
        source and age. Choose the 5 to 8 most important and newsworthy, most important first. \
        When two or more headlines report the same event, choose only one of them. Answer only \
        with the numbers.
        """

    /// The prompt: one numbered line per headline, its source and age.
    static func prompt(_ stories: [NewsStory], topic: String?, now: Date) -> String {
        var lines: [String] = []
        if let topic {
            lines.append("The owner asked for news about: \(topic)")
        }
        for (index, story) in stories.enumerated() {
            let age = NewsText.age(of: story.published, now: now).map { ", \($0)" } ?? ""
            lines.append("\(index + 1). \(story.headline) (\(story.source)\(age))")
        }
        return lines.joined(separator: "\n")
    }

    func pick(_ stories: [NewsStory], topic: String?) async -> [Int]? {
        guard case .available = SystemLanguageModel.default.availability else { return nil }
        let prompt = Self.prompt(stories, topic: topic, now: Date())
        return await withTaskGroup(of: [Int]?.self) { group in
            group.addTask {
                do {
                    let session = LanguageModelSession(instructions: Self.instructions)
                    let response = try await session.respond(to: prompt, generating: Choice.self)
                    // Shown numbered from 1; positions count from 0.
                    return response.content.numbers.map { $0 - 1 }
                } catch {
                    return nil
                }
            }
            group.addTask {
                try? await Task.sleep(for: Self.timeLimit)
                return nil
            }
            // Whichever finishes first: the model's choice, or the time limit.
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
