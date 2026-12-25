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
///
/// When Settings has a Cloudflare account and token, a message none of the rules clearly
/// understood is first understood by a free online model (`OnlineBrain`) from its masked words
/// only, and carried out by Friday's own desks and tools; when that is slow, down or out of
/// allowance, the on-device model answers as before.
@MainActor
final class AideSession {
    let dependencies: ToolRegistry.Dependencies

    init(dependencies: ToolRegistry.Dependencies = .live()) {
        self.dependencies = dependencies
    }

    private var state: ReminderConversationState { dependencies.reminderState }
    private var medicineState: MedicineConversationState { dependencies.medicineState }
    private var medicines: MedicineDesk { ToolRegistry.medicines(dependencies) }
    private var notes: NoteConversationState { dependencies.noteState }
    private var news: NewsConversationState { dependencies.newsState }
    private var contactState: ContactConversationState { dependencies.contactState }
    private var contacts: ContactDesk { dependencies.contacts }
    private var messageState: MessageConversationState { dependencies.messageState }
    private var messages: MessageDesk { dependencies.messages }
    private var photoState: PhotoConversationState { dependencies.photoState }
    private var photos: PhotoDesk { dependencies.photos }
    private var pictureNotes: PictureNoteDesk { dependencies.pictureNotes }
    private var mail: MailDesk { dependencies.mail }
    private var mailState: MailConversationState { dependencies.mailState }
    private var documents: DocumentDesk { dependencies.documents }

    /// Keeps one exchange for the conversation's memory, with any ID, card or account number in
    /// it masked, so no such number can reach the model's instructions in a later turn.
    private func record(owner: String, reply: String, aboutReminders: Bool = false) {
        let turn = ConversationTurn(owner: SensitiveText.redacted(owner), reply: SensitiveText.redacted(reply))
        state.recordTurn(owner: turn.owner, reply: turn.reply)
        recentTurns.append((turn, aboutReminders))
        if recentTurns.count > 2 {
            recentTurns.removeFirst(recentTurns.count - 2)
        }
    }

    /// The last two exchanges, each marked when it was a reminder reply built in code - the only
    /// kind that may go online with a follow-up. A mail summary, a note, a web answer or a document
    /// line is never marked, so it never leaves the phone.
    private var recentTurns: [(turn: ConversationTurn, aboutReminders: Bool)] = []

    /// Nothing is waiting for an answer, so a message naming a document is a question about one
    /// ("Bank details" answering "Which album?" stays an album name).
    private var nothingAsked: Bool {
        photoState.prompt == nil && contactState.prompt == nil && medicineState.prompt == nil
            && messageState.prompt == nil && notes.dateQuestion == nil && news.awaitingSite == nil
    }

    /// What Friday says to a message holding an ID, card or account number that no part of it
    /// handles in code: it is never passed to the model.
    static let keptFromModel = "That has an ID, card or account number in it, so I don't pass it to the on-device model. To keep it, add it in Documents (scan, pick a file or paste) - its numbers are locked behind Face ID there."

    /// The reply shown to the owner. When a tool built its reply in code (a reminder listing, or a
    /// delete or move waiting for Yes), that text is shown as it is and the model's own words are
    /// dropped, so nothing it lists can be made up. `confirmation` is set when the reply needs
    /// Yes and Cancel buttons.
    func reply(to text: String) async -> AideReply {
        // "yes", "haan, delete karo", "no leave it", "cancel" while a card is on screen answer it,
        // exactly as its buttons would.
        if let card = openCard, YesWords.isYes(text) || YesWords.isNo(text) {
            let yes = YesWords.isYes(text)
            _ = state.takeSpoken()
            var answered = await answer(card, yes: yes)
            answered.answeredCard = card
            answered.answeredYes = yes
            state.setOwnerMessage(text)
            return answered
        }
        // "undo" straight after a mail cleanup: the mail it moved goes back.
        if ["undo", "undo it", "undo that", "undo this"].contains(YesWords.normalized(text)), case .mail(let token)? = lastUndo {
            lastUndo = nil
            state.setOwnerMessage(text)
            return await undoMailCleanup(token)
        }
        // "undo" typed after photos were saved: the same as the Undo button under them.
        if ["undo", "undo it", "undo that", "undo this"].contains(YesWords.normalized(text)), let last = lastUndo,
           dependencies.reminderState.lastMove == nil {
            lastUndo = nil
            state.setOwnerMessage(text)
            switch last {
            case .photos(let token): return AideReply(text: await undoPhotos(token), startedFresh: false)
            case .contact(let token): return AideReply(text: undoContact(token), startedFresh: false)
            case .note(let id):
                if noteHasReminder(id) { return AideReply(text: await undoPictureNote(id), startedFresh: false) }
                return AideReply(text: undoNote(id), startedFresh: false)
            case .mail(let token):
                return await undoMailCleanup(token)
            }
        }
        let reply = await replyToMessage(text)
        remember(reply)
        return reply
    }

    /// The newest Undo button on screen, for a typed "undo".
    private enum UndoButton {
        case photos(UUID)
        case note(UUID)
        case contact(UUID)
        case mail(UUID)
    }

    /// Undo for the last mail cleanup: the mail it moved comes back, by the ids it touched.
    func undoMailCleanup(_ token: UUID) async -> AideReply {
        state.noteTap(at: dependencies.now())
        let output = await mail.undoCleanup(token)
        notes.moveOn()
        record(owner: "(undo the mail cleanup)", reply: output.text)
        return AideReply(output, startedFresh: false)
    }

    private var lastUndo: UndoButton?

    /// What a reply leaves on screen that a later message can answer: its card and its Undo. A
    /// typed "undo" means only the reply just before, so any reply without an Undo clears it.
    private func remember(_ reply: AideReply) {
        if let card = reply.confirmation {
            openCard = card
        }
        lastUndo = nil
        if let token = reply.undoPhotos {
            lastUndo = .photos(token)
        } else if let id = reply.undoNote {
            lastUndo = .note(id)
        } else if let token = reply.undoContact {
            lastUndo = .contact(token)
        } else if let token = reply.undoMail {
            lastUndo = .mail(token)
        }
    }

    /// A reminder or another thing that can be changed was shown after the reminder "it" means.
    private var otherItemSinceFocus = false

    /// The last web answer, for "save that in notes".
    private var lastWebAnswer: (text: String, link: WebLink?)?

    /// The newest card with Yes and Cancel still waiting on screen.
    private var openCard: UUID?

    /// The reminder requests answered in code.
    private var reminderDesk: ReminderDesk {
        ReminderDesk(store: dependencies.reminderStore, state: state, calendar: dependencies.calendar,
                     locale: dependencies.locale, now: dependencies.now)
    }

    /// A reminder reply built in code: the other areas move on, and it is recorded as a turn.
    private func reminderReply(_ output: ReminderFollowUpOutput, to message: String, startedFresh: Bool,
                               aboutReminders: Bool = true) -> AideReply {
        notes.moveOn()
        medicineState.setPrompt(nil)
        contactState.setPrompt(nil)
        messageState.setPrompt(nil)
        photoState.moveOn()
        mailState.moveOn()
        state.setTopic("reminders")
        otherItemSinceFocus = false
        lastWebAnswer = nil
        news.moveOn()
        // A note saved with a reminder ("note down X and remind me ...") is not only about reminders.
        record(owner: message, reply: output.text, aboutReminders: aboutReminders && FastPath.noteBody(message) == nil)
        return AideReply(text: output.text, confirmation: output.confirmation, startedFresh: startedFresh,
                         spoken: output.spoken, messageChoices: output.choices)
    }

    /// A short reply built in code that changes nothing.
    private func plainReply(_ text: String, to message: String, startedFresh: Bool, links: [WebLink] = [],
                            sharedNotes: [SharedNote] = []) -> AideReply {
        record(owner: message, reply: text)
        return AideReply(text: text, startedFresh: startedFresh, sharedNotes: sharedNotes, links: links)
    }

    /// Answers in code that need no model: "ok", a pocket press, office mail, "what can you do",
    /// "open the second one" after news, adding to the note just shown, "save that in notes" after
    /// a web answer. Nil for anything else.
    private func quickReply(_ message: String, startedFresh: Bool) async -> AideReply? {
        if messageState.prompt == nil, contactState.prompt == nil, medicineState.prompt == nil,
           let ack = QuickReplies.acknowledgement(message) {
            return plainReply(ack, to: message, startedFresh: startedFresh)
        }
        if state.draft == nil, photoState.prompt == nil, QuickReplies.isGibberish(message) {
            return plainReply(QuickReplies.didNotGetThat, to: message, startedFresh: startedFresh)
        }
        if let line = QuickReplies.outOfReach(message) ?? QuickReplies.capabilities(message) {
            return plainReply(line, to: message, startedFresh: startedFresh)
        }
        // "show my notes": every note, newest first.
        if YesWords.normalized(message).range(of: "^(?:please )?(?:show|list|see|view|open|read)(?: me)?(?: all)?(?: of)? (?:my |the )?notes$|^(?:my |all )?notes$|^what notes do i have$", options: .regularExpression) != nil {
            let all = ((try? dependencies.noteStore.all()) ?? []).sorted(by: NoteBook.newestFirst)
            guard !all.isEmpty else {
                return plainReply("You have no notes yet. Say \"note:\" and what to keep.", to: message, startedFresh: startedFresh)
            }
            let shown = Array(all.prefix(NoteBook.maximumListed))
            var lines = ["\(all.count) note\(all.count == 1 ? "" : "s"), newest first:"]
            lines += shown.enumerated().map { index, note in "\(index + 1). \(note.text)" }
            if all.count > shown.count {
                lines.append("And \(all.count - shown.count) more - ask for one by what it says.")
            }
            notes.beginTurn(message: message)
            notes.show(shown)
            let turn = notes.takeTurn()
            otherItemSinceFocus = true
            let text = lines.joined(separator: "\n")
            record(owner: message, reply: text)
            return AideReply(text: text, startedFresh: startedFresh, sharedNotes: turn.shown.map { SharedNote($0, locale: dependencies.locale) })
        }
        // "save this in bills" with no picture given: which picture is asked, never guessed.
        if photoState.prompt == nil, notes.noteJustShown == nil, lastWebAnswer == nil,
           YesWords.normalized(message).range(of: "^(?:please )?(?:save|put|add) (?:this|it|that)(?: photo| picture| pic| image| screenshot)? (?:in|to|into) (?:my |the )?[a-z]+(?: album)?$", options: .regularExpression) != nil,
           ReminderRequestReader.words(message).keys.allSatisfy({ WhenReader.weekdayNames[$0] == nil && !["tomorrow", "today", "tonight"].contains($0) }) {
            return plainReply("Which picture? Paste it or pick it with the photo button, then tell me the album.", to: message, startedFresh: startedFresh)
        }
        // "open the second one", "tell me more about the 2nd" after headlines.
        let stories = news.lastShown
        if !stories.isEmpty, let position = Self.storyPosition(message), position <= stories.count {
            let story = stories[position - 1]
            var text = "\(position). \(story.headline)"
            if !story.description.isEmpty, story.description != story.headline {
                text += "\n\(story.description)"
            }
            text += "\n\(story.source.isEmpty ? "" : "From \(story.source). ")Open the link for the full story."
            return plainReply(text, to: message, startedFresh: startedFresh,
                              links: [WebLink(title: story.source.isEmpty ? story.headline : story.source, url: story.link)])
        }
        // "save that in notes" straight after a web answer: the answer and where it came from.
        if let web = lastWebAnswer, YesWords.normalized(message).range(of: "^(please )?(save|note|keep|add) (that|this|it)( down)?( in| to| into| as)?( my)?( a)? ?(notes?)?$", options: .regularExpression) != nil {
            lastWebAnswer = nil
            var body = web.text
            if let link = web.link { body += " (source: \(link.url.absoluteString))" }
            notes.beginTurn(message: body)
            let saved = SaveNoteTool(book: dependencies.noteBook, state: notes, board: ToolReplyBoard()).perform(text: body)
            let turn = notes.takeTurn()
            record(owner: message, reply: saved)
            return AideReply(text: saved, startedFresh: startedFresh,
                             sharedNotes: turn.shown.map { SharedNote($0, locale: dependencies.locale) }, undoNote: turn.saved?.id)
        }
        // Adding to, or sharing, the note just shown or saved.
        if let note = notes.noteJustShown {
            if let line = await addToNote(note, message: message) {
                return line
            }
            if YesWords.normalized(message).range(of: "(send|share|copy|export|save|move) (this|that|it|the)( note)? (to|in|into) apple notes", options: .regularExpression) != nil {
                notes.beginTurn(message: message)
                notes.show([note])
                let turn = notes.takeTurn()
                let line = "Tap Share on the note below and choose Notes - you finish it there, so I can't see whether it was saved."
                record(owner: message, reply: line)
                return AideReply(text: line, startedFresh: startedFresh, sharedNotes: turn.shown.map { SharedNote($0, locale: dependencies.locale) })
            }
        }
        return nil
    }

    /// "show reminders and delete the gym one": the listing, then the delete card for the one named.
    private func listAndChange(_ message: String) async -> ReminderFollowUpOutput? {
        guard let split = message.range(of: " and ", options: .caseInsensitive) else { return nil }
        let first = String(message[..<split.lowerBound])
        let second = String(message[split.upperBound...])
        let desk = reminderDesk
        guard let ask = desk.listAsk(first),
              let match = second.range(of: "^(?:please )?(?:delete|remove) (?:the )?(.+?)(?: one| reminder)?[.!]?$", options: [.regularExpression, .caseInsensitive])
        else { return nil }
        let named = String(second[match])
            .replacingOccurrences(of: "^(?:please )?(?:delete|remove) (?:the )?", with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "(?: one| reminder)?[.!]?$", with: "", options: [.regularExpression, .caseInsensitive])
        let listing = await desk.list(ask)
        let finder = ReminderFinder(store: dependencies.reminderStore, state: state, calendar: dependencies.calendar, now: dependencies.now)
        guard case .found(let item) = await finder.find(title: named, time: nil) else {
            return ReminderFollowUpOutput(text: listing.text + "\n\n" + ReminderChangeReply.noMatch(title: named, time: nil), spoken: listing.spoken)
        }
        guard var card = reminderFollowUps.offer(.delete, for: item) else { return listing }
        card.text = listing.text + "\n\n" + card.text
        return card
    }

    /// "tell neha I'll be late and remind me at 8 to call her": the message opened and the
    /// reminder made, in one reply.
    private func messageAndReminder(_ message: String, startedFresh: Bool) async -> AideReply? {
        guard let split = message.range(of: " and remind me ", options: .caseInsensitive) else { return nil }
        let first = String(message[..<split.lowerBound])
        let second = "remind me " + message[split.upperBound...]
        guard messages.answersInCode(first), let made = await reminderDesk.request(second),
              let sent = await messages.direct(first)
        else { return nil }
        otherItemSinceFocus = false
        state.setTopic("reminders")
        let text = sent.text + "\n\n" + made.text
        record(owner: message, reply: text)
        var reply = AideReply(sent, startedFresh: startedFresh)
        reply.text = text
        reply.spoken = (sent.spoken ?? sent.text) + " " + made.spoken
        return reply
    }

    /// "news, weather, and my reminders today": each part answered in order, in one reply.
    private func severalAsks(_ message: String, startedFresh: Bool) async -> AideReply? {
        let parts = message.replacingOccurrences(of: " and ", with: ",", options: .caseInsensitive)
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        enum Part { case news(String?), reminders(ReminderDesk.ListAsk), weather }
        var asked: [Part] = []
        for part in parts {
            if ["weather", "the weather", "weather today"].contains(part.lowercased()) {
                asked.append(.weather)
            } else if case .news(let topic)? = FastPath.news(part) {
                asked.append(.news(topic))
            } else if let ask = reminderDesk.listAsk(part) {
                asked.append(.reminders(ask))
            } else {
                return nil
            }
        }
        var lines: [String] = []
        var stories: [NewsStory] = []
        for part in asked {
            switch part {
            case .news(let topic):
                lines.append(await ToolRegistry.newsTool(dependencies).perform(topic: topic, usePicker: true))
                stories += news.takeTurn().stories
            case .reminders(let ask):
                lines.append(await reminderDesk.list(ask).text)
            case .weather:
                lines.append("Weather: I can't check the weather yet.")
            }
        }
        let text = lines.joined(separator: "\n\n")
        record(owner: message, reply: text)
        let shownAt = dependencies.now()
        return AideReply(text: text, startedFresh: startedFresh, news: stories.map { NewsCard($0, now: shownAt) })
    }

    /// "open the second one", "tell me more about the 2nd", "read the first": its position.
    static func storyPosition(_ message: String) -> Int? {
        let lower = YesWords.normalized(message)
        guard let match = lower.range(of: "^(open|read|show|tell me more about|more about|more on|details of|what about) (the )?(\\w+)( one| story| headline| news| link)?$", options: .regularExpression) else { return nil }
        let words = String(lower[match]).split(separator: " ").map(String.init)
        for word in words.reversed() {
            if let position = ReminderMatcher.ordinal(word, count: 99), word != "last" { return position }
        }
        return nil
    }

    /// "add eggs and bread", "add 'neighbour's name is Rakesh' to that note": added to the note
    /// just shown, which is shown again.
    private func addToNote(_ note: Note, message: String) async -> AideReply? {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.range(of: "^(?:please |also |and )?(?:add|append|put|include)\\s+(.+?)(?:\\s+(?:to|in|into|on)\\s+(?:that|this|the|it|my)?\\s*(?:note|list|it)?)?[.!]?$", options: [.regularExpression, .caseInsensitive]) else { return nil }
        var added = String(trimmed[match]).replacingOccurrences(of: "^(?:please |also |and )?(?:add|append|put|include)\\s+", with: "", options: [.regularExpression, .caseInsensitive])
        added = added.replacingOccurrences(of: "\\s+(?:to|in|into|on)\\s+(?:that|this|the|it|my)?\\s*(?:note|list|it)?[.!]?$", with: "", options: [.regularExpression, .caseInsensitive])
        added = added.trimmingCharacters(in: CharacterSet(charactersIn: " '\"\u{2018}\u{2019}\u{201C}\u{201D}"))
        guard !added.isEmpty, !ToolRouter.namesOtherArea(added) else { return nil }
        let items = added.components(separatedBy: CharacterSet(charactersIn: ",")).flatMap { $0.components(separatedBy: " and ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let isList = note.text.contains(":") || note.text.contains(",")
        let text = isList ? note.text + ", " + items.joined(separator: ", ") : note.text + "\n" + added
        let updated = Note(id: note.id, text: text, savedAt: note.savedAt, savedDay: note.savedDay, about: note.about, picture: note.picture)
        guard (try? dependencies.noteStore.update(updated)) == true else { return nil }
        notes.beginTurn(message: message)
        notes.show([updated])
        let turn = notes.takeTurn()
        let line = "Added to your note. It now reads:\n\(text)"
        record(owner: message, reply: line)
        otherItemSinceFocus = true
        return AideReply(text: line, startedFresh: false, sharedNotes: turn.shown.map { SharedNote($0, locale: dependencies.locale) })
    }

    private func replyToMessage(_ text: String) async -> AideReply {
        var startedFresh = state.noteMessage(at: dependencies.now())
        if startedFresh {
            // A new conversation: nothing on screen before it can be answered by a word.
            openCard = nil
            lastUndo = nil
            recentTurns = []
        }
        if startedFresh {
            mailState.reset()
            medicineState.reset()
            notes.reset()
            news.reset()
            contactState.reset()
            messageState.reset()
            photoState.reset()
        }
        var message = text
        if let rest = FreshStart.request(in: text) {
            state.reset()
            recentTurns = []
            medicineState.reset()
            notes.reset()
            news.reset()
            contactState.reset()
            messageState.reset()
            photoState.reset()
            startedFresh = true
            guard !rest.isEmpty else {
                return AideReply(text: FreshStart.reply, confirmation: nil, startedFresh: true)
            }
            message = rest
        }

        // "Search the web for X" always goes to the web.
        if let words = ToolRouter.explicitWebRequest(message), !SensitiveText.containsSensitive(message) {
            return await webReply(to: message, question: words, startedFresh: startedFresh)
        }

        // Lines read aloud are this turn's only.
        _ = state.takeSpoken()
        state.setOwnerMessage(message)

        // "note my PAN is ...": an ID number is never kept in a plain note or said back.
        if let body = FastPath.noteBody(message), QuickReplies.holdsIDNumber(body) {
            return plainReply(QuickReplies.protectedOnly, to: "(a note with an ID number)", startedFresh: startedFresh)
        }
        // "save my sbi card pin 4321": a PIN is never kept anywhere, and never said back.
        if CardPIN.mentioned(message) {
            notes.moveOn()
            photoState.moveOn()
            return plainReply(CardPIN.reply, to: "(a card PIN, not kept)", startedFresh: startedFresh)
        }
        if let quick = await quickReply(message, startedFresh: startedFresh) {
            return quick
        }
        // A request the rules only half understand - it names two of Friday's areas, like "any
        // credit card bill unpaid in my emails?" (mail, and a card Documents would answer) - goes
        // to the online model first, so no rule takes it the wrong way. When the online model is
        // not set up, slow, down or out of allowance, the rules answer it as before.
        var triedOnline = false
        if nothingAsked, state.draft == nil, reminderFollowUpRequest(message) == nil,
           OnlineGate.halfUnderstood(message), dependencies.online?.isConfigured == true,
           // A reminder the reminder reader reads completely is clearly understood, whatever else it names.
           ReminderRequestReader(now: dependencies.now(), calendar: dependencies.calendar, locale: dependencies.locale,
                                 focus: state.focus).read(message) == nil {
            triedOnline = true
            if let online = await onlineReply(message, startedFresh: startedFresh) {
                return online
            }
        }
        // "which card is due tomorrow": a question about bills, so with a mail account signed in
        // the bills read from mail answer it (below). Without one, the due days saved on the
        // cards answer it, saying mail could not be read - before it can be read as a question
        // about reminders.
        let asksAboutBills = nothingAsked && MailWords.request(message) == .bills
        var mailAnswersBills = false
        if asksAboutBills, photoState.prompt == nil, messageState.prompt == nil, contactState.prompt == nil,
           medicineState.prompt == nil {
            mailAnswersBills = await mail.canReadMail()
        }
        if nothingAsked, !mailAnswersBills, let found = documents.cardsDue(message) {
            var due = found
            if asksAboutBills {
                due.text = Self.billsWithoutMail + "\n" + due.text
                due.spoken = Self.billsWithoutMail + " " + due.spoken
            }
            notes.moveOn()
            photoState.moveOn()
            state.setTopic("documents")
            dependencies.documentState.setLastPerson(due.person)
            record(owner: message, reply: due.spoken)
            return AideReply(due, startedFresh: startedFresh)
        }
        // "remind me 1 month before my passport expires": the date comes from the saved expiry,
        // never from a guess.
        if nothingAsked, let plan = documents.expiryReminder(message, lastPerson: dependencies.documentState.lastPerson) {
            return await expiryReminderReply(plan, to: message, startedFresh: startedFresh)
        }

        let desk = reminderDesk
        // A reminder being put together: "Each month", "30th", "afternoon" answer its question.
        if state.draft != nil, let answered = await desk.answerDraft(message) {
            return reminderReply(answered, to: message, startedFresh: startedFresh)
        }
        // "What did I miss?", "mails from HDFC this week", "show the Uber receipt", "email Rahul
        // ...": Gmail, read and answered in code; an email is sent only after Yes.
        if photoState.prompt == nil, messageState.prompt == nil, contactState.prompt == nil,
           medicineState.prompt == nil, let direct = await mail.direct(message) {
            notes.moveOn()
            photoState.moveOn()
            news.moveOn()
            otherItemSinceFocus = true
            lastWebAnswer = nil
            state.setTopic("mail")
            record(owner: message, reply: direct.recorded ?? direct.text)
            return AideReply(direct, startedFresh: startedFresh)
        }
        // "done" for the reminder just talked about or just due: completed on Yes.
        if let done = await desk.done(message) {
            return reminderReply(done, to: message, startedFresh: startedFresh)
        }
        // "afternoon", "no make it 4:30", "wait 6 not 7" straight after a reminder was made or put
        // on a card: a new card for that one, never a second reminder.
        if photoState.prompt == nil, let corrected = desk.correction(message) {
            return reminderReply(corrected, to: message, startedFresh: startedFresh)
        }
        // "saturday one" after "Which one do you mean?".
        if let picked = desk.pick(message) {
            return reminderReply(picked, to: message, startedFresh: startedFresh)
        }
        // "later, 30 min", "prepone dentist by 1 hour", "rename it to call HDFC", "delete all
        // reminders": cards built in code.
        if let changed = await desk.snooze(message) {
            return reminderReply(changed, to: message, startedFresh: startedFresh)
        }
        if let changed = await desk.shift(message) {
            return reminderReply(changed, to: message, startedFresh: startedFresh)
        }
        if let changed = desk.rename(message) {
            return reminderReply(changed, to: message, startedFresh: startedFresh)
        }
        if let changed = await desk.changeRepeat(message) {
            return reminderReply(changed, to: message, startedFresh: startedFresh)
        }
        if let changed = await desk.deleteSeveral(message) {
            return reminderReply(changed, to: message, startedFresh: startedFresh)
        }
        if let changed = await desk.undo(message) {
            return reminderReply(changed, to: message, startedFresh: startedFresh)
        }
        if let changed = desk.lastAdded(message) {
            return reminderReply(changed, to: message, startedFresh: startedFresh)
        }
        if let old = await desk.oldReminders(message) {
            return reminderReply(old, to: message, startedFresh: startedFresh)
        }
        if state.topic == "reminders", let again = await desk.sameAgain(message) {
            return reminderReply(again, to: message, startedFresh: startedFresh)
        }
        if let several = await severalAsks(message, startedFresh: startedFresh) {
            return several
        }
        // "show reminders and delete the gym one": the list, then the card.
        if let both = await listAndChange(message) {
            return reminderReply(both, to: message, startedFresh: startedFresh)
        }
        // "tell neha I'll be late and remind me at 8 to call her": the message and the reminder.
        if let both = await messageAndReminder(message, startedFresh: startedFresh) {
            return both
        }

        // "Can you delete this?", "want to delete it?", "move it to 5pm" right after reminders
        // were shown: "this" is resolved in code and the Yes and Cancel card comes at once.
        if let followUp = reminderFollowUp(message) {
            notes.moveOn()
            medicineState.setPrompt(nil)
            contactState.setPrompt(nil)
            messageState.setPrompt(nil)
            photoState.moveOn()
            state.setTopic("reminders")
            record(owner: message, reply: followUp.text)
            return AideReply(text: followUp.text, confirmation: followUp.confirmation, startedFresh: startedFresh,
                             spoken: followUp.spoken, messageChoices: followUp.choices)
        }

        // "note down X and remind me to Y sunday 5pm": the note and the reminder, both.
        if let both = await noteAndReminder(message) {
            return reminderReply(both, to: message, startedFresh: startedFresh)
        }
        // "Show reminders", "Today's reminders, show me", "do I have reminder for rent?": listed
        // in code from Reminders.
        if photoState.prompt == nil, news.awaitingSite == nil, let ask = desk.listAsk(message) {
            return reminderReply(await desk.list(ask), to: message, startedFresh: startedFresh)
        }
        // "remind me ...", "add a reminder ...", "tmrw 7am gym": read and made in code, with the
        // one missing part asked for when something is missing.
        if photoState.prompt == nil, news.awaitingSite == nil, FastPath.noteBody(message) == nil,
           FastPath.news(message) == nil,
           let made = await desk.request(message, bare: messageState.prompt == nil && contactState.prompt == nil && medicineState.prompt == nil) {
            return reminderReply(made, to: message, startedFresh: startedFresh)
        }

        // A medicine question's answer, "medicines", or "refill it with 30" is handled in code.
        // The fast path's commands ("note: ...", a reminder at a time) go first.
        // A website given for a news source just named is the news answer, not a medicine one.
        let givesNewsSite = news.awaitingSite != nil && FeedDiscovery.site(from: message) != nil
        let isFastCommand = givesNewsSite
            || FastPath.parse(message, now: dependencies.now(), calendar: dependencies.calendar) != nil
        // "Give me my aadhar details", "brother's PAN", "water bill for November", "which cards
        // expire next month": found in code, numbers masked; nothing of it reaches the model.
        if !isFastCommand, nothingAsked,
           let found = documents.direct(message, lastPerson: dependencies.documentState.lastPerson) {
            notes.moveOn()
            photoState.moveOn()
            state.setTopic("documents")
            dependencies.documentState.setLastPerson(found.person)
            record(owner: message, reply: found.spoken)
            return AideReply(found, startedFresh: startedFresh)
        }
        // "Back up now": the encrypted backup to iCloud Drive, in code.
        if !isFastCommand, BackupWords.isBackupNow(message) {
            let text = await backupNow()
            notes.moveOn()
            photoState.moveOn()
            record(owner: message, reply: text)
            return AideReply(text: text, startedFresh: startedFresh, spoken: text,
                             opensDocuments: !(dependencies.backup?.isSetUp ?? false))
        }
        // "WhatsApp Rahul I'm running late", "text mom I'll call later", or the answer to "Which
        // Rahul?": the contact is found and the message opened in code, with his words as said.
        if isFastCommand {
            messageState.setPrompt(nil)
        } else if let sent = await messages.direct(message) {
            notes.moveOn()
            medicineState.setPrompt(nil)
            contactState.setPrompt(nil)
            photoState.moveOn()
            otherItemSinceFocus = true
            state.setTopic("messages")
            record(owner: message, reply: sent.text)
            return AideReply(sent, startedFresh: startedFresh)
        }
        // Pictures sent with no words, then "save it" or an album name; or pictures waiting for an
        // album, then words that ask for a note ("save this with the info").
        if !isFastCommand, case .noteOrAlbum(let pictures) = photoState.prompt {
            photoState.setPrompt(nil)
            if PhotoWords.isCancel(message) {
                record(owner: message, reply: Self.picturesCancelled)
                return AideReply(text: Self.picturesCancelled, startedFresh: startedFresh)
            }
            let albumNamed = PictureNoteWords.namesAlbum(message)
                || (!PictureNoteWords.wantsNote(message) && !PhotoWords.isSaveWithoutAlbum(message)
                    && PhotoWords.looksLikeAName(message) && PhotoWords.albumAnswer(message) != nil)
            if albumNamed {
                photoState.setPrompt(.album(pictures))
            } else if PhotoWords.isSaveWithoutAlbum(message) || PictureNoteWords.wantsNote(message) {
                return await savePictureNote(pictures, words: message, startedFresh: startedFresh)
            }
        }
        if !isFastCommand, case .album(let pictures) = photoState.prompt,
           PictureNoteWords.wantsNote(message), !PictureNoteWords.namesAlbum(message),
           !PhotoWords.looksLikeAName(message) {
            photoState.setPrompt(nil)
            return await savePictureNote(pictures, words: message, startedFresh: startedFresh)
        }
        // Notes saved with a picture: the date asked for its reminder, "my Uber coupon",
        // "coupons expiring this month", "delete my Uber coupon" - all in code.
        if !isFastCommand, photoState.prompt == nil {
            notes.beginTurn(message: message)
            if let direct = await pictureNotes.direct(message) {
                _ = notes.takeTurn()
                medicineState.setPrompt(nil)
                contactState.setPrompt(nil)
                messageState.setPrompt(nil)
                photoState.moveOn()
                otherItemSinceFocus = true
                state.setTopic("notes")
                record(owner: message, reply: direct.text)
                return AideReply(direct, startedFresh: startedFresh)
            }
        }
        // Photos picked, sorted into albums or listed ("move the last 5 screenshots to Receipts",
        // "show my albums", "add those to Family too") are handled in code; an add or move waits
        // for Yes.
        if !isFastCommand, let direct = await photos.direct(message) {
            notes.moveOn()
            medicineState.setPrompt(nil)
            contactState.setPrompt(nil)
            messageState.setPrompt(nil)
            otherItemSinceFocus = true
            state.setTopic("photos")
            record(owner: message, reply: direct.text)
            return AideReply(direct, startedFresh: startedFresh)
        }
        // A contact saved, found or added to ("save Rahul 98765 43210", "what's Rahul's number?",
        // "add his email too") is handled in code, before a question can go to the web.
        if !isFastCommand, let direct = await contacts.direct(message) {
            notes.moveOn()
            medicineState.setPrompt(nil)
            photoState.moveOn()
            otherItemSinceFocus = true
            state.setTopic("contacts")
            record(owner: message, reply: direct.text)
            return AideReply(direct, startedFresh: startedFresh)
        }
        if !isFastCommand, let direct = await medicines.direct(message) {
            notes.moveOn()
            contactState.setPrompt(nil)
            photoState.moveOn()
            otherItemSinceFocus = true
            state.setTopic("medicines")
            record(owner: message, reply: direct.text)
            return AideReply(direct, startedFresh: startedFresh)
        }

        // An ID, card or account number never goes to the model or the web.
        if !isFastCommand, SensitiveText.containsSensitive(message) {
            notes.moveOn()
            photoState.moveOn()
            record(owner: message, reply: Self.keptFromModel)
            return AideReply(text: Self.keptFromModel, startedFresh: startedFresh, opensDocuments: true)
        }

        // "petrol price today", "SBI customer care number", "can I take crocin with telma": looked up
        // on the web, never answered from the model's memory.
        if !isFastCommand, let lookup = QuickReplies.medicalQuestion(message) ?? QuickReplies.webLookup(message) {
            return await webReply(to: message, question: lookup, startedFresh: startedFresh, lookup: true)
        }
        // A plain factual question none of Friday's own tools covers is answered from the web.
        if !isFastCommand, let question = webQuestion(in: message) {
            return await webReply(to: message, question: question, startedFresh: startedFresh)
        }

        // None of Friday's own rules understood it: the online model is asked what it means, and
        // Friday's own desks and tools do it. Not set up, slow, down, out of allowance or an
        // answer that does not check out: the phone's own model, as before.
        if !isFastCommand, !triedOnline, nothingAsked, state.draft == nil, news.awaitingSite == nil,
           let online = await onlineReply(message, startedFresh: startedFresh) {
            return online
        }
        return await toolTurn(message, startedFresh: startedFresh, onlineCalls: nil)
    }

    /// Said before the cards' saved due days when he asked about bills and no mail can be read.
    static let billsWithoutMail = "No mail account is signed in, so I can't check your bill mail - this is from the due days saved on your cards:"

    /// The line beside the spinner while the online model is asked, replaced by the answer.
    static let checkingLine = "Got it, checking..."

    /// The reply from the online model's understanding, or nil when it is not set up, did not
    /// answer in time, failed, or answered something Friday cannot carry out - then Friday goes on
    /// as if it had never been asked. Only the masked words of the request (and, for a follow-up
    /// about reminders, his last words or two and Friday's replies) leave the phone; a request
    /// holding an ID, card or account number or a PIN is never sent.
    private func onlineReply(_ message: String, startedFresh: Bool) async -> AideReply? {
        guard let online = dependencies.online, online.isConfigured,
              !SensitiveText.containsSensitive(message), !CardPIN.mentioned(message)
        else { return nil }
        dependencies.progress.post(Self.checkingLine)
        let earlier = OnlineGate.isFollowUp(message) ? onlineEarlierTurns() : []
        let now = dependencies.now()
        guard let answer = await online.understand(message, earlier: earlier, now: now, calendar: dependencies.calendar),
              let action = OnlineAction.from(answer, now: now, calendar: dependencies.calendar, ownerMessage: message)
        else { return nil }
        switch action {
        case .mail(let words):
            guard let direct = await mail.direct(words) else { return nil }
            notes.moveOn()
            photoState.moveOn()
            news.moveOn()
            otherItemSinceFocus = true
            lastWebAnswer = nil
            state.setTopic("mail")
            record(owner: message, reply: direct.recorded ?? direct.text)
            return AideReply(direct, startedFresh: startedFresh)
        case .createReminder(let plan):
            return reminderReply(await reminderDesk.create([plan]), to: message, startedFresh: startedFresh)
        case .askReminder(let words):
            guard let made = await reminderDesk.request(words) else { return nil }
            return reminderReply(made, to: message, startedFresh: startedFresh)
        case .web(let query):
            // Something he saved ("wifi password", "where did I park") is looked for in his notes
            // first; only a question no note answers goes to the web.
            let book = dependencies.noteBook
            let noted = ((try? book.matching(query)) ?? []) + ((try? book.matching(WebQuery.searchText(query))) ?? [])
            if !noted.isEmpty {
                return await toolTurn(message, startedFresh: startedFresh,
                                      onlineCalls: [OnlineToolCall(tool: "findNotes", args: .object(["subject": .string(query)]))])
            }
            return await webReply(to: message, question: query, startedFresh: startedFresh)
        case .tools(let calls):
            // An ID number is never kept in a plain note, whoever understood the request.
            if let call = calls.first, call.tool == "saveNote", case .object(let args) = call.args,
               case .string(let text)? = args["text"], QuickReplies.holdsIDNumber(text) || SensitiveText.containsSensitive(text) {
                return plainReply(QuickReplies.protectedOnly, to: "(a note with an ID number)", startedFresh: startedFresh)
            }
            return await toolTurn(message, startedFresh: startedFresh, onlineCalls: calls)
        }
    }

    /// The last turn or two for a follow-up, only while the talk is about reminders, and only the
    /// exchanges that were reminder replies built in code: his words and Friday's reply about the
    /// reminder. Never a note's text, mail, a web answer, a document or a contact list - an exchange
    /// about any of those is left out even when it sits between two reminder turns.
    private func onlineEarlierTurns() -> [String] {
        guard state.topic == "reminders" else { return [] }
        return recentTurns.filter(\.aboutReminders).flatMap { entry -> [String] in
            guard FastPath.noteBody(entry.turn.owner) == nil else { return [] }
            return ["Owner: \(entry.turn.owner)", "Friday: \(String(entry.turn.reply.prefix(300)))"]
        }
    }

    /// The turn the phone's model answers with Friday's tools - or, with `onlineCalls`, the tools
    /// the online model's understanding picked - and the reply built from what the tools did.
    private func toolTurn(_ message: String, startedFresh: Bool, onlineCalls: [OnlineToolCall]?) async -> AideReply {
        mailState.moveOn()
        dependencies.replyBoard.clear()
        _ = state.takeOffered()
        _ = medicineState.takeTurn()
        _ = news.takeTurn()
        _ = dependencies.documentState.take()
        notes.beginTurn(message: message)
        contactState.beginTurn(message: message)
        messageState.beginTurn(message: message)
        photoState.beginTurn(message: message)

        let shown: String
        var built: [String] = []
        var outcomes = 0
        if onlineCalls == nil, let fast = await fastReply(to: message) {
            shown = fast
            outcomes = 1
        } else {
            let modelReply: String
            if let onlineCalls {
                modelReply = await onlineToolReply(onlineCalls)
            } else {
                modelReply = await self.modelReply(to: message)
            }
            built = dependencies.replyBoard.take()
            let asides = dependencies.replyBoard.takeAsides()
            outcomes = built.count + asides.count
            if built.isEmpty {
                // The model's own words: a copied send-time line is taken out, and a claim that a
                // reminder was created or changed, or to tap Yes, that no tool backs is replaced.
                // No tool built a reply, so no card can come with it: "tap Yes" in the model's own
                // words is never backed, and a claim that something was done, with no tool at all,
                // is not either.
                shown = ReplyCleanup.checked(modelReply, reminderToolAnswered: !asides.isEmpty,
                                             waitingForYes: false, anyToolActed: !asides.isEmpty)
            } else {
                shown = (asides + built).joined(separator: "\n\n")
            }
        }
        // A reminder reply built in code is read title first ("buy medicine, today at 2:27 AM"),
        // when it is the only thing this reply says.
        let reminderSpoken = state.takeSpoken()
        let spokenReminder = reminderSpoken.count == 1 && outcomes <= 1 ? reminderSpoken.first : nil

        let offered = state.takeOffered()
        let noteTurn = notes.takeTurn()
        let medicineTurn = medicineState.takeTurn()
        if medicineTurn != nil {
            state.setTopic("medicines")
        }
        var waiting = offered.flatMap { offered in
            state.pending?.id == offered.id ? offered.id : nil
        }
        if waiting == nil, let noteOffer = noteTurn.offered, notes.pending?.id == noteOffer.id {
            waiting = noteOffer.id
        }
        if waiting == nil {
            waiting = medicineTurn?.confirmation
        }
        let newsTurn = news.takeTurn()
        let contactTurn = contactState.takeTurn()
        if contactTurn != nil {
            state.setTopic("contacts")
        }
        let messageTurn = messageState.takeTurn()
        if messageTurn != nil {
            state.setTopic("messages")
        }
        let photoTurn = photoState.takeTurn()
        if photoTurn != nil {
            state.setTopic("photos")
        } else {
            // Another area answered: "those" no longer means the photos.
            photoState.moveOn()
        }
        let photoShown = built.isEmpty ? nil : photoTurn
        if waiting == nil, let photoWaiting = photoShown?.confirmation, photoState.pending?.id == photoWaiting {
            waiting = photoWaiting
        }
        // Documents the model's tool showed: their masked lines stay on screen only; the memory
        // keeps the line with no numbers.
        let documentShown = built.isEmpty ? nil : dependencies.documentState.take()
        if documentShown != nil {
            state.setTopic("documents")
        }
        if !noteTurn.shown.isEmpty || noteTurn.saved != nil || contactTurn != nil || photoTurn != nil || medicineTurn != nil
            || documentShown != nil {
            otherItemSinceFocus = true
        }
        if state.topic == "reminders", built.contains(where: { $0.contains("Delete this reminder?") || $0.contains("Move this reminder?") }) {
            otherItemSinceFocus = false
        }
        record(owner: message, reply: documentShown?.spoken ?? shown)
        let shownAt = dependencies.now()
        let contactShown = built.isEmpty ? nil : contactTurn
        let messageShown = built.isEmpty ? nil : messageTurn
        var reply = AideReply(
            text: shown,
            confirmation: waiting,
            startedFresh: startedFresh,
            sharedNotes: noteTurn.shown.map { SharedNote($0, locale: dependencies.locale) },
            undoNote: noteTurn.saved?.id,
            actions: built.isEmpty ? [] : medicineTurn?.actions ?? [],
            asksNotificationPermission: medicineTurn?.asksNotificationPermission ?? false,
            news: newsTurn.stories.map { NewsCard($0, now: shownAt) },
            spoken: newsTurn.spoken ?? contactShown?.spoken ?? messageShown?.spoken ?? photoShown?.spoken ?? spokenReminder,
            contacts: contactShown?.cards ?? [],
            undoContact: contactShown?.undo,
            messageChoices: messageShown?.choices ?? [],
            messageSend: messageShown?.send,
            photos: photoShown?.strip,
            undoPhotos: photoShown?.undo,
            pictureNotes: noteTurn.shown.filter { $0.picture != nil }.map { pictureNotes.card($0) }
        )
        if let documentShown {
            reply.documents = documentShown.cards
            reply.opensDocuments = documentShown.opensDocuments
            reply.spoken = reply.spoken ?? documentShown.spoken
        }
        return reply
    }

    /// "Back up now": numbers saved before the passphrase was set are sealed for the backup first
    /// (one Face ID), then everything that changed is written to the iCloud Drive folder.
    func backupNow() async -> String {
        guard let backup = dependencies.backup, backup.isSetUp else {
            return "Backup isn't set up yet. Open Documents, then Backup: pick a folder in iCloud Drive and set your passphrase."
        }
        if !dependencies.documentVault.waitingForBackupSeal().isEmpty {
            _ = try? await dependencies.documentVault.sealMissingForBackup(reason: "Add your documents' numbers to the encrypted backup")
        }
        do {
            return try await backup.backUp().line
        } catch {
            return "The backup didn't finish: \(error.localizedDescription). Nothing in Friday was changed."
        }
    }

    static let picturesCancelled = "Cancelled. Nothing was saved."

    /// "Delete this" and "move it" are resolved in code against what was just shown.
    private var reminderFollowUps: ReminderFollowUps {
        ReminderFollowUps(state: state, calendar: dependencies.calendar, locale: dependencies.locale, now: dependencies.now)
    }

    /// The reply to "delete this", "can you delete it?" or "move it to 5pm" said right after
    /// reminders were shown (a list, a reminder created, or a change card). Nil for any other
    /// message, or when nothing shown can be "this"; it then goes on as before.
    private func reminderFollowUp(_ message: String) -> ReminderFollowUpOutput? {
        guard let request = reminderFollowUpRequest(message) else { return nil }
        return reminderFollowUps.answer(request)
    }

    /// The delete or move "this" asks for, only while the reply just before was about reminders
    /// (a note saved with a reminder is about the note, so "delete it" there is left as before).
    private func reminderFollowUpRequest(_ message: String) -> ReminderFollowUp? {
        // "it" is the reminder just shown; or, after only talk, news or answers since, the reminder
        // last talked about - never once a note, photo or contact has been shown since.
        let stillTheReminder = state.shownJustBefore || (state.focus != nil && !otherItemSinceFocus)
        guard stillTheReminder, state.topic == "reminders", photoState.prompt == nil else { return nil }
        return ReminderFollowUp.parse(message, now: dependencies.now(), calendar: dependencies.calendar)
    }

    /// Whether some change is waiting for its Yes button, so "tap Yes" in a reply is true.
    private var waitingForYes: Bool {
        state.pending != nil || notes.pending != nil || medicineState.pendingRemoval != nil || photoState.pending != nil
            || notes.documentOffer != nil
    }

    /// Pictures sent from the message box, with his words. Words that name an album
    /// ("save it to Receipts") save them there after Yes, as before; any other words save one
    /// note with the pictures, what was read from them and - when asked - a reminder. With no
    /// words Friday asks which of the two he wants.
    func reply(to text: String, pictures: [DroppedPicture]) async -> AideReply {
        guard !pictures.isEmpty else { return await reply(to: text) }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let startedFresh = state.noteMessage(at: dependencies.now())
        if startedFresh {
            medicineState.reset()
            notes.reset()
            news.reset()
            contactState.reset()
            messageState.reset()
            photoState.reset()
        }
        medicineState.setPrompt(nil)
        contactState.setPrompt(nil)
        messageState.setPrompt(nil)
        let given = "(gave \(pictures.count) picture\(pictures.count == 1 ? "" : "s"))"
        // Pictures of his sheet of cards, with words or none: read on the phone and offered as
        // one import into Documents instead of a note.
        if !PictureNoteWords.namesAlbum(words),
           let sheet = await sheetOfCards(pictures, words: words, startedFresh: startedFresh) {
            return sheet
        }
        if words.isEmpty {
            notes.moveOn()
            let question = PictureNoteWords.noteOrAlbum(pictures.count)
            photoState.setPrompt(.noteOrAlbum(pictures))
            state.setTopic("photos")
            record(owner: given, reply: question)
            return AideReply(text: question, startedFresh: startedFresh, spoken: question)
        }
        // "what's the order number in this": read from the picture and answered, nothing saved.
        if let answer = await readFromPicture(words, pictures: pictures) {
            record(owner: "\(given) \(words)", reply: answer)
            return AideReply(text: answer, startedFresh: startedFresh, spoken: answer)
        }
        if PictureNoteWords.namesAlbum(words) {
            notes.moveOn()
            photoState.setPrompt(.album(pictures))
            if let output = await photos.direct(words) {
                state.setTopic("photos")
                record(owner: "\(given) \(words)", reply: output.text)
                return AideReply(output, startedFresh: startedFresh)
            }
            photoState.setPrompt(nil)
        }
        return await savePictureNote(pictures, words: words, startedFresh: startedFresh)
    }

    /// Pictures that show a table holding two or more card numbers: the import from pictures is
    /// offered, the pictures and what was read from them handed to Documents in memory. Nothing
    /// read from them is in the reply, the chat history or the summary, and nothing goes to a
    /// model. Words that ask for cards with pictures that show none get a plain answer; one card
    /// is left to the picture note as before. Nil sends the pictures on as before.
    private func sheetOfCards(_ pictures: [DroppedPicture], words: String, startedFresh: Bool) async -> AideReply? {
        let datas = pictures.compactMap(\.data)
        guard !datas.isEmpty else { return nil }
        let reader = dependencies.sheetPictures
        let limit = dependencies.waits.reading
        var rows: [[[String]]] = []
        for data in datas {
            rows.append((try? await Wait.run(within: limit) { try await reader.rows(in: data) }) ?? [])
        }
        let count = SheetCardImport.cardNumberCount(rows)
        let given = "(gave \(pictures.count) picture\(pictures.count == 1 ? "" : "s"))"
        let owner = words.isEmpty ? given : "\(given) \(words)"
        if count >= 2 {
            dependencies.sheetInbox.put(datas, rows: rows)
            notes.moveOn()
            photoState.moveOn()
            state.setTopic("documents")
            let text = SheetCardWords.offer(count, pictures: datas.count)
            record(owner: owner, reply: text)
            return AideReply(text: text, startedFresh: startedFresh, spoken: SheetCardWords.spokenOffer(count),
                             opensSheetImport: true)
        }
        guard count == 0, SheetCardWords.asksForCards(words) else { return nil }
        let text = SheetCardWords.notATable(datas.count)
        notes.moveOn()
        photoState.moveOn()
        record(owner: owner, reply: text)
        return AideReply(text: text, startedFresh: startedFresh, spoken: text)
    }

    /// A question about what a picture says ("what's the order number in this", "read the code on
    /// it"): the line of the picture's text that holds what he asked for. Nil when the words are not
    /// such a question, so the pictures are saved as before.
    private func readFromPicture(_ words: String, pictures: [DroppedPicture]) async -> String? {
        let lower = words.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        guard let match = lower.range(of: "^(?:what(?:'s| is)|whats|read|tell me|find|show me) (?:the |my )?(.+?) (?:in|on|from) (?:this|it|the picture|the screenshot|the image)\\??$", options: .regularExpression),
              let data = pictures.first?.data
        else { return nil }
        let asked = String(lower[match])
            .replacingOccurrences(of: "^(?:what(?:'s| is)|whats|read|tell me|find|show me) (?:the |my )?", with: "", options: .regularExpression)
            .replacingOccurrences(of: " (?:in|on|from) (?:this|it|the picture|the screenshot|the image)\\??$", with: "", options: .regularExpression)
        let reader = dependencies.pictureReader
        guard let text = try? await Wait.run(within: dependencies.waits.other, { try await reader.text(in: data) }) else {
            return "I couldn't read the text in that picture, so I can't see the \(asked)."
        }
        let keys = asked.split(separator: " ").map(String.init).filter { !["number", "no", "the", "id", "code"].contains($0) }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        let found = lines.first { line in
            let lowerLine = line.lowercased()
            return keys.allSatisfy { lowerLine.contains($0) } && line.contains(where: \.isNumber)
        } ?? (keys.isEmpty ? nil : lines.first { line in keys.contains { line.lowercased().contains($0) } })
        guard let found else {
            return "I can't see a \(asked) in that picture."
        }
        return "From the picture: \(found.trimmingCharacters(in: .whitespaces))"
    }

    /// One note from the pictures and his words. A picture showing a card or ID number is saved
    /// with the number masked to its last 4, and the reply offers once to move it to Documents.
    private func savePictureNote(_ pictures: [DroppedPicture], words: String, startedFresh: Bool) async -> AideReply {
        notes.beginTurn(message: words)
        photoState.moveOn()
        let output = await pictureNotes.save(pictures, words: words)
        _ = notes.takeTurn()
        state.setTopic("notes")
        let given = "(gave \(pictures.count) picture\(pictures.count == 1 ? "" : "s"))"
        record(owner: words.isEmpty ? given : "\(given) \(words)", reply: output.text)
        return AideReply(output, startedFresh: startedFresh)
    }

    /// Cancel on "save it in Documents instead?": the note stays, number masked.
    static let keptAsNote = "OK, it stays a note, with the number masked to its last 4 and left out of the notes copy."

    /// Yes on "This looks like a card - save it in Documents instead?": the picture and the text
    /// read from it are saved in Documents, the full number sealed behind Face ID, and the note
    /// with its picture is deleted. Nil when the id is not that offer.
    func confirmDocumentMove(_ id: UUID) async -> AideReply? {
        guard let offer = notes.takeDocumentOffer(id) else { return nil }
        state.noteTap(at: dependencies.now())
        notes.moveOn()
        let intake = dependencies.documentIntake
        let draft = await intake.draft(readText: offer.readText, words: offer.words,
                                       files: offer.pictures.map { PendingFile(data: $0, type: .image) },
                                       knownKind: offer.found)
        let document: StoredDocument
        do {
            document = try intake.save(draft, into: dependencies.documentVault, now: dependencies.now(),
                                       calendar: dependencies.calendar).document
        } catch {
            let text = "I couldn't save it in Documents (\(error.localizedDescription)). It stays a note, with the number masked."
            record(owner: "(tapped Yes)", reply: text)
            return AideReply(text: text, startedFresh: false)
        }
        if !dependencies.documentPeople.all.contains(where: { $0.lowercased() == document.person.lowercased() }) {
            dependencies.documentPeople.add(document.person)
        }
        let removed = ToolRegistry.noteChanges(dependencies).undoNote(offer.noteID)
        var text = document.lastFour.isEmpty
            ? "Saved \(document.title) in Documents with its picture. I couldn't read its number clearly, so add it there if you want it."
            : "Saved \(document.title) in Documents. Its full number is there behind Face ID."
        text += removed.removed != nil
            ? " The note and its picture are deleted."
            : " The note was already gone."
        if let linked = removed.removed?.picture?.reminder {
            text += " Its reminder, \"\(linked.title)\", is still in Reminders."
        }
        record(owner: "(tapped Yes)", reply: text)
        return AideReply(text: text, startedFresh: false, spoken: text,
                         documents: [DocumentCard(document)], opensDocuments: true)
    }

    /// Yes on deleting a note saved with a picture: the note and its picture go, and when it had a
    /// reminder, the reply asks - with its own Yes and Cancel - whether to delete that too. Nil
    /// when the id is not a picture note's delete.
    func confirmNote(_ id: UUID) async -> AideReply? {
        guard let pending = notes.pending, pending.id == id, pending.note.picture != nil,
              let result = ToolRegistry.noteChanges(dependencies).confirmDelete(id)
        else { return nil }
        state.noteTap(at: dependencies.now())
        var text = result.text
        var confirmation: UUID?
        if let linked = result.deleted?.picture?.reminder {
            let store = dependencies.reminderStore
            let access = await store.requestAccess()
            let item = access == .granted ? ((try? await store.reminder(id: linked.id)) ?? nil) : nil
            if let item, !item.isCompleted {
                _ = state.takeOffered()
                let change = PendingReminderChange(reminder: item, kind: .delete)
                if state.offer(change) {
                    _ = state.takeOffered()
                    confirmation = change.id
                    let due = ReminderChangeReply.dueLine(item.due, calendar: dependencies.calendar, locale: dependencies.locale)
                    text += "\n\nIt had a reminder, \"\(item.title)\", due \(due). Delete that reminder too?"
                }
            } else if access == .granted {
                text += " Its reminder is no longer in Reminders."
            } else {
                text += " Its reminder, \"\(linked.title)\", is still in Reminders; delete it there if you no longer want it."
            }
        }
        notes.moveOn()
        record(owner: "(tapped Yes)", reply: text)
        return AideReply(text: text, confirmation: confirmation, startedFresh: false)
    }

    /// Whether Undo under this saved note also has a reminder to take back.
    func noteHasReminder(_ id: UUID) -> Bool {
        ((try? dependencies.noteStore.all()) ?? []).first { $0.id == id }?.picture?.reminder != nil
    }

    /// Undo under a note saved with a picture: the note, its picture and the reminder made with it
    /// all go, by their ids.
    func undoPictureNote(_ id: UUID) async -> String {
        state.noteTap(at: dependencies.now())
        let result = ToolRegistry.noteChanges(dependencies).undoNote(id)
        var text = result.text
        if let linked = result.removed?.picture?.reminder {
            do {
                try await dependencies.reminderStore.delete(id: linked.id)
                text += " Its reminder, \"\(linked.title)\", is deleted too."
            } catch {
                text += " Its reminder, \"\(linked.title)\", couldn't be deleted (\(error.localizedDescription)); delete it in Reminders if you no longer want it."
            }
        }
        notes.moveOn()
        record(owner: "(tapped Undo)", reply: text)
        return text
    }

    /// A picture kept with a note, for its card.
    func notePicture(_ name: String) -> Data? {
        dependencies.noteImages.data(name)
    }

    /// Pictures the owner gave in the chat through the photo picker: Friday asks which album
    /// they go to, and saves them there after Yes.
    func receive(_ pictures: [DroppedPicture]) -> AideReply {
        state.noteTap(at: dependencies.now())
        notes.moveOn()
        medicineState.setPrompt(nil)
        contactState.setPrompt(nil)
        messageState.setPrompt(nil)
        let output = photos.received(pictures)
        state.setTopic("photos")
        record(owner: "(gave \(pictures.count) picture\(pictures.count == 1 ? "" : "s"))", reply: output.text)
        return AideReply(output, startedFresh: false)
    }

    /// The owner tapped Yes under a photo add or move: the whole change is made in one change
    /// block, and the reply carries the photos and Undo. Nil when the id is not a photo change.
    func confirmPhotos(_ id: UUID) async -> AideReply? {
        guard let output = await photos.confirm(id) else { return nil }
        state.noteTap(at: dependencies.now())
        notes.moveOn()
        state.setTopic("photos")
        record(owner: "(tapped Yes)", reply: output.text)
        return AideReply(output, startedFresh: false)
    }

    /// The owner tapped Undo under a photo add or move: it is reversed by album and photo
    /// identifiers. No model involved, and no photo is deleted.
    func undoPhotos(_ token: UUID) async -> String {
        state.noteTap(at: dependencies.now())
        let text = await photos.undo(token)
        notes.moveOn()
        record(owner: "(tapped Undo)", reply: text)
        return text
    }

    /// The owner tapped a button under a reply (a medicine, Refill, Change dosage, Update
    /// quantity). The reply is built in code.
    func tap(_ action: ChatAction) async -> AideReply {
        state.noteTap(at: dependencies.now())
        let output = await medicines.tap(action.kind)
        notes.moveOn()
        state.setTopic("medicines")
        record(owner: "(tapped \(action.title))", reply: output.text)
        return AideReply(output, startedFresh: false)
    }

    /// The line shown on opening Friday: medicines at their refill lead, or nil.
    func lowStockLine() -> String? {
        medicines.lowStockLine()
    }

    /// Asks iOS for notifications, after the reply explaining why has been shown.
    func requestNotificationPermission() async {
        let medicines = self.medicines
        // iOS's question waits on the owner; past the limit the chat stops waiting and his answer
        // still reaches iOS whenever he gives it.
        _ = try? await Wait.run(within: dependencies.waits.permission) {
            await medicines.requestNotificationPermission()
        }
    }

    /// Whether `text` can be answered with the model unavailable: a fast-path command, a
    /// medicine request handled in code, or a web question (its answer is picked in code).
    func answersWithoutModel(_ text: String) -> Bool {
        if news.awaitingSite != nil, FeedDiscovery.site(from: text) != nil {
            return true
        }
        if ToolRouter.explicitWebRequest(text) != nil {
            return true
        }
        // With the online model set up, a request the rules do not take is understood online - when
        // nothing is waiting for an answer, as `onlineReply` asks. Should it fail, the reply says
        // why the phone's model could not help (`modelNotice`), never a raw error.
        if dependencies.online?.isConfigured == true, nothingAsked, state.draft == nil,
           !SensitiveText.containsSensitive(text), !CardPIN.mentioned(text) {
            return true
        }
        if documents.answersInCode(text) || BackupWords.isBackupNow(text) || SensitiveText.containsSensitive(text) {
            return true
        }
        if reminderFollowUpRequest(text) != nil {
            return true
        }
        // Reminders read and listed in code, the draft's answer, and the short replies.
        let reader = ReminderRequestReader(now: dependencies.now(), calendar: dependencies.calendar,
                                           locale: dependencies.locale, focus: state.focus)
        if reminderDesk.listAsk(text) != nil || reader.read(text) != nil
            || state.draft.map({ reader.answer(text, to: $0) != nil || YesWords.isNo(text) }) == true
            || (openCard != nil && (YesWords.isYes(text) || YesWords.isNo(text)))
            || QuickReplies.acknowledgement(text) != nil || QuickReplies.isGibberish(text)
            || QuickReplies.outOfReach(text) != nil || QuickReplies.capabilities(text) != nil
            || QuickReplies.webLookup(text) != nil || QuickReplies.medicalQuestion(text) != nil {
            return true
        }
        guard let command = FastPath.parse(text, now: dependencies.now(), calendar: dependencies.calendar) else {
            return mail.answersInCode(text) || messages.answersInCode(text) || pictureNotes.answersInCode(text) || photos.answersInCode(text)
                || contacts.answersInCode(text) || medicines.answersInCode(text) || webQuestion(in: text) != nil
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

    /// The router's web question, unless it matches one of his notes - then the notes answer it.
    /// The notes are checked on the phone; nothing of them goes into the search.
    private func webQuestion(in message: String) -> String? {
        guard let question = ToolRouter.webQuestion(in: message) else { return nil }
        let matchingNotes = (try? dependencies.noteBook.matching(WebQuery.searchText(question))) ?? []
        return matchingNotes.isEmpty ? question : nil
    }

    /// A web question's reply: one or two lines from the search results and the links they came
    /// from. Only `question` - the owner's own words - is searched for; nothing from notes,
    /// reminders, medicines or the conversation is added to it.
    private func webReply(to message: String, question: String, startedFresh: Bool, lookup: Bool = false) async -> AideReply {
        notes.moveOn()
        photoState.moveOn()
        news.awaitSite(for: nil)
        // A price, a score, a number: a web search, never only the news headlines.
        let recent: any WebSearching = lookup ? dependencies.webSearch : NewsHeadlineSearch(desk: dependencies.newsDesk)
        let tool = WebAnswerTool(search: dependencies.webSearch,
                                 recent: recent,
                                 summarizer: dependencies.webSummarizer,
                                 limits: dependencies.waits)
        let answer = await tool.answer(question)
        var text = answer.text
        if QuickReplies.medicalQuestion(message) != nil {
            text += "\n\n" + QuickReplies.askYourDoctor
        }
        // A reminder still waiting for its time is not forgotten.
        if let draft = state.draft, !draft.title.isEmpty {
            text += "\n\nYour reminder to \(ReminderRequestReader.lowerFirst(draft.title)) is still waiting for a time - tell me when."
        }
        lastWebAnswer = (answer.text, answer.links.first)
        state.setTopic("a question answered from the web")
        record(owner: message, reply: text)
        return AideReply(text: text, startedFresh: startedFresh, links: answer.links)
    }

    /// "note down Raju's flat no is B-302 and remind me to visit him sunday 5pm": the note is saved
    /// and the reminder made, and the reply says both. Nil for any other message.
    private func noteAndReminder(_ message: String) async -> ReminderFollowUpOutput? {
        guard FastPath.noteBody(message) != nil,
              let split = message.range(of: " and remind me ", options: .caseInsensitive)
        else { return nil }
        let notePart = String(message[..<split.lowerBound])
        let reminderPart = "remind me " + message[split.upperBound...]
        guard let body = FastPath.noteBody(notePart),
              let made = await reminderDesk.request(reminderPart)
        else { return nil }
        notes.beginTurn(message: notePart)
        let saved = SaveNoteTool(book: dependencies.noteBook, state: notes, board: ToolReplyBoard()).perform(text: body)
        _ = notes.takeTurn()
        var output = made
        output.text = saved + "\n\n" + made.text
        output.spoken = "Saved the note, and " + made.spoken
        return output
    }

    /// "remind me 1 month before my passport expires": the reminder made from the saved expiry at
    /// 9 am, or why it cannot be.
    private func expiryReminderReply(_ plan: ExpiryReminderPlan, to message: String, startedFresh: Bool) async -> AideReply {
        switch plan {
        case .cannot(let line):
            notes.moveOn()
            photoState.moveOn()
            state.setTopic("documents")
            record(owner: message, reply: line)
            return AideReply(text: line, startedFresh: startedFresh, spoken: line)
        case .remind(let title, let at, let expiry, let document):
            // Made like every other reminder: the same-day duplicate check, and "move it" or
            // "delete the last one I added" afterwards find it.
            let expires = DocumentDesk.day(expiry, calendar: dependencies.calendar, locale: dependencies.locale)
            let reminder = ReminderPlan(title: title, due: DueDate(date: at, hasTime: true),
                                        notes: ["That is before \(document) expires on \(expires)."])
            let made = await reminderDesk.create([reminder])
            // Its reply names the document and its expiry: never sent online with a follow-up.
            return reminderReply(made, to: message, startedFresh: startedFresh, aboutReminders: false)
        }
    }

    /// The owner tapped Undo under a saved note: it is deleted by its id, no model involved.
    func undoNote(_ id: UUID) -> String {
        state.noteTap(at: dependencies.now())
        let text = ToolRegistry.noteChanges(dependencies).undo(id)
        notes.moveOn()
        record(owner: "(tapped Undo)", reply: text)
        return text
    }

    /// The owner tapped "Rahul Verma" or "mobile" under "Which Rahul?": the message opens with
    /// the words he already said, or he is asked for them. No model involved.
    func choose(_ choice: MessageChoice) async -> AideReply {
        state.noteTap(at: dependencies.now())
        // A reminder under "Which one do you mean?": its Yes and Cancel card, built in code.
        if let picked = reminderFollowUps.choose(choice.id) {
            notes.moveOn()
            state.setTopic("reminders")
            record(owner: "(tapped \(choice.title))", reply: picked.text)
            let reply = AideReply(text: picked.text, confirmation: picked.confirmation, startedFresh: false,
                                  spoken: picked.spoken)
            remember(reply)
            return reply
        }
        // A card under "Which card is it?" about a bill mail: its reminder set or completed.
        if let bill = await dependencies.bills.choose(choice.id) {
            notes.moveOn()
            state.setTopic("mail")
            record(owner: "(tapped \(choice.title))", reply: bill.text)
            return AideReply(bill, startedFresh: false)
        }
        let output = await messages.choose(choice.id)
        notes.moveOn()
        state.setTopic("messages")
        record(owner: "(tapped \(choice.title))", reply: output.text)
        return AideReply(output, startedFresh: false)
    }

    /// The owner tapped Undo under a contact reply: the contact Friday saved is deleted by its
    /// identifier, or one it added to is put back as it was. No model involved.
    func undoContact(_ token: UUID) -> String {
        state.noteTap(at: dependencies.now())
        let text = contacts.undo(token)
        notes.moveOn()
        record(owner: "(tapped Undo)", reply: text)
        return text
    }

    /// The owner tapped Yes: the change is made now, and the reply is built from Reminders.
    func confirm(_ id: UUID) async -> String {
        state.noteTap(at: dependencies.now())
        let text: String
        if let removed = await medicines.confirmRemoval(id) {
            text = removed
        } else if let noteText = ToolRegistry.noteChanges(dependencies).confirm(id) {
            text = noteText
        } else {
            text = await ToolRegistry.changes(dependencies).confirm(id)
            notes.moveOn()
        }
        record(owner: "(tapped Yes)", reply: text)
        return text
    }

    /// Yes, as the chat shows it: the reply, and for a reminder deleted or moved, what is read
    /// aloud title first ("buy medicine, today at 2:27 AM. Deleted.").
    func confirmReply(_ id: UUID) async -> AideReply {
        _ = state.takeSpoken()
        let text = await confirm(id)
        let spoken = state.takeSpoken()
        return AideReply(text: text, startedFresh: false, spoken: spoken.count == 1 ? spoken[0] : nil)
    }

    /// Yes or Cancel on a card, as the chat answers it: a photo add or move shows its photos and
    /// Undo; a note saved with a picture may ask about its reminder with its own card; a reminder
    /// deleted or moved is read title first; Cancel changes nothing.
    func answer(_ id: UUID, yes: Bool) async -> AideReply {
        if openCard == id {
            openCard = nil
        }
        let reply: AideReply
        if let sent = await mail.answer(id, yes: yes) {
            // An email: sent only on Yes, from the account the card names.
            state.noteTap(at: dependencies.now())
            record(owner: yes ? "(tapped Yes)" : "(tapped Cancel)", reply: sent.text)
            reply = AideReply(sent, startedFresh: false)
        } else if !yes {
            reply = AideReply(text: cancel(id), startedFresh: false)
        } else if let sorted = await confirmPhotos(id) {
            reply = sorted
        } else if let moved = await confirmDocumentMove(id) {
            reply = moved
        } else if let deleted = await confirmNote(id) {
            reply = deleted
        } else {
            reply = await confirmReply(id)
        }
        // A card it brings up (the linked reminder's delete) is the one a typed "yes" answers next.
        remember(reply)
        return reply
    }

    /// The owner tapped Cancel: nothing changes.
    func cancel(_ id: UUID) -> String {
        state.noteTap(at: dependencies.now())
        let text = notes.takeDocumentOffer(id).map { _ in Self.keptAsNote }
            ?? photos.cancel(id)
            ?? medicines.cancelRemoval(id)
            ?? ToolRegistry.noteChanges(dependencies).cancel(id)
            ?? ToolRegistry.changes(dependencies).cancel(id)
        notes.moveOn()
        record(owner: "(tapped Cancel)", reply: text)
        return text
    }

    /// The owner started a new conversation from the top bar: everything remembered is dropped.
    func startOver() {
        openCard = nil
        lastUndo = nil
        recentTurns = []
        mailState.reset()
        state.reset()
        medicineState.reset()
        notes.reset()
        news.reset()
        contactState.reset()
        messageState.reset()
        photoState.reset()
    }

    /// What the owner sees when the model has not answered within its limit and no tool did
    /// anything; when a tool did, its own reply is shown instead.
    static let modelTookTooLong = "The on-device model took too long to answer, so I stopped it. If it had already made a change, I'll say here what it was; otherwise nothing was changed. Please try again, or say it more simply."
    /// Counts model turns, so a turn that finishes late passes on only its own tools' replies.
    private var modelTurns = 0

    /// The request was stopped from the chat while the model was answering.
    static let modelStopped = "Stopped. Nothing was changed."

    /// Friday's own tools, called as the online model's understanding says, under the same limit
    /// as a turn of the phone's model.
    private func onlineToolReply(_ calls: [OnlineToolCall]) async -> String {
        let tools = ToolRegistry.tools(dependencies, domains: OnlineAction.everyDomain)
        let board = dependencies.replyBoard
        let notices = dependencies.lateNotices
        modelTurns += 1
        let turn = modelTurns
        do {
            return try await Wait.run(within: dependencies.waits.model, late: { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.modelTurns == turn else { return }
                    let finished = board.take()
                    if !finished.isEmpty {
                        notices.post(finished.joined(separator: "\n\n"))
                    }
                }
            }) {
                try await OnlineAction.run(calls, tools: tools)
            }
        } catch WaitError.timedOut {
            return "That took too long, so I stopped it. If it had already made a change, I'll say here what it was; otherwise nothing was changed."
        } catch WaitError.cancelled {
            return Self.modelStopped
        } catch is CancellationError {
            return Self.modelStopped
        } catch let error as LanguageModelSession.ToolCallError {
            return "I couldn't finish that: \(error.underlyingError.localizedDescription)"
        } catch {
            return "I couldn't finish that: \(error.localizedDescription)"
        }
    }

    private func modelReply(to text: String) async -> String {
        // Only reached with the model unavailable when the online model was to answer and could
        // not: the owner is told why, as the chat's notice would have.
        if dependencies.online?.isConfigured == true, let notice = dependencies.modelNotice() {
            let rest = notice.prefix(1).lowercased() + String(notice.dropFirst())
            return "I couldn't check that online just now, and \(rest)"
        }
        let now = dependencies.now()
        let instructions = sessionInstructions(now: now)
        let tools = ToolRegistry.tools(dependencies, domains: ToolRouter.domains(for: text))
        // His words only, with any ID, card or account number masked: the moment they were sent
        // is in this session's instructions.
        let prompt = SessionInstructions.prompt(SensitiveText.redacted(text))
        let model = dependencies.model
        let board = dependencies.replyBoard
        let notices = dependencies.lateNotices
        do {
            // The model and every tool it calls share one limit. Past it the session is told to
            // stop and is not waited for; a tool that was part way through a change when the limit
            // came posts its reply after this turn read the board, so that reply is passed on then.
            modelTurns += 1
            let turn = modelTurns
            return try await Wait.run(within: dependencies.waits.model, late: { [weak self] _ in
                Task { @MainActor in
                    // Only while no newer model turn has begun: the board is its now.
                    guard let self, self.modelTurns == turn else { return }
                    let finished = board.take()
                    if !finished.isEmpty {
                        notices.post(finished.joined(separator: "\n\n"))
                    }
                }
            }) {
                try await model.respond(instructions, tools, prompt)
            }
        } catch WaitError.timedOut {
            return Self.modelTookTooLong
        } catch WaitError.cancelled {
            return Self.modelStopped
        } catch is CancellationError {
            return Self.modelStopped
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

    /// The instructions for this message's new session, carrying the summary of the thread.
    private func sessionInstructions(now: Date) -> String {
        let summary = NoteSummary.adding(
            notes.noteJustShown,
            to: ConversationSummary.text(state, now: now, calendar: dependencies.calendar, locale: dependencies.locale,
                                         medicines: medicineState, contacts: contactState,
                                         messages: messageState, photos: photoState),
            locale: dependencies.locale)
        return SessionInstructions.text(
            now: now,
            timeZone: dependencies.calendar.timeZone,
            locale: dependencies.locale,
            summary: summary
        )
    }
}
