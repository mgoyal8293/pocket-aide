import Foundation

/// A note saved with a picture, as a reply shows it: the picture, the description, the code with
/// its Copy button, and the date, amount and reminder lines - every one checked against the text
/// read from the picture or his words.
struct PictureNoteCard: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let images: [String]
    let code: String?
    let lines: [String]
}

/// A picture-note reply built in code.
struct PictureNoteOutput: Equatable, Sendable {
    var text: String
    var spoken: String?
    var cards: [PictureNoteCard] = []
    /// The note Undo removes, with its picture and reminder.
    var undoNote: UUID?
    /// A delete waiting for Yes.
    var confirmation: UUID?
}

/// Notes saved from pictures, all in code: the picture is kept in the app's storage, its text is
/// read on the phone with a limit, code finds the code, amount and date in that text and his words,
/// and a reminder is made from the date when he asks for one. "My Uber coupon" finds it again;
/// deleting it asks Yes or Cancel and then offers to delete its reminder too.
///
/// The model may only label what kind of item it is (`ItemLabeling`). No code, amount or date in a
/// reply comes from anywhere but the recognised text or his words, and each is checked against
/// them before it is shown (`PictureNoteFacts.checked`).
struct PictureNoteDesk {
    let book: NoteBook
    let images: NoteImageStore
    let reader: any PictureTextReading
    let labeler: any ItemLabeling
    let reminders: any ReminderStore
    let reminderState: ReminderConversationState
    let state: NoteConversationState
    var limits: WaitLimits = .standard

    private var calendar: Calendar { book.calendar }
    private var locale: Locale { book.locale }
    private var dayFirst: Bool { PictureNoteFacts.readsDayFirst(locale) }

    static let noPicture = "I couldn't open that picture, so nothing was saved. Try attaching it again."
    static let mostListed = 5

    // MARK: Saving

    /// Saves the pictures and his words as one note: the pictures kept, their text read, the code,
    /// amount and date found, and - when his words ask - a reminder from that date.
    ///
    /// When the text read holds a card, Aadhaar, PAN, passport or bank account number, the note
    /// keeps it masked to its last 4 (his words too), and the reply asks once whether to save it
    /// in Documents instead, where the full number is behind Face ID.
    func save(_ pictures: [DroppedPicture], words raw: String) async -> PictureNoteOutput {
        let fullWords = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = SensitiveText.redactedForNote(fullWords)
        let datas = pictures.compactMap(\.data)
        guard !datas.isEmpty else { return PictureNoteOutput(text: Self.noPicture, spoken: Self.noPicture) }

        var names: [String] = []
        do {
            for data in datas {
                names.append(try images.save(data))
            }
        } catch {
            images.delete(names)
            let text = "I couldn't keep the picture (\(error.localizedDescription)), so nothing was saved."
            return PictureNoteOutput(text: text, spoken: text)
        }

        let (readText, problem) = await read(datas)
        let heldBack = SensitiveText.found(in: readText)
        let recognised = SensitiveText.redactedForNote(readText)
        let today = book.today
        let found = PictureNoteFacts.find(picture: recognised, words: words, today: today, dayFirst: dayFirst)
        let facts = PictureNoteFacts.checked(found, picture: recognised, words: words, savedDay: today, dayFirst: dayFirst)
        var kind = PictureKind.label(words: words, picture: recognised)
        if kind == nil, !recognised.isEmpty {
            let labeler = self.labeler
            // The model only labels the kind; any ID, card or account number read from the
            // picture is masked before it is given the text.
            let text = SensitiveText.redacted(recognised)
            kind = PictureKind.accepted(try? await Wait.run(within: limits.model) { await labeler.label(text) })
        }

        let description = PictureNoteDescription.make(words: words, picture: recognised, kind: kind)
        var details = PictureNoteDetails(images: names, words: words, recognisedText: recognised,
                                         readProblem: problem, kind: kind, facts: facts)
        details.heldBack = heldBack
        if heldBack != nil || recognised != readText {
            details.numbersMasked = true
        }
        var note = Note(text: description, savedAt: book.now(), savedDay: today, about: nil, picture: details)
        do {
            try book.store.add(note)
        } catch {
            images.delete(names)
            return PictureNoteOutput(text: NoteReply.saveFailed(error.localizedDescription))
        }
        state.saved(note)

        var lines = [names.count == 1
                     ? "Saved as a note with the picture: \(description)."
                     : "Saved as one note with the \(names.count) pictures: \(description)."]
        if names.count < pictures.count {
            let dropped = pictures.count - names.count
            lines.append(dropped == 1 ? "1 picture couldn't be opened, so it wasn't kept."
                                      : "\(dropped) pictures couldn't be opened, so they weren't kept.")
        }
        if let problem {
            lines.append("I couldn't read the text in the picture (\(problem)), so nothing was read from it. Your words are saved with it.")
        }
        lines += factLines(facts)
        var spoken = lines[0]
        if let ask = ReminderAsk.read(words, today: today, dayFirst: dayFirst) {
            if facts.date != nil || ask.onDay != nil {
                let made = await makeReminder(for: note, ask: ask)
                note = made.note
                lines.append(made.line)
                spoken += " " + made.line
            } else {
                state.setDateQuestion(PictureDateQuestion(noteID: note.id, ask: ask))
                let question = Self.dateQuestion(kind)
                lines.append(question)
                spoken += " " + question
            }
        }
        state.show([note])
        var offered: UUID?
        if let heldBack {
            let offer = PictureDocumentOffer(noteID: note.id, found: heldBack, readText: readText,
                                             words: fullWords, pictures: datas)
            state.setDocumentOffer(offer)
            offered = offer.id
            lines.append(offer.question)
            spoken += " " + offer.question
        }
        return PictureNoteOutput(text: lines.joined(separator: "\n"), spoken: spoken, cards: [card(note)],
                                 undoNote: note.id, confirmation: offered)
    }

    /// The text in each picture, read on the phone under the limit. When one does not finish, the
    /// reason is given and what was read so far is kept.
    private func read(_ datas: [Data]) async -> (text: String, problem: String?) {
        let reader = self.reader
        var texts: [String] = []
        for data in datas {
            do {
                texts.append(try await Wait.run(within: limits.other) { try await reader.text(in: data) })
            } catch let error where WaitError.isStop(error) {
                return (Self.joined(texts), (error as? WaitError) == .timedOut ? "reading it took too long, so I stopped" : "reading it was stopped")
            } catch {
                return (Self.joined(texts), error.localizedDescription)
            }
        }
        return (Self.joined(texts), nil)
    }

    private static func joined(_ texts: [String]) -> String {
        texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// "When does it expire?" - the one question asked when a reminder was wanted but no date was
    /// found in the picture or his words.
    static func dateQuestion(_ kind: String?) -> String {
        switch kind {
        case "bill": return "When is it due? Say the date, like 31 Dec, and I'll set the reminder."
        case "coupon", "gift card", "warranty": return "When does it expire? Say the date, like 31 Dec, and I'll set the reminder."
        default: return "Which date is it for? Say it, like 31 Dec, and I'll set the reminder."
        }
    }

    // MARK: The reminder

    /// Makes the reminder for a picture note from its date and what he asked ("3 days before"),
    /// at 9 am unless he named a time, and links it to the note by its Reminders identifier.
    func makeReminder(for note: Note, ask: ReminderAsk) async -> (note: Note, line: String) {
        guard var details = note.picture else { return (note, "") }
        let facts = checkedFacts(note)
        guard let day = facts.date?.day ?? ask.onDay else {
            return (note, "No reminder was set: I didn't find a date for it.")
        }
        let kind = facts.date?.kind ?? .date
        let moment = ask.moment(for: day, calendar: calendar)
        let due = DueDate(date: moment, hasTime: true)
        let spelled = DueDateFormat.spelledOut(due, calendar: calendar, locale: locale)
        guard moment > book.now() else {
            return (note, "No reminder was set: \(spelled) (\(ask.whenWords(kind))) has already passed.")
        }
        let access = await reminders.requestAccess()
        guard access == .granted else {
            return (note, "No reminder was set: \(ReminderAccessText.reason(access))")
        }
        let title = reminderTitle(note, facts: facts)
        let draft = ReminderDraft(title: title, due: due, notes: Self.reminderNotes(note, facts: facts))
        let saved: ReminderItem
        do {
            saved = try await reminders.save(draft)
        } catch {
            return (note, "No reminder was set: Reminders could not save it (\(error.localizedDescription)).")
        }
        reminderState.setFocus(saved)
        details.reminder = LinkedReminder(id: saved.id, title: title, due: moment)
        let updated = note.with(picture: details)
        do {
            try book.store.update(updated)
        } catch {
            return (note, "Reminder set for \(spelled), but I couldn't link it to the note (\(error.localizedDescription)).")
        }
        return (updated, "Reminder: \(spelled), \(ask.whenWords(kind)).")
    }

    /// "Uber coupon (code UBER50) - expires Thu, Dec 31"
    private func reminderTitle(_ note: Note, facts: ItemFacts) -> String {
        var title = note.text
        if let code = facts.code { title += " (code \(code.text))" }
        if let date = facts.date {
            let day = DueDateFormat.shortDay(date.day.startDate(in: calendar), calendar: calendar, locale: locale)
            title += " - \(date.kind.label.lowercased()) \(day)"
        }
        return title
    }

    /// The reminder's notes: the line saying which note it belongs to, and the code.
    static func reminderNotes(_ note: Note, facts: ItemFacts) -> String {
        var lines = [belongsLine(note)]
        if let code = facts.code { lines.append("Code: \(code.text)") }
        return lines.joined(separator: "\n")
    }

    static func belongsLine(_ note: Note) -> String {
        "Belongs to the note \"\(note.text)\" saved in Friday with its picture. Ask Friday for \"\(note.text)\" to see it."
    }

    // MARK: Without the model

    /// The answer to "when does it expire?", or "my Uber coupon", "coupons expiring this month",
    /// "delete my Uber coupon". Nil sends the message on.
    func direct(_ raw: String) async -> PictureNoteOutput? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let question = state.dateQuestion, let answer = await answer(question, with: text) {
            return answer
        }
        // "remind me 3 days before it expires" about the picture note just saved or shown.
        if let note = state.noteJustShown, note.picture != nil,
           let ask = ReminderAsk.read(text, today: book.today, dayFirst: dayFirst) {
            if checkedFacts(note).date != nil || ask.onDay != nil {
                let made = await makeReminder(for: note, ask: ask)
                state.show([made.note])
                return PictureNoteOutput(text: made.line, spoken: made.line, cards: [card(made.note)])
            }
            state.setDateQuestion(PictureDateQuestion(noteID: note.id, ask: ask))
            let question = "I can't see an expiry date on it - when does it expire? Say the date and I'll set the reminder."
            return PictureNoteOutput(text: question, spoken: question)
        }
        return findOrDelete(text)
    }

    /// Whether `direct` answers this in code, so it works while the model is unavailable.
    func answersInCode(_ text: String) -> Bool {
        // The answer to "when does it expire?": a date, or Cancel. Anything else is not an answer.
        if state.dateQuestion != nil,
           PhotoWords.isCancel(text) || !PictureNoteFacts.dates(in: text, today: book.today, dayFirst: dayFirst).isEmpty {
            return true
        }
        guard let request = PictureNoteRequest.read(text, today: book.today, firstWeekday: calendar.firstWeekday),
              let notes = try? book.store.all().filter({ $0.picture != nil }), !notes.isEmpty
        else { return false }
        return !matching(request, in: notes).isEmpty || request.answersEmpty
    }

    private func answer(_ question: PictureDateQuestion, with text: String) async -> PictureNoteOutput? {
        state.setDateQuestion(nil)
        if PhotoWords.isCancel(text) {
            return PictureNoteOutput(text: "OK, no reminder. The note is still saved.")
        }
        guard let note = ((try? book.store.all()) ?? []).first(where: { $0.id == question.noteID }),
              var details = note.picture
        else {
            return PictureNoteOutput(text: "That note is no longer saved, so no reminder was set.")
        }
        guard let found = PictureNoteFacts.itemDate(in: text, source: .words, today: note.savedDay, dayFirst: dayFirst) else {
            return nil
        }
        // His answer joins his words, so the date is checked against what he said.
        details.words = details.words.isEmpty ? text : details.words + "\n" + text
        var facts = details.facts
        let kind: ItemDateKind = found.kind != .date ? found.kind
            : (details.kind == "bill" ? .due : ["coupon", "gift card", "warranty"].contains(details.kind ?? "") ? .expires : .date)
        facts.date = FoundDate(day: found.day, kind: kind, phrase: found.phrase, source: .words)
        details.facts = facts
        var updated = note.with(picture: details)
        do {
            try book.store.update(updated)
        } catch {
            return PictureNoteOutput(text: "I couldn't add that date to the note (\(error.localizedDescription)). No reminder was set.")
        }
        let made = await makeReminder(for: updated, ask: question.ask)
        updated = made.note
        state.show([updated])
        let lines = ["\(updated.text): \(kind.label.lowercased()) \(NoteDateText.label(NoteSpan(day: found.day), locale: locale)).", made.line]
        return PictureNoteOutput(text: lines.joined(separator: "\n"), spoken: made.line, cards: [card(updated)])
    }

    private func findOrDelete(_ text: String) -> PictureNoteOutput? {
        guard let request = PictureNoteRequest.read(text, today: book.today, firstWeekday: calendar.firstWeekday),
              let all = try? book.store.all()
        else { return nil }
        let notes = all.filter { $0.picture != nil }
        guard !notes.isEmpty else { return nil }
        let found = matching(request, in: notes)
        if found.isEmpty {
            guard request.answersEmpty, let period = request.period else { return nil }
            let what = request.subject.isEmpty ? "notes with pictures" : "\(request.subject) notes"
            let label = NoteDateText.label(period, locale: locale)
            let wholeMonth = period.first == period.first.firstOfMonth && period.last == period.first.lastOfMonth
            let on = period.isSingleDay ? "on" : wholeMonth || period == NoteSpan.year(period.first.year) ? "in" : "from"
            let text = "No saved \(what) \(request.dateWord) \(on) \(label). I only answer from what you've saved."
            return PictureNoteOutput(text: text, spoken: text)
        }
        if request.delete {
            guard found.count == 1 else {
                state.show(Array(found.prefix(Self.mostListed)))
                var lines = ["More than one saved picture note matches. Which one? Say more of its words:"]
                lines += found.prefix(Self.mostListed).map { "• " + summary($0) }
                return PictureNoteOutput(text: lines.joined(separator: "\n"), cards: found.prefix(Self.mostListed).map { card($0) })
            }
            let note = found[0]
            let pending = PendingNoteDelete(note: note)
            guard state.offer(pending) else {
                return PictureNoteOutput(text: NoteReply.oneAtATime)
            }
            state.show([note])
            let text = NoteReply.confirmDelete(note, book: book)
            return PictureNoteOutput(text: text, spoken: "Delete \(note.text)?", cards: [card(note)], confirmation: pending.id)
        }
        let shown = Array(found.prefix(Self.mostListed))
        state.show(shown)
        if shown.count == 1 {
            let note = shown[0]
            var lines = ["Here's \(note.text), saved \(NoteDateText.label(NoteSpan(day: note.savedDay), locale: locale)):"]
            lines += factLines(checkedFacts(note))
            if let reminder = note.picture?.reminder {
                lines.append("Reminder: \(DueDateFormat.spelledOut(DueDate(date: reminder.due, hasTime: true), calendar: calendar, locale: locale)).")
            }
            return PictureNoteOutput(text: lines.joined(separator: "\n"), spoken: lines[0], cards: [card(note)])
        }
        var lines = ["\(found.count) saved picture notes match, newest first:"]
        lines += shown.map { "• " + summary($0) }
        if found.count > shown.count {
            lines.append("...and \(found.count - shown.count) more.")
        }
        return PictureNoteOutput(text: lines.joined(separator: "\n"), spoken: lines[0], cards: shown.map { card($0) })
    }

    private func matching(_ request: PictureNoteRequest, in notes: [Note]) -> [Note] {
        // Every word must be in the note, and one of them in what names it - its description,
        // kind or his words - so a word that is only somewhere in a receipt's text ("thank") does
        // not bring it back.
        var found = notes.filter { note in
            guard !request.query.isEmpty else { return true }
            let naming = [note.text, note.picture?.kind ?? "", note.picture?.words ?? ""].joined(separator: "\n")
            return NoteMatcher.matches(query: request.query, noteText: note.searchableText)
                && request.query.contains { NoteMatcher.matches(query: [$0], noteText: naming) }
        }
        if let period = request.period {
            found = found.filter { note in checkedFacts(note).date.map { period.contains($0.day) } ?? false }
        }
        return found.sorted { $0.savedAt > $1.savedAt }
    }

    // MARK: Showing

    /// The note's facts, checked again against the text read and his words as stored now.
    func checkedFacts(_ note: Note) -> ItemFacts {
        guard let picture = note.picture else { return ItemFacts() }
        return PictureNoteFacts.checked(picture.facts, picture: picture.recognisedText, words: picture.words,
                                        savedDay: note.savedDay, dayFirst: dayFirst)
    }

    /// "Code: UBER50", "Amount: $10", "Expires: Thursday, December 31, 2026 (read from the picture)".
    func factLines(_ facts: ItemFacts) -> [String] {
        var lines: [String] = []
        if let code = facts.code {
            lines.append("Code: \(code.text)")
        }
        if let amount = facts.amount {
            lines.append("Amount: \(amount.text)")
        }
        if let date = facts.date {
            let from = date.source == .picture ? "read from the picture" : "from your words"
            lines.append("\(date.kind.label): \(NoteDateText.label(NoteSpan(day: date.day), locale: locale)) (\(from): \"\(date.phrase)\")")
        }
        return lines
    }

    /// "Uber coupon - expires Thu, Dec 31, 2026"
    private func summary(_ note: Note) -> String {
        guard let date = checkedFacts(note).date else { return note.text }
        return "\(note.text) - \(date.kind.label.lowercased()) \(NoteDateText.short(NoteSpan(day: date.day), locale: locale))"
    }

    /// The card under a reply that shows this note.
    func card(_ note: Note) -> PictureNoteCard {
        Self.card(note, locale: locale, calendar: calendar)
    }

    static func card(_ note: Note, locale: Locale, calendar: Calendar) -> PictureNoteCard {
        guard let picture = note.picture else {
            return PictureNoteCard(id: note.id, title: note.text, images: [], code: nil, lines: [])
        }
        let facts = PictureNoteFacts.checked(picture.facts, picture: picture.recognisedText, words: picture.words,
                                             savedDay: note.savedDay, dayFirst: PictureNoteFacts.readsDayFirst(locale))
        var lines: [String] = []
        if let date = facts.date {
            lines.append("\(date.kind.label) \(NoteDateText.short(NoteSpan(day: date.day), locale: locale))")
        }
        if let amount = facts.amount {
            lines.append("Amount \(amount.text)")
        }
        if let reminder = picture.reminder {
            let due = DueDate(date: reminder.due, hasTime: true)
            lines.append("Reminder \(DueDateFormat.shortDay(reminder.due, calendar: calendar, locale: locale)) at \(DueDateFormat.timeOfDay(due.date, calendar: calendar, locale: locale))")
        }
        return PictureNoteCard(id: note.id, title: note.text, images: picture.images, code: facts.code?.text, lines: lines)
    }
}

/// "My Uber coupon", "show my Uber coupon", "coupons expiring this month", "delete my Uber coupon":
/// a request about picture notes, read in code. Only a short request is taken, and nothing that
/// names another of Friday's areas.
struct PictureNoteRequest: Equatable {
    var delete = false
    /// The folded words a note must have.
    var query: [String]
    /// The days its date must fall in, for "expiring this month".
    var period: NoteSpan?
    /// "coupon": what was asked for, for "No saved coupon notes expire in December".
    var subject: String
    /// "expire", "are due"
    var dateWord: String
    /// Whether "none" is the answer when nothing matches (an expiry question about saved items),
    /// rather than leaving the message to the rest of Friday.
    var answersEmpty = false

    private static let otherAreas =
        "\\b(?:albums?|whats ?app|sms|text|message|contacts?|number|phone|e-?mail|news|headlines?|medicines?|meds|tablets?|pills?|remind|reminders?|weather)\\b"
    /// Words that only say it is a picture.
    private static let pictureWords: Set<String> = [
        "picture", "photo", "image", "screenshot", "screen", "shot", "pic", "ss", "item", "saved", "code", "detail",
        "info", "information", "one",
    ]

    static func read(_ raw: String, today: NoteDay, firstWeekday: Int) -> PictureNoteRequest? {
        var text = PhotoWords.clean(raw).lowercased()
        guard !text.isEmpty, !PictureNoteFacts.has(otherAreas, text) else { return nil }
        var request = PictureNoteRequest(query: [], subject: "", dateWord: "expire")
        if let range = text.range(of: "^(?:delete|remove|forget|bin|erase|get rid of|throw away)\\s+", options: .regularExpression) {
            request.delete = true
            text.removeSubrange(range)
        } else if let range = text.range(of: "^(?:show(?: me)?|find|get|open|pull up|give me|bring up|where(?:'s| is| are)|what(?:'s| is| are)|which|any|list)\\s+",
                                          options: .regularExpression) {
            text.removeSubrange(range)
        }

        let expiry = PictureNoteFacts.has("\\bexpir\\w*|\\bvalid\\b", text)
        let due = PictureNoteFacts.has("\\bdue\\b", text)
        if expiry || due {
            request.dateWord = expiry ? "expire" : "are due"
            if let found = forwardPeriod(text, today: today, firstWeekday: firstWeekday) {
                request.period = found.0
                text = text.replacingOccurrences(of: found.1, with: " ")
            }
            text = text.replacingOccurrences(of: "\\b(?:expir\\w*|valid(?: till| until)?|due|that|which|will|are|is|soon)\\b",
                                             with: " ", options: .regularExpression)
        }
        let words = text.split(separator: " ")
        guard words.count <= 6 else { return nil }
        request.query = NoteMatcher.queryWords(text).filter { !pictureWords.contains($0) }
        request.subject = request.query.joined(separator: " ")
        guard !request.query.isEmpty || request.period != nil else { return nil }
        // "What's due this month" with nothing else is a question for Reminders.
        if request.query.isEmpty && !expiry { return nil }
        request.answersEmpty = request.period != nil && expiry
        return request
    }

    /// "this month", "next week", "today", "in December", "soon": days still to come.
    static func forwardPeriod(_ text: String, today: NoteDay, firstWeekday: Int) -> (NoteSpan, String)? {
        func found(_ pattern: String) -> String? {
            text.range(of: pattern, options: .regularExpression).map { String(text[$0]) }
        }
        if let phrase = found("\\b(?:this|the) month\\b") { return (NoteSpan.month(of: today), phrase) }
        if let phrase = found("\\bnext month\\b") {
            let next = today.lastOfMonth.adding(days: 1)
            return (NoteSpan.month(of: next), phrase)
        }
        if let phrase = found("\\bthis week\\b") {
            let back = (today.weekday - firstWeekday + 7) % 7
            let start = today.adding(days: -back)
            return (NoteSpan(first: start, last: start.adding(days: 6)), phrase)
        }
        if let phrase = found("\\bnext week\\b") {
            let back = (today.weekday - firstWeekday + 7) % 7
            let start = today.adding(days: 7 - back)
            return (NoteSpan(first: start, last: start.adding(days: 6)), phrase)
        }
        if let phrase = found("\\bthis year\\b") { return (NoteSpan.year(today.year), phrase) }
        if let phrase = found("\\btoday\\b") { return (NoteSpan(day: today), phrase) }
        if let phrase = found("\\btomorrow\\b") { return (NoteSpan(day: today.adding(days: 1)), phrase) }
        if let phrase = found("\\bsoon\\b") { return (NoteSpan(first: today, last: today.adding(days: 14)), phrase) }
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                      "october", "november", "december"]
        for (index, name) in months.enumerated() {
            if let phrase = found("\\b(?:in |by |before )?\(name)\\b") {
                let year = index + 1 >= today.month ? today.year : today.year + 1
                return (NoteSpan.month(of: NoteDay(year: year, month: index + 1, day: 1)!), phrase)
            }
        }
        return nil
    }
}

/// How a message sent with pictures, or in answer about them, is read: an album named, or a note.
enum PictureNoteWords {
    private static let pronouns = "(?:all (?:of )?)?(?:it|this|that|these|those|them|both|both of them|this one|that one|the pictures?|the screenshots?|the photos?)"
    private static let nouns = "(?:photo|picture|pic|image|screen ?shot|ss)s?"

    /// "Save it to Receipts", "put these in the Goa album", "add to my Trip album": an album is named.
    /// "Save it to my notes" names none.
    static func namesAlbum(_ raw: String) -> Bool {
        let text = PhotoWords.clean(raw)
        let lower = text.lowercased()
        if PictureNoteFacts.has("\\balbums?\\b", lower) { return true }
        let pattern = "^(?:put|add|save|file|place|drop|move|copy|keep|store)(?:\\s+\(pronouns))?(?:\\s+\(nouns))?\\s+(?:to|into|onto|in)\\s+(.+)$"
        guard let found = PictureNoteFacts.matches(pattern, in: text, caseInsensitive: true).first,
              let target = found.groups[1]
        else { return false }
        return PhotoWords.albumTitle(target) != nil
    }

    /// Words that ask for a note: what is in the picture, a reminder, an expiry, a code or a bill.
    static func wantsNote(_ raw: String) -> Bool {
        let lower = PhotoWords.clean(raw).lowercased()
        return PhotoWords.asksToRead(lower)
            || PictureNoteFacts.has("\\b(?:notes?|remind|reminder|expir\\w*|valid|coupons?|vouchers?|promo|codes?|bills?|tickets?|receipts?|due|warranty|gift card)\\b", lower)
    }

    /// "Save this picture as a note, or to an album?" - asked when pictures come with no words.
    static func noteOrAlbum(_ count: Int) -> String {
        let these = count == 1 ? "this picture" : "these \(count) pictures"
        return "Save \(these) as a note, or to an album? Say \"save it\" - with a reminder if you want one - or an album name."
    }
}