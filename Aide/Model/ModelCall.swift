import Foundation
import FoundationModels

/// One call to the on-device model: a fresh session with these instructions and tools, answering
/// one prompt. Kept apart so tests can stand in a model that answers, fails or never answers.
struct ModelCall: Sendable {
    let respond: @Sendable (_ instructions: String, _ tools: [any Tool], _ prompt: String) async throws -> String

    static let live = ModelCall { instructions, tools, prompt in
        let session = LanguageModelSession(tools: tools, instructions: instructions)
        return try await session.respond(to: prompt).content
    }
}
