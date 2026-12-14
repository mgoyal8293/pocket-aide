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
///
/// Before the model is asked, `FastPath` tries the commonest commands in code ("remind me to X
/// at Y", "note: ...", today's reminders, "when did I last ...", "when was that?", "export my
/// notes", and the news commands); only a message it cannot read completely goes to the model, and then with only the
/// tools `ToolRouter` picks for it.
@MainActor
final class AideSession {
    let dependencies: ToolRegistry.Dependencies

    init(dependencies: ToolRegistry.Dependencies = .live()) {
        self.dependencies = dependencies
    }

    private var state: ReminderConversationState { dependencies.reminderState }
    private var notes: NoteConversationState { dependencies.noteState }
    private var news: NewsConversationState { dependencies.newsState }

    /// The reply shown to the owner. When a tool built its reply in code (a reminder listing, or a
    /// delete or move waiting for Yes), that text is shown as it is and the model's own words are
    /// dropped, so nothing it lists can be made up. `confirmation` is set when the reply needs
    /// Yes and Cancel buttons.
    func reply(to text: String) async -> AideReply {
        var startedFresh = state.noteMessage(at: dependencies.now())
        if startedFresh {
            notes.reset()
            news.reset()
        }
        var message = text
        if let rest = FreshStart.request(in: text) {
            state.reset()
            notes.reset()
            news.reset()
            startedFresh = true
            guard !rest.isEmpty else {
                return AideReply(text: FreshStart.reply, confirmation: nil, startedFresh: true)
            }
            message = rest
        }

        dependencies.replyBoard.clear()
        _ = state.takeOffered()
        _ = news.takeTurn()
        notes.beginTurn(message: message)

        let shown: String
        if let fast = await fastReply(to: message) {
            shown = fast
        } else {
            let modelReply = await modelReply(to: message)
            let built = dependencies.replyBoard.take()
            let asides = dependencies.replyBoard.takeAsides()
            shown = built.isEmpty ? modelReply : (asides + built).joined(separator: "\n\n")
        }

        let offered = state.takeOffered()
        let noteTurn = notes.takeTurn()
        var waiting = offered.flatMap { offered in
            state.pending?.id == offered.id ? offered.id : nil
        }
        if waiting == nil, let noteOffer = noteTurn.offered, notes.pending?.id == noteOffer.id {
            waiting = noteOffer.id
        }
        let newsTurn = news.takeTurn()
        state.recordTurn(owner: message, reply: shown)
        let shownAt = dependencies.now()
        return AideReply(
            text: shown,
            confirmation: waiting,
            startedFresh: startedFresh,
            sharedNotes: noteTurn.shown.map { SharedNote($0, locale: dependencies.locale) },
            undoNote: noteTurn.saved?.id,
            news: newsTurn.stories.map { NewsCard($0, now: shownAt) },
            spoken: newsTurn.spoken
        )
    }

    /// Whether `text` can be answered with the model unavailable: a fast-path command.
    func answersWithoutModel(_ text: String) -> Bool {
        if news.awaitingSite != nil, FeedDiscovery.site(from: text) != nil {
            return true
        }
        guard let command = FastPath.parse(text, now: dependencies.now(), calendar: dependencies.calendar) else {
            return false
        }
        if command == .whenWasThat {
            return notes.noteJustShown != nil
        }
        return true
    }

    /// The reply to a fast-path command, built in code; nil when the message is not one, or is
    /// one that needs the model after all ("when was that?" with no note shown).
    func fastReply(to message: String) async -> String? {
        let now = dependencies.now()
        // The website for a source he just named, asked for in the last reply.
        let awaiting = news.awaitingSite
        news.awaitSite(for: nil)
        if let name = awaiting, FeedDiscovery.site(from: message) != nil {
            return await addNewsSource(message, name: name)
        }
        guard let command = FastPath.parse(message, now: now, calendar: dependencies.calendar) else { return nil }
        let book = dependencies.noteBook
        switch command {
        case .news(let topic):
            return await ToolRegistry.newsTool(dependencies).perform(topic: topic, usePicker: true)
        case .newsSources:
            return NewsSourceList.reply(await dependencies.newsDesk.sources())
        case .addNewsSource(let request):
            return await addNewsSource(request, name: nil)
        case .removeNewsSource(let name):
            return NewsReply.removed(await dependencies.newsDesk.remove(name), name: name)
        case .note(let body):
            return SaveNoteTool(book: book, state: notes, board: dependencies.replyBoard).perform(text: body)
        case .lastTime(let subject):
            return FindNotesTool(book: book, state: notes, board: dependencies.replyBoard).perform(subject: subject, period: nil)
        case .whenWasThat:
            // Only straight after a reply that showed a note; otherwise "that" may be a reminder.
            guard let note = notes.noteJustShown else { return nil }
            notes.show([note])
            return NoteReply.whenWasThat(note, book: book)
        case .exportNotes:
            guard let exporter = dependencies.notesExporter else {
                return "Copying notes to Files isn't set up in this build."
            }
            return NotesExporter.reply(exporter.export(now: now, calendar: dependencies.calendar, locale: dependencies.locale))
        case .todaysReminders:
            let tool = ListRemindersTool(
                store: dependencies.reminderStore, calendar: dependencies.calendar, locale: dependencies.locale,
                now: dependencies.now, board: dependencies.replyBoard, state: state)
            return await tool.listing(.today, includeCompleted: false)
        case .remind(let title, let due):
            let tool = CreateReminderTool(
                store: dependencies.reminderStore, calendar: dependencies.calendar, locale: dependencies.locale,
                now: dependencies.now, board: nil, state: state)
            do {
                return CreateReminderTool.ownerText(try await tool.perform(title: title, due: due, notes: nil))
            } catch {
                return "Not created: \(error.localizedDescription)"
            }
        }
    }

    /// "add news from BBC", or a website; a name with no known feed asks for its website, and his
    /// next message, if it is one, is read as the answer.
    private func addNewsSource(_ request: String, name: String?) async -> String {
        let outcome = await dependencies.newsDesk.add(request, name: name)
        if case .needsSite(let unknown) = outcome {
            news.awaitSite(for: unknown)
        }
        return NewsReply.added(outcome)
    }

    /// The owner tapped Undo under a saved note: it is deleted by its id, no model involved.
    func undoNote(_ id: UUID) -> String {
        state.noteTap(at: dependencies.now())
        let text = ToolRegistry.noteChanges(dependencies).undo(id)
        notes.moveOn()
        state.recordTurn(owner: "(tapped Undo)", reply: text)
        return text
    }

    /// The owner tapped Yes: the change is made now, and the reply is built from Reminders.
    func confirm(_ id: UUID) async -> String {
        state.noteTap(at: dependencies.now())
        let text: String
        if let noteText = ToolRegistry.noteChanges(dependencies).confirm(id) {
            text = noteText
        } else {
            text = await ToolRegistry.changes(dependencies).confirm(id)
            notes.moveOn()
        }
        state.recordTurn(owner: "(tapped Yes)", reply: text)
        return text
    }

    /// The owner tapped Cancel: nothing changes.
    func cancel(_ id: UUID) -> String {
        state.noteTap(at: dependencies.now())
        let text = ToolRegistry.noteChanges(dependencies).cancel(id) ?? ToolRegistry.changes(dependencies).cancel(id)
        notes.moveOn()
        state.recordTurn(owner: "(tapped Cancel)", reply: text)
        return text
    }

    /// The owner started a new conversation from the top bar: everything remembered is dropped.
    func startOver() {
        state.reset()
        notes.reset()
        news.reset()
    }

    private func modelReply(to text: String) async -> String {
        let now = dependencies.now()
        let session = freshSession(now: now, message: text)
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
    private func freshSession(now: Date, message: String) -> LanguageModelSession {
        let summary = NoteSummary.adding(
            notes.noteJustShown,
            to: ConversationSummary.text(state, now: now, calendar: dependencies.calendar, locale: dependencies.locale),
            locale: dependencies.locale)
        let instructions = SessionInstructions.text(
            now: now,
            timeZone: dependencies.calendar.timeZone,
            locale: dependencies.locale,
            summary: summary
        )
        return LanguageModelSession(
            tools: ToolRegistry.tools(dependencies, domains: ToolRouter.domains(for: message)),
            instructions: instructions
        )
    }
}
