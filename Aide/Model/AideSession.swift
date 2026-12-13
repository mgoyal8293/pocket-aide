import Foundation
import FoundationModels

/// Turns each message into a reply from the on-device model.
///
/// A fresh `LanguageModelSession` is made for every message, so the model's small window never
/// fills with old turns. The thread is carried in code instead: `ReminderConversationState` holds
/// the topic, the reminders last shown, the one last talked about and the last few turns, and
/// `ConversationSummary` writes them into the new session's instructions, so a follow-up ("what
/// about tomorrow?", "move it to 5pm") is understood. Every message is sent with the moment it was
/// sent, so relative dates are worked out from the real current time.
@MainActor
final class AideSession {
    private let dependencies: ToolRegistry.Dependencies

    init(dependencies: ToolRegistry.Dependencies = .live()) {
        self.dependencies = dependencies
    }

    private var state: ReminderConversationState { dependencies.reminderState }
    private var medicineState: MedicineConversationState { dependencies.medicineState }
    private var medicines: MedicineDesk { ToolRegistry.medicines(dependencies) }

    /// The reply shown to the owner. When a tool built its reply in code (a reminder listing, or a
    /// delete or move waiting for Yes), that text is shown as it is and the model's own words are
    /// dropped, so nothing it lists can be made up. `confirmation` is set when the reply needs
    /// Yes and Cancel buttons.
    func reply(to text: String) async -> AideReply {
        var startedFresh = state.noteMessage(at: dependencies.now())
        if startedFresh {
            medicineState.reset()
        }
        var message = text
        if let rest = FreshStart.request(in: text) {
            state.reset()
            medicineState.reset()
            startedFresh = true
            guard !rest.isEmpty else {
                return AideReply(text: FreshStart.reply, confirmation: nil, startedFresh: true)
            }
            message = rest
        }

        // A medicine question's answer, "medicines", or "refill it with 30" is handled in code.
        if let direct = await medicines.direct(message) {
            state.setTopic("medicines")
            state.recordTurn(owner: message, reply: direct.text)
            return AideReply(direct, startedFresh: startedFresh)
        }

        dependencies.replyBoard.clear()
        _ = state.takeOffered()
        _ = medicineState.takeTurn()
        let modelReply = await modelReply(to: message)
        let built = dependencies.replyBoard.take()
        let asides = dependencies.replyBoard.takeAsides()
        let offered = state.takeOffered()
        let medicineTurn = medicineState.takeTurn()
        if medicineTurn != nil {
            state.setTopic("medicines")
        }
        let waiting = offered.flatMap { offered in
            state.pending?.id == offered.id ? offered.id : nil
        } ?? medicineTurn?.confirmation
        let shown = built.isEmpty ? modelReply : (asides + built).joined(separator: "\n\n")
        state.recordTurn(owner: message, reply: shown)
        return AideReply(
            text: shown,
            confirmation: waiting,
            startedFresh: startedFresh,
            actions: built.isEmpty ? [] : medicineTurn?.actions ?? [],
            asksNotificationPermission: medicineTurn?.asksNotificationPermission ?? false
        )
    }

    /// The owner tapped a button under a reply (a medicine, Refill, Change dosage, Update
    /// quantity). The reply is built in code.
    func tap(_ action: ChatAction) async -> AideReply {
        state.noteTap(at: dependencies.now())
        let output = await medicines.tap(action.kind)
        state.setTopic("medicines")
        state.recordTurn(owner: "(tapped \(action.title))", reply: output.text)
        return AideReply(output, startedFresh: false)
    }

    /// The line shown on opening Friday: medicines at their refill lead, or nil.
    func lowStockLine() -> String? {
        medicines.lowStockLine()
    }

    /// On opening: every refill notice is scheduled again from the current stock.
    func rescheduleMedicineNotices() async {
        await medicines.rescheduleAll()
    }

    /// Asks iOS for notifications, after the reply explaining why has been shown.
    func requestNotificationPermission() async {
        await medicines.requestNotificationPermission()
    }

    /// The owner tapped Yes: the change is made now, and the reply is built from Reminders.
    func confirm(_ id: UUID) async -> String {
        state.noteTap(at: dependencies.now())
        let text: String
        if let removed = await medicines.confirmRemoval(id) {
            text = removed
        } else {
            text = await ToolRegistry.changes(dependencies).confirm(id)
        }
        state.recordTurn(owner: "(tapped Yes)", reply: text)
        return text
    }

    /// The owner tapped Cancel: nothing changes.
    func cancel(_ id: UUID) -> String {
        state.noteTap(at: dependencies.now())
        let text = medicines.cancelRemoval(id) ?? ToolRegistry.changes(dependencies).cancel(id)
        state.recordTurn(owner: "(tapped Cancel)", reply: text)
        return text
    }

    /// The owner started a new conversation from the top bar: everything remembered is dropped.
    func startOver() {
        state.reset()
        medicineState.reset()
    }

    private func modelReply(to text: String) async -> String {
        let now = dependencies.now()
        let session = freshSession(now: now)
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
                // The summary always fits its budget, so the turns are what can be let go.
                state.forgetTurns()
                return "That was too long for the on-device model, so I've let go of our earlier messages. Please send it again, a little shorter if you can."
            case .guardrailViolation:
                return "I can't help with that one."
            default:
                return "Something went wrong on the on-device model: \(error.localizedDescription)"
            }
        } catch {
            return "Something went wrong: \(error.localizedDescription)"
        }
    }

    /// A new session for this message, its instructions carrying the summary of the thread.
    private func freshSession(now: Date) -> LanguageModelSession {
        let summary = ConversationSummary.text(
            state, now: now, calendar: dependencies.calendar, locale: dependencies.locale,
            medicines: medicineState)
        let instructions = SessionInstructions.text(
            now: now,
            timeZone: dependencies.calendar.timeZone,
            locale: dependencies.locale,
            summary: summary
        )
        return LanguageModelSession(
            tools: ToolRegistry.tools(dependencies),
            instructions: instructions
        )
    }
}
