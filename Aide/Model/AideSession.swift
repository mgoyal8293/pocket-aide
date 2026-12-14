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
    private var documents: DocumentDesk { dependencies.documents }

    /// Keeps one exchange for the conversation's memory, with any ID, card or account number in
    /// it masked, so no such number can reach the model's instructions in a later turn.
    private func record(owner: String, reply: String) {
        state.recordTurn(owner: SensitiveText.redacted(owner), reply: SensitiveText.redacted(reply))
    }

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
        var startedFresh = state.noteMessage(at: dependencies.now())
        if startedFresh {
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

        // A medicine question's answer, "medicines", or "refill it with 30" is handled in code.
        // The fast path's commands ("note: ...", a reminder at a time) go first.
        // A website given for a news source just named is the news answer, not a medicine one.
        let givesNewsSite = news.awaitingSite != nil && FeedDiscovery.site(from: message) != nil
        let isFastCommand = givesNewsSite
            || FastPath.parse(message, now: dependencies.now(), calendar: dependencies.calendar) != nil
        // "Give me my aadhar details", "brother's PAN", "water bill for November", "which cards
        // expire next month": found in code, numbers masked; nothing of it reaches the model.
        if !isFastCommand, nothingAsked, let found = documents.direct(message) {
            notes.moveOn()
            photoState.moveOn()
            state.setTopic("documents")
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
            state.setTopic("contacts")
            record(owner: message, reply: direct.text)
            return AideReply(direct, startedFresh: startedFresh)
        }
        if !isFastCommand, let direct = await medicines.direct(message) {
            notes.moveOn()
            contactState.setPrompt(nil)
            photoState.moveOn()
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

        // A plain factual question none of Friday's own tools covers is answered from the web.
        if !isFastCommand, let question = webQuestion(in: message) {
            return await webReply(to: message, question: question, startedFresh: startedFresh)
        }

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
        if let fast = await fastReply(to: message) {
            shown = fast
            outcomes = 1
        } else {
            let modelReply = await modelReply(to: message)
            built = dependencies.replyBoard.take()
            let asides = dependencies.replyBoard.takeAsides()
            outcomes = built.count + asides.count
            if built.isEmpty {
                // The model's own words: a copied send-time line is taken out, and a claim that a
                // reminder was created or changed, or to tap Yes, that no tool backs is replaced.
                shown = ReplyCleanup.checked(modelReply, reminderToolAnswered: !asides.isEmpty,
                                             waitingForYes: waitingForYes)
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
        guard state.shownJustBefore, state.topic == "reminders", photoState.prompt == nil else { return nil }
        return ReminderFollowUp.parse(message, now: dependencies.now(), calendar: dependencies.calendar)
    }

    /// Whether some change is waiting for its Yes button, so "tap Yes" in a reply is true.
    private var waitingForYes: Bool {
        state.pending != nil || notes.pending != nil || medicineState.pendingRemoval != nil || photoState.pending != nil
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
        if words.isEmpty {
            notes.moveOn()
            let question = PictureNoteWords.noteOrAlbum(pictures.count)
            photoState.setPrompt(.noteOrAlbum(pictures))
            state.setTopic("photos")
            record(owner: given, reply: question)
            return AideReply(text: question, startedFresh: startedFresh, spoken: question)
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

    /// One note from the pictures and his words.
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
        if documents.answersInCode(text) || BackupWords.isBackupNow(text) || SensitiveText.containsSensitive(text) {
            return true
        }
        if reminderFollowUpRequest(text) != nil {
            return true
        }
        guard let command = FastPath.parse(text, now: dependencies.now(), calendar: dependencies.calendar) else {
            return messages.answersInCode(text) || pictureNotes.answersInCode(text) || photos.answersInCode(text)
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
    private func webReply(to message: String, question: String, startedFresh: Bool) async -> AideReply {
        notes.moveOn()
        photoState.moveOn()
        news.awaitSite(for: nil)
        let tool = WebAnswerTool(search: dependencies.webSearch,
                                 recent: NewsHeadlineSearch(desk: dependencies.newsDesk),
                                 summarizer: dependencies.webSummarizer,
                                 limits: dependencies.waits)
        let answer = await tool.answer(question)
        state.setTopic("a question answered from the web")
        record(owner: message, reply: answer.text)
        return AideReply(text: answer.text, startedFresh: startedFresh, links: answer.links)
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
            return AideReply(text: picked.text, confirmation: picked.confirmation, startedFresh: false,
                             spoken: picked.spoken)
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

    /// The owner tapped Cancel: nothing changes.
    func cancel(_ id: UUID) -> String {
        state.noteTap(at: dependencies.now())
        let text = photos.cancel(id)
            ?? medicines.cancelRemoval(id)
            ?? ToolRegistry.noteChanges(dependencies).cancel(id)
            ?? ToolRegistry.changes(dependencies).cancel(id)
        notes.moveOn()
        record(owner: "(tapped Cancel)", reply: text)
        return text
    }

    /// The owner started a new conversation from the top bar: everything remembered is dropped.
    func startOver() {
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

    private func modelReply(to text: String) async -> String {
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
