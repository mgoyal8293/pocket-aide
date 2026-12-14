import Foundation

/// Everything Friday does with contacts, in code: save from what the owner said, find, answer "what's
/// Rahul's number?", add a detail to the contact last talked about, Undo, and the questions asked
/// along the way. Every reply is built from what Contacts returned; nothing is the model's words.
///
/// A contact is created at once, with no Yes to tap first: the reply's card shows every field
/// saved, with Undo (which deletes that contact by its identifier) and Edit.
struct ContactDesk {
    let store: any ContactStore
    let state: ContactConversationState

    static let settingsPath = "Settings > Privacy & Security > Contacts > Friday"
    /// The most contacts one reply lists.
    static let largestList = 8

    // MARK: Handled without the model

    /// A contact request read in code: the answer to the question just asked, a save, "what's
    /// Rahul's number?", a find, or "add his email too". Nil sends the message on.
    func direct(_ text: String) async -> ContactOutput? {
        if let prompt = state.prompt {
            if ContactWords.isCancel(text) {
                state.setPrompt(nil)
                return ContactOutput(text: "Cancelled. Nothing was saved to Contacts.")
            }
            if let answered = await answer(prompt, with: text) {
                return answered
            }
            // Not an answer: the question is dropped and the message read as a new request.
            state.setPrompt(nil)
        }
        if let birthday = await birthday(text) {
            return birthday
        }
        if let calling = callRequest(text) {
            return calling
        }
        guard let request = command(text) else { return nil }
        switch request {
        case .save(let parse):
            return await save(parse, said: text)
        case .ask(let query, let field):
            return await ask(query, field: field)
        case .find(let query, let explicit):
            // A bare "find X" is answered here only when a contact matches; "find a pharmacy"
            // goes on to the rest of Friday, and never raises the Contacts alert.
            guard explicit || !looseMatches(query).isEmpty else { return nil }
            return await find(query)
        case .addDetail(let field, let value):
            guard let focus = state.focus else { return nil }
            return await addDetail(field, value: value, to: focus.id, said: text)
        }
    }

    /// "when is bhaiya's birthday": Friday keeps no birthdays, so it says so plainly - never a
    /// date from nowhere.
    private func birthday(_ raw: String) async -> ContactOutput? {
        let text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " ?.!")).replacingOccurrences(of: "\u{2019}", with: "'")
        guard let regex = try? NSRegularExpression(pattern: "^(?:when(?:'s| is) |what(?:'s| is) |tell me )?(?:my )?([\\p{L} ]+?)(?:'s|s')? (?:birthday|bday|b'day|date of birth)$", options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        let who = String(text[range]).trimmingCharacters(in: .whitespaces)
        guard !who.isEmpty, !["my", "your", "the", "his", "her", "whose", "whos"].contains(who.lowercased()) else { return nil }
        let found = ContactMatcher.matches(who, in: (try? store.all()) ?? [])
        let line = found.first.map { "\($0.name)'s birthday isn't saved, so I don't know it. Tell me the date and I can set a yearly reminder." }
            ?? "No contact named \(who), and no birthday saved for them, so I don't know it."
        return ContactOutput(text: line, spoken: line)
    }

    /// "call rocky": Friday cannot place a call, so it shows the closest contacts - names that sound
    /// alike too, since speech mishears them - and asks which, with the number to tap.
    private func callRequest(_ raw: String) -> ContactOutput? {
        let text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " ?.!"))
        guard let regex = try? NSRegularExpression(pattern: "^(?:please )?(?:call|ring|phone|dial) ([\\p{L}]+(?: [\\p{L}]+)?)$", options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        let who = String(text[range])
        let all = (try? store.all()) ?? []
        var found = ContactMatcher.matches(who, in: all)
        let spoken = who.lowercased()
        let alike = all.filter { contact in
            !found.contains(where: { $0.id == contact.id })
                && contact.givenName.count >= 3
                && (ReminderMatcher.distance(contact.givenName.lowercased(), spoken) <= 2
                    || Self.soundKey(contact.givenName) == Self.soundKey(spoken))
        }
        found += alike
        guard !found.isEmpty, found.contains(where: { !$0.phones.isEmpty }) else { return nil }
        if found.count == 1 {
            state.setFocus(found[0])
            let line = "I can't place calls, so tap the number below to call \(found[0].name)."
            return ContactOutput(text: line, spoken: line, cards: [Self.card(found[0], said: nil)])
        }
        let names = found.prefix(Self.largestList).map(\.name)
        let line = "I can't place calls. Did you mean " + names.dropLast().joined(separator: ", ") + " or " + (names.last ?? "") + "? Tap the right number below."
        return ContactOutput(text: line, spoken: line, cards: found.prefix(Self.largestList).map { Self.card($0, said: nil) })
    }

    /// How a name sounds, roughly: its first letter, then its consonants with c, k and q alike and
    /// repeats folded ("Rocky" and "Raki" are both "rk").
    static func soundKey(_ name: String) -> String {
        let letters = Array(name.lowercased().filter(\.isLetter))
        guard let first = letters.first else { return "" }
        var key = String(first == "c" || first == "q" ? "k" : first)
        for letter in letters.dropFirst() {
            guard !"aeiouyhw".contains(letter) else { continue }
            let mapped: Character = "ckq".contains(letter) ? "k" : ("sz".contains(letter) ? "s" : letter)
            if key.last != mapped { key.append(mapped) }
        }
        return key
    }

    /// Whether `direct` answers this in code, so it works while the model is unavailable.
    func answersInCode(_ text: String) -> Bool {
        state.prompt != nil || command(text) != nil
    }

    /// The request, unless it plainly belongs to another area ("what is the number of tablets
    /// left?") or needs a contact talked about first.
    private func command(_ text: String) -> ContactCommand? {
        guard let command = ContactWords.command(text) else { return nil }
        switch command {
        case .save:
            return command
        case .ask:
            return ToolRouter.namesOtherArea(text) ? nil : command
        case .find(let query, let explicit):
            if ToolRouter.namesOtherArea(text) { return nil }
            return explicit || !looseMatches(query).isEmpty ? command : nil
        case .addDetail:
            return state.focus == nil ? nil : command
        }
    }

    /// Contacts matching a bare "find X", read only when access was already given (never asked
    /// for here).
    private func looseMatches(_ query: String) -> [SavedContact] {
        guard store.access().canRead, let all = try? store.all() else { return [] }
        return ContactMatcher.matches(query, in: all)
    }

    private func answer(_ prompt: ContactPrompt, with text: String) async -> ContactOutput? {
        // A new request is never taken for an answer.
        if ToolRouter.namesOtherArea(text) || FastPath.noteBody(text) != nil {
            return nil
        }
        if let command = ContactWords.command(text), case .save = command {
            return nil
        }
        switch prompt {
        case .name(var parse, let said):
            let name = Self.nameAnswer(text)
            guard ContactWords.isName(name) else { return nil }
            parse.name = name
            return await save(parse, said: said + "\n" + text)
        case .number(var parse, let said):
            let phones = ContactWords.phones(in: text)
            let emails = ContactWords.emails(in: text)
            guard !phones.isEmpty || !emails.isEmpty else { return nil }
            parse.phones += phones
            parse.emails += emails
            return await save(parse, said: said + "\n" + text)
        case .detail(let field, let id, let said):
            guard let value = ContactWords.value(of: field, in: text) else { return nil }
            if field == .company || field == .note, text.split(separator: " ").count > 8 {
                return nil
            }
            return await addDetail(field, value: value, to: id, said: said + "\n" + text)
        }
    }

    /// "Rahul", "it's Rahul Sharma", "save it as Rahul".
    private static func nameAnswer(_ raw: String) -> String {
        var text = ContactWords.clean(raw)
        for prefix in ["save it as ", "save as ", "call it ", "it's ", "its ", "it is ", "the name is ", "name is ",
                       "his name is ", "her name is ", "their name is ", "as ", "under "]
        where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        return ContactWords.clean(text)
    }

    // MARK: Save

    /// Creates the contact at once. Any field not in his own words is left out and said so; a
    /// missing name or number is asked for.
    func save(_ parse: ContactParse, said: String) async -> ContactOutput {
        var parse = parse
        var leftOut: [String] = []
        if let name = parse.name, !ContactCheck.nameAppears(name, in: said) || !ContactWords.isName(name) {
            leftOut.append(name)
            parse.name = nil
        }
        leftOut += parse.phones.filter { !ContactCheck.phoneAppears($0, in: said) }
        parse.phones = parse.phones.filter { ContactCheck.phoneAppears($0, in: said) }
        leftOut += parse.emails.filter { !ContactCheck.emailAppears($0, in: said) }
        parse.emails = parse.emails.filter { ContactCheck.emailAppears($0, in: said) }
        if !parse.company.isEmpty, !ContactCheck.wordsAppear(parse.company, in: said) {
            leftOut.append(parse.company)
            parse.company = ""
        }
        if !parse.note.isEmpty, !ContactCheck.wordsAppear(parse.note, in: said) {
            leftOut.append(parse.note)
            parse.note = ""
        }

        guard let draft = parse.draft else {
            state.setPrompt(.name(parse, said: said))
            let what = parse.phones.first ?? parse.emails.first
            let question = what.map { "What name should I save \($0) under?" } ?? "What is the contact's name?"
            return ContactOutput(text: question, spoken: question)
        }
        guard !draft.phones.isEmpty || !draft.emails.isEmpty else {
            state.setPrompt(.number(parse, said: said))
            let question = "What is \(draft.name)'s number?"
            return ContactOutput(text: question, spoken: question)
        }
        state.setPrompt(nil)
        if let problem = await accessProblem() {
            return problem
        }

        if let existing = duplicate(of: draft) {
            state.setFocus(existing)
            let text = "\(existing.name) is already in your Contacts with that number, so nothing was added."
            return ContactOutput(text: text, spoken: text, cards: [Self.card(existing, said: said)])
        }

        let saved: SavedContact
        do {
            saved = try store.add(draft)
        } catch {
            let text = "I couldn't save \(draft.name) to Contacts (\(error.localizedDescription)). Nothing was saved."
            return ContactOutput(text: text, spoken: text)
        }
        state.setFocus(saved)
        let token = state.offerUndo(.created(id: saved.id, name: saved.name))
        var text = "Saved \(saved.name) to your Contacts."
        if !leftOut.isEmpty {
            text += "\n\nLeft out " + leftOut.map { "\"\($0)\"" }.joined(separator: ", ") + ": not in what you said."
        }
        return ContactOutput(text: text, spoken: "Saved \(saved.name) to your Contacts.",
                             cards: [Self.card(saved, said: said)], undo: token)
    }

    /// A contact with the same name that already has one of these numbers or emails.
    private func duplicate(of draft: ContactDraft) -> SavedContact? {
        let digits = Set(draft.phones.map(ContactNumber.digits))
        let emails = Set(draft.emails.map { $0.lowercased() })
        return ((try? store.all()) ?? []).first { contact in
            contact.name.caseInsensitiveCompare(draft.name) == .orderedSame
                && (contact.phones.contains { digits.contains(ContactNumber.digits($0.number)) }
                    || contact.emails.contains { emails.contains($0.lowercased()) })
        }
    }

    // MARK: Add a detail

    /// Adds a number, email, company or note to a contact ("add his email too"). Asked for when
    /// not said; never taken from anywhere but his words.
    func addDetail(_ field: ContactField, value: String?, to id: String, said: String) async -> ContactOutput {
        if let problem = await accessProblem() {
            return problem
        }
        let contact: SavedContact
        do {
            guard let found = try store.contact(id: id) else {
                state.setPrompt(nil)
                return ContactOutput(text: "That contact is no longer in your Contacts, so nothing was changed.")
            }
            contact = found
        } catch {
            return ContactOutput(text: Self.unreadable(error))
        }
        guard let value, Self.appears(value, as: field, in: said) else {
            state.setPrompt(.detail(field, contactID: id, said: said))
            state.setFocus(contact)
            let question = Self.question(field, name: contact.name)
            return ContactOutput(text: question, spoken: question)
        }
        state.setPrompt(nil)
        var changed = contact
        switch field {
        case .phone:
            let digits = ContactNumber.digits(value)
            guard !contact.phones.contains(where: { ContactNumber.digits($0.number) == digits }) else {
                return already(contact, "that number", said: said)
            }
            changed.phones.append(ContactPhone(ContactNumber.stored(value), label: "mobile"))
        case .email:
            guard !contact.emails.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) else {
                return already(contact, "that email", said: said)
            }
            changed.emails.append(value)
        case .company:
            changed.company = value
        case .note:
            changed.note = contact.note.isEmpty ? value : contact.note + ", " + value
        }
        let saved: SavedContact
        do {
            saved = try store.update(changed)
        } catch {
            let text = "I couldn't change \(contact.name) in Contacts (\(error.localizedDescription)). Nothing was changed. Tap Edit to change it yourself."
            return ContactOutput(text: text, spoken: "I couldn't change \(contact.name) in Contacts.",
                                 cards: [Self.card(contact, said: nil)])
        }
        state.setFocus(saved)
        let token = state.offerUndo(.changed(before: contact))
        let text = "Added \(Self.label(field)) to \(saved.name): \(value)."
        let spoken = field == .phone ? "Added the number \(ContactNumber.spoken(value)) to \(saved.name)." : text
        return ContactOutput(text: text, spoken: spoken, cards: [Self.card(saved, said: said)], undo: token)
    }

    private func already(_ contact: SavedContact, _ what: String, said: String) -> ContactOutput {
        state.setFocus(contact)
        let text = "\(contact.name) already has \(what), so nothing was changed."
        return ContactOutput(text: text, spoken: text, cards: [Self.card(contact, said: said)])
    }

    private static func appears(_ value: String, as field: ContactField, in said: String) -> Bool {
        switch field {
        case .phone: return ContactCheck.phoneAppears(value, in: said)
        case .email: return ContactCheck.emailAppears(value, in: said)
        case .company, .note: return ContactCheck.wordsAppear(value, in: said)
        }
    }

    private static func question(_ field: ContactField, name: String) -> String {
        switch field {
        case .phone: return "What is the number to add for \(name)?"
        case .email: return "What is \(name)'s email?"
        case .company: return "Which company is \(name) with?"
        case .note: return "What note should I add for \(name)?"
        }
    }

    private static func label(_ field: ContactField) -> String {
        switch field {
        case .phone: return "a number"
        case .email: return "an email"
        case .company: return "the company"
        case .note: return "a note"
        }
    }

    // MARK: Find

    /// "What's Rahul's number?": the number, spoken digit by digit; several matches are listed.
    func ask(_ query: String, field: ContactField) async -> ContactOutput {
        state.setPrompt(nil)
        if let problem = await accessProblem() {
            return problem
        }
        let all: [SavedContact]
        do {
            all = try store.all()
        } catch {
            return ContactOutput(text: Self.unreadable(error))
        }
        let matches = ContactMatcher.matches(query, in: all)
        guard !matches.isEmpty else { return noMatch(query, visible: all) }
        let wantsEmail = field == .email
        let having = matches.filter { wantsEmail ? !$0.emails.isEmpty : !$0.phones.isEmpty }
        let what = wantsEmail ? "email" : "phone number"
        guard !having.isEmpty else {
            if matches.count == 1 { state.setFocus(matches[0]) }
            let text = matches.count == 1
                ? "\(matches[0].name) has no \(what) saved."
                : "None of the \(matches.count) contacts matching \"\(query)\" has a \(what) saved."
            return ContactOutput(text: text, spoken: text, cards: matches.prefix(Self.largestList).map { Self.card($0, said: nil) })
        }
        guard having.count == 1 else {
            return list(having, query: query, visible: all)
        }
        let contact = having[0]
        state.setFocus(contact)
        let text: String
        let spoken: String
        if wantsEmail {
            let emails = Self.joined(contact.emails)
            text = "\(contact.name)'s email\(contact.emails.count == 1 ? " is" : "s are") \(emails)."
            spoken = text
        } else {
            let one = contact.phones.count == 1
            text = "\(contact.name)'s number\(one ? " is" : "s are") "
                + Self.joined(contact.phones.map { Self.phoneText($0, labelled: !one) }) + "."
            let readOut = contact.phones.map { phone -> String in
                let digits = ContactNumber.spoken(phone.number)
                guard !one, let label = phone.label else { return digits }
                return "\(digits) (\(label))"
            }
            spoken = "\(contact.name)'s number\(one ? " is" : "s are") " + Self.joined(readOut) + "."
        }
        return ContactOutput(text: text, spoken: spoken, cards: [Self.card(contact, said: nil)])
    }

    /// "Find the plumber": every contact whose name, company or note holds the words.
    func find(_ query: String) async -> ContactOutput {
        state.setPrompt(nil)
        if let problem = await accessProblem() {
            return problem
        }
        let all: [SavedContact]
        do {
            all = try store.all()
        } catch {
            return ContactOutput(text: Self.unreadable(error))
        }
        let matches = ContactMatcher.matches(query, in: all)
        guard !matches.isEmpty else { return noMatch(query, visible: all) }
        return list(matches, query: query, visible: all)
    }

    private func list(_ matches: [SavedContact], query: String, visible: [SavedContact]) -> ContactOutput {
        if matches.count == 1 { state.setFocus(matches[0]) }
        let count = "\(matches.count) contact\(matches.count == 1 ? " matches" : "s match") \"\(query)\""
        var lines = [count + ":"]
        for contact in matches.prefix(Self.largestList) {
            var line = "• \(contact.name)"
            if let phone = contact.phones.first { line += " - \(phone.number)" }
            let extra = [contact.company, contact.note].filter { !$0.isEmpty }.joined(separator: ", ")
            if !extra.isEmpty { line += " (\(extra))" }
            lines.append(line)
        }
        if matches.count > Self.largestList {
            lines.append("...and \(matches.count - Self.largestList) more. Say more of the name to narrow it.")
        }
        if store.access() == .limited {
            lines.append("")
            lines.append(Self.limitedLine(visible))
        }
        return ContactOutput(text: lines.joined(separator: "\n"), spoken: count.replacingOccurrences(of: "\"", with: "") + ".",
                             cards: matches.prefix(Self.largestList).map { Self.card($0, said: nil) })
    }

    private func noMatch(_ query: String, visible: [SavedContact]) -> ContactOutput {
        let line = "No contact matches \"\(query)\"."
        guard store.access() == .limited else {
            return ContactOutput(text: line, spoken: line)
        }
        return ContactOutput(text: line + "\n\n" + Self.limitedLine(visible), spoken: line)
    }

    /// With limited access: which contacts Friday can see, and how to share more.
    static func limitedLine(_ visible: [SavedContact]) -> String {
        let count = visible.count
        var line = "Friday can see only the \(count) contact\(count == 1 ? "" : "s") you shared with it"
        if count > 0 && count <= 5 {
            line += ": " + visible.map(\.name).joined(separator: ", ")
        }
        return line + ". To share more, go to \(settingsPath) and tap Edit Selected Contacts, or choose Full Access."
    }

    // MARK: Undo

    /// Undo under a saved contact deletes it by its identifier; under an added detail, puts the
    /// contact back as it was. Only changes Friday made can be undone.
    func undo(_ token: UUID) -> String {
        guard let undo = state.takeUndo(token) else {
            return "That was already undone."
        }
        switch undo {
        case .created(let id, let name):
            do {
                try store.delete(id: id)
            } catch ContactStoreError.notFound {
                return "\(name) is no longer in your Contacts, so nothing was changed."
            } catch {
                return "I couldn't undo that (\(error.localizedDescription)). \(name) is still in your Contacts."
            }
            if state.focus?.id == id {
                state.setFocus(nil)
            }
            return "Undone: \(name) was deleted from your Contacts."
        case .changed(let before):
            do {
                let restored = try store.update(before)
                state.setFocus(restored)
            } catch {
                return "I couldn't undo that (\(error.localizedDescription))."
            }
            return "Undone: \(before.name) is back as it was."
        }
    }

    // MARK: Access

    /// Nil when Contacts can be used; otherwise the reply saying why not and how to allow it.
    /// iOS asks the first time, with the usage description as its one sentence why.
    func accessProblem() async -> ContactOutput? {
        var access = store.access()
        if access == .notDetermined {
            access = await store.requestAccess()
            if access == .notDetermined {
                // iOS's question was not answered in time.
                let text = "The Contacts permission question took too long to answer, so nothing was changed. Please try again."
                return ContactOutput(text: text, spoken: text)
            }
        }
        switch access {
        case .full, .limited:
            return nil
        case .restricted:
            let text = "Contacts access is restricted on this iPhone (by Screen Time or a profile), so Friday can't use your contacts."
            return ContactOutput(text: text, spoken: text)
        case .denied, .notDetermined:
            let text = "Friday isn't allowed to use your contacts. To allow it, go to \(Self.settingsPath) and choose Full Access."
            return ContactOutput(text: text, spoken: "Friday isn't allowed to use your contacts.")
        }
    }

    // MARK: Text

    /// The card under a reply: every field saved. A number is shown as he said it when it was
    /// said in this conversation, otherwise as Contacts holds it.
    static func card(_ contact: SavedContact, said: String?) -> ContactCard {
        var fields = [ContactCard.Field(label: "Name", value: contact.name)]
        for phone in contact.phones {
            let shown = said.flatMap { ContactCheck.spokenForm(phone.number, in: $0) } ?? phone.number
            fields.append(.init(label: phone.label.map { "Phone (\($0))" } ?? "Phone", value: shown))
        }
        fields += contact.emails.map { .init(label: "Email", value: $0) }
        if !contact.company.isEmpty {
            fields.append(.init(label: "Company", value: contact.company))
        }
        if !contact.note.isEmpty {
            fields.append(.init(label: "Note (job title)", value: contact.note))
        }
        return ContactCard(id: contact.id, name: contact.name, fields: fields, phones: contact.phones)
    }

    private static func phoneText(_ phone: ContactPhone, labelled: Bool) -> String {
        guard labelled, let label = phone.label else { return phone.number }
        return "\(phone.number) (\(label))"
    }

    private static func joined(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    private static func unreadable(_ error: Error) -> String {
        "I couldn't read your contacts (\(error.localizedDescription))."
    }
}
