import Foundation
import FoundationModels

/// Owns the on-device `LanguageModelSession` and turns each message into a reply.
///
/// The session keeps the conversation, so a follow-up ("make it 7pm instead") has context. The
/// date, time and time zone go into the session's instructions when it is created, and every
/// message is sent with the moment it was sent, so relative dates ("in 2 hours", "tomorrow") are
/// always worked out from the real current time, however long the session has been open.
@MainActor
final class AideSession {
    private let dependencies: ToolRegistry.Dependencies
    private var session: LanguageModelSession?

    init(dependencies: ToolRegistry.Dependencies = .live()) {
        self.dependencies = dependencies
    }

    func reply(to text: String) async -> String {
        let now = dependencies.now()
        let session = currentSession(now: now)
        let prompt = SessionInstructions.prompt(
            text,
            sentAt: now,
            timeZone: dependencies.calendar.timeZone,
            locale: dependencies.locale
        )
        do {
            let response = try await session.respond(to: prompt)
            return response.content
        } catch let error as LanguageModelSession.ToolCallError {
            return "I couldn't finish that: \(error.underlyingError.localizedDescription)"
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize:
                self.session = nil
                return "Our conversation got too long for the on-device model, so I've started a fresh one. Please send that again."
            case .guardrailViolation:
                return "I can't help with that one."
            default:
                return "Something went wrong on the on-device model: \(error.localizedDescription)"
            }
        } catch {
            return "Something went wrong: \(error.localizedDescription)"
        }
    }

    private func currentSession(now: Date) -> LanguageModelSession {
        if let session {
            return session
        }
        let instructions = SessionInstructions.text(
            now: now,
            timeZone: dependencies.calendar.timeZone,
            locale: dependencies.locale
        )
        let fresh = LanguageModelSession(
            tools: ToolRegistry.tools(dependencies),
            instructions: instructions
        )
        session = fresh
        return fresh
    }
}
