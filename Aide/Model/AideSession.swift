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

    /// The reply shown to the owner. When a tool built its reply in code (a reminder listing, or a
    /// delete or move waiting for Yes), that text is shown as it is and the model's own words are
    /// dropped, so nothing it lists can be made up. `confirmation` is set when the reply needs
    /// Yes and Cancel buttons.
    func reply(to text: String) async -> AideReply {
        dependencies.replyBoard.clear()
        _ = dependencies.reminderState.takeOffered()
        let modelReply = await modelReply(to: text)
        let built = dependencies.replyBoard.take()
        let asides = dependencies.replyBoard.takeAsides()
        let offered = dependencies.reminderState.takeOffered()
        let waiting = offered.flatMap { offered in
            dependencies.reminderState.pending?.id == offered.id ? offered.id : nil
        }
        return AideReply(
            text: built.isEmpty ? modelReply : (asides + built).joined(separator: "\n\n"),
            confirmation: waiting
        )
    }

    /// The owner tapped Yes: the change is made now, and the reply is built from Reminders.
    func confirm(_ id: UUID) async -> String {
        await ToolRegistry.changes(dependencies).confirm(id)
    }

    /// The owner tapped Cancel: nothing changes.
    func cancel(_ id: UUID) -> String {
        ToolRegistry.changes(dependencies).cancel(id)
    }

    private func modelReply(to text: String) async -> String {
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
