import Foundation
import FoundationModels

/// The stand-in for the on-device model in the conversation scenarios. It does only what the
/// scenario says a small model plausibly does with the message - the tools it calls, with the
/// arguments as it would fill them in, and the words it says - and never more: a tool the router
/// did not give this message cannot be called, and a message with no script gets "Sure.", the
/// answer of a model that did not understand. So a scenario passes only when Friday's own code
/// makes the right thing happen around a model that is no kinder than the real one.
enum ScriptedModel {
    /// What a small model says when it has nothing better.
    static let blankReply = "Sure."

    static func call(_ script: ScriptedTurn?) -> ModelCall {
        ModelCall { _, tools, _ in
            guard let script else { return blankReply }
            for call in script.calls ?? [] {
                // Only the tools this message's session was given.
                guard let tool = tools.first(where: { $0.name == call.tool }) else { continue }
                _ = try await invoke(tool, json: call.args.json)
            }
            return script.reply ?? blankReply
        }
    }

    /// Calls a tool the way the framework does: its arguments made from generated content.
    private static func invoke<T: Tool>(_ tool: T, json: String) async throws -> String {
        let arguments = try T.Arguments(GeneratedContent(json: json))
        let output = try await tool.call(arguments: arguments)
        return String(describing: output)
    }
}
