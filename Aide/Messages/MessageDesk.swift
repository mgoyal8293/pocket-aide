import Foundation

/// A message ready to open: WhatsApp's click-to-chat link, or the message composer, with the
/// owner's words filled in. Nothing is sent from Friday; he taps send in WhatsApp or the composer.
struct MessageSend: Identifiable, Equatable, Sendable {
    let id: UUID
    let channel: MessageChannel
    let name: String
    /// The number as Contacts holds it, for the composer.
    let number: String
    /// The wa.me link, for WhatsApp.
    let link: URL?
    /// His words, exactly as said.
    let text: String

    init(id: UUID = UUID(), channel: MessageChannel, name: String, number: String, link: URL?, text: String) {
        self.id = id
        self.channel = channel
        self.name = name
        self.number = number
        self.link = link
        self.text = text
    }
}

/// One tappable answer to "Which Rahul?" or "Which number?".
struct MessageChoice: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
}

/// A message reply built in code: what is shown and spoken, the choices to tap, and the message to
/// open once it is shown.
struct MessageOutput: Equatable, Sendable {
    var text: String
    var spoken: String?
    var choices: [MessageChoice] = []
    var send: MessageSend?
}

/// A contact and the one number to use.
struct MessageRecipient: Equatable, Sendable {
    let contact: SavedContact
    let phone: ContactPhone
}

struct MessageOption: Equatable, Sendable {
    let choice: MessageChoice
    let recipient: MessageRecipient
}

/// The question Friday asked about a message and is waiting for the answer to.
enum MessagePrompt: Equatable, Sendable {
    /// Several contacts, or several numbers: which one. `words` nil when not said yet.
    case choose([MessageOption], MessageChannel, words: String?)
    /// Who is known; what to say is not.
    case words(MessageChannel, MessageRecipient)
    /// A draft he asked to have written nicely, shown first; "ok" opens it.
    case draft(MessageChannel, MessageRecipient, words: String)
}

/// The message last opened, for "send it to Priya too".
struct LastMessage: Equatable, Sendable {
    let channel: MessageChannel
    let name: String
    let text: String
}

/// What the conversation remembers about messages, kept in code.
final class MessageConversationState: @unchecked Sendable {
    private let lock = NSLock()
    private var _prompt: MessagePrompt?
    private var _last: LastMessage?
    private var _message = ""
    private var _turn: MessageOutput?

    init() {}

    var prompt: MessagePrompt? {
        lock.lock(); defer { lock.unlock() }
        return _prompt
    }

    func setPrompt(_ prompt: MessagePrompt?) {
        lock.lock(); defer { lock.unlock() }
        _prompt = prompt
    }

    var last: LastMessage? {
        lock.lock(); defer { lock.unlock() }
        return _last
    }

    func setLast(_ last: LastMessage?) {
        lock.lock(); defer { lock.unlock() }
        _last = last
    }

    /// The owner's message this turn: the model's tool may send only words found in it.
    var message: String {
        lock.lock(); defer { lock.unlock() }
        return _message
    }

    func beginTurn(message: String) {
        lock.lock(); defer { lock.unlock() }
        _message = message
        _turn = nil
    }

    func noteTurn(_ output: MessageOutput) {
        lock.lock(); defer { lock.unlock() }
        _turn = output
    }

    func takeTurn() -> MessageOutput? {
        lock.lock(); defer { lock.unlock() }
        let turn = _turn
        _turn = nil
        return turn
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        _prompt = nil
        _last = nil
        _message = ""
        _turn = nil
    }
}

/// Which apps can take a message on this iPhone. The app asks iOS; tests say.
protocol MessageApps: Sendable {
    @MainActor func whatsAppInstalled() -> Bool
    @MainActor func canSendText() -> Bool
}

/// Both available: the default, so tests never touch the phone.
struct EveryMessageApp: MessageApps {
    var whatsApp = true
    var text = true

    func whatsAppInstalled() -> Bool { whatsApp }
    func canSendText() -> Bool { text }
}

/// "WhatsApp Rahul I'm running late", "text mom I'll call later": the contact is found with the
/// contacts lookup, and WhatsApp or the message composer is opened with his words, exactly as he
/// said them, filled in. Several matches or numbers are asked about with tappable choices. Nothing
/// reads his messages, and nothing is sent without his own tap.
struct MessageDesk {
    let store: any ContactStore
    let contactState: ContactConversationState
    let state: MessageConversationState
    let apps: any MessageApps
    /// The phone's region ("IN", "US"), whose country code a number saved without one takes.
    let region: String?
    /// The text of the note his words name ("the wifi note"), for sending a saved thing.
    var noteText: (@Sendable (String) -> String?)? = nil

    /// The most choices one question offers.
    static let largestChoice = 8

    // MARK: Handled without the model

    /// A send request read in code, or the answer to the question just asked. Nil sends the
    /// message on.
    func direct(_ text: String) async -> MessageOutput? {
        if let prompt = state.prompt {
            if ContactWords.isCancel(text) {
                state.setPrompt(nil)
                return MessageOutput(text: "Cancelled. Nothing was sent.")
            }
            if MessageWords.command(text) == nil, let answered = await answer(prompt, with: text) {
                return answered
            }
            // "4 pm" while "Which Neha?" waits: the question still needs its answer.
            if case .choose(let options, _, _) = prompt, MessageWords.command(text) == nil,
               text.split(separator: " ").count <= 3, followUp(text) == nil {
                let question = "I still need to know which one to send it to - tap one below, or say cancel."
                return MessageOutput(text: question, spoken: question, choices: options.map(\.choice))
            }
            // Not an answer: the question is dropped and the message read as a new request.
            state.setPrompt(nil)
        }
        if let followed = await followUpOutput(text) {
            return followed
        }
        if let drafted = await rewriteRequest(text) {
            return drafted
        }
        guard let command = MessageWords.command(text) else { return nil }
        switch command {
        case .send(let channel, let who, let rest):
            return await send(channel, who: who, rest: rest)
        case .again(let channel, let who):
            guard let last = state.last else { return nil }
            return await deliver(channel ?? last.channel, who: who, words: last.text)
        }
    }

    /// "send his number to Neha on whatsapp", "send the wifi note to neha", "not that neha, neha
    /// office", "did it go?": a message built from what was just shown or sent.
    enum FollowUp: Equatable {
        case shareNumber(to: String, channel: MessageChannel)
        case shareNote(String, to: String, channel: MessageChannel)
        case retarget(String)
        case didItGo
    }

    func followUp(_ raw: String) -> FollowUp? {
        let text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!?")).replacingOccurrences(of: "\u{2019}", with: "'")
        func groups(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
        func channel(_ word: String) -> MessageChannel {
            word.lowercased().replacingOccurrences(of: " ", with: "").hasPrefix("whatsapp") ? .whatsApp : .messages
        }
        if let found = groups("^(?:please )?send (?:his|her|their|the) (?:number|contact|details|phone number) to (.+?)(?: on (whats ?app|text|sms|messages))?$") {
            return .shareNumber(to: found[0], channel: found[1].isEmpty ? .whatsApp : channel(found[1]))
        }
        if let found = groups("^(?:please )?send (?:the |my )?(.+?) note to (.+?)(?: on (whats ?app|text|sms|messages))?$") {
            return .shareNote(found[0], to: found[1], channel: found[2].isEmpty ? .whatsApp : channel(found[2]))
        }
        if state.last != nil, let found = groups("^(?:no,? |sorry,? )?not (?:that|this) [^,]+?,\\s*(?:i meant |i mean |send it to |to )?(.+)$") {
            return .retarget(found[0])
        }
        if state.last != nil, groups("^(?:did|has|was|is) (?:it|that|the message|my message|the msg) (?:go|gone|sent|send|deliver|delivered|reach|reached|through)") != nil {
            return .didItGo
        }
        return nil
    }

    private func followUpOutput(_ text: String) async -> MessageOutput? {
        guard let followUp = followUp(text) else { return nil }
        switch followUp {
        case .shareNumber(let who, let channel):
            guard let focus = contactState.focus, let phone = focus.phones.first else { return nil }
            return await deliver(channel, who: who, words: "\(focus.name): \(phone.number)")
        case .shareNote(let words, let who, let channel):
            guard let body = noteText?(words) else { return nil }
            return await deliver(channel, who: who, words: body)
        case .retarget(let who):
            guard let last = state.last else { return nil }
            return await deliver(last.channel, who: who, words: last.text)
        case .didItGo:
            guard let last = state.last else { return nil }
            let line = last.channel == .whatsApp
                ? "I can't see whether it went - WhatsApp doesn't tell Friday. Check the chat with \(last.name) in WhatsApp."
                : "I can't see whether it went - if you closed the composer without tapping Send, it wasn't sent. Check Messages to be sure."
            return MessageOutput(text: line, spoken: line)
        }
    }

    /// "tell boss I'm sick, write it nicely": a polite draft of his words is shown first, and
    /// nothing opens until he says ok. Only a greeting and a thank-you are added; his words stay.
    private func rewriteRequest(_ raw: String) async -> MessageOutput? {
        let text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!")).replacingOccurrences(of: "\u{2019}", with: "'")
        guard let regex = try? NSRegularExpression(pattern: "^(?:please )?(tell|message|text|msg|whats ?app) ([\\p{L}]+) (.+?),? (?:and )?(?:write|say|put|make|word) (?:it|this|that) (?:nicely|politely|properly|formally|better|nice)$", options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let verbRange = Range(match.range(at: 1), in: text),
              let whoRange = Range(match.range(at: 2), in: text),
              let wordsRange = Range(match.range(at: 3), in: text)
        else { return nil }
        let channel: MessageChannel = text[verbRange].lowercased().hasPrefix("whats") ? .whatsApp : .messages
        let who = String(text[whoRange])
        var words = String(text[wordsRange]).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        words = words.replacingOccurrences(of: "^I'm ", with: "I am ", options: [.regularExpression, .caseInsensitive])
        // Only a greeting and a thank-you are added; nothing he did not say.
        let draft = "Hello, \(words). Thank you."
        let found = await ContactLookup(store: store).contacts(named: who).matches.filter { !$0.phones.isEmpty }
        guard found.count == 1, let phone = found[0].phones.first else { return nil }
        let recipient = MessageRecipient(contact: found[0], phone: phone)
        state.setPrompt(.draft(channel, recipient, words: draft))
        let line = "Here's a draft for \(found[0].name):\n\"\(draft)\"\nSay ok to open it in \(channel.appName) - you tap Send - or tell me what to change."
        return MessageOutput(text: line, spoken: "Here's a draft for \(found[0].name). Say ok to open it.")
    }

    /// Whether `direct` answers this in code, so it works while the model is unavailable.
    func answersInCode(_ text: String) -> Bool {
        if state.prompt != nil { return true }
        if followUp(text) != nil { return true }
        switch MessageWords.command(text) {
        case .send: return true
        case .again: return state.last != nil
        case nil: return false
        }
    }

    private func send(_ channel: MessageChannel, who: String?, rest: String) async -> MessageOutput {
        if let who {
            return await deliver(channel, who: who, words: MessageWords.verbatim(rest))
        }
        if let problem = await accessProblem() {
            return problem
        }
        let all = (try? store.all()) ?? []
        let split = MessageWords.split(rest, names: all.map { [$0.name, $0.company, $0.note].joined(separator: " ") })
        return await deliver(channel, who: split.who, words: split.text)
    }

    /// Finds who with the contacts lookup, then opens the message, or asks which contact or
    /// number, or what to say. `words` are his, exactly as said.
    func deliver(_ channel: MessageChannel, who: String, words: String?) async -> MessageOutput {
        state.setPrompt(nil)
        if let problem = await accessProblem() {
            return problem
        }
        // A number not in Contacts: opened to that number, with the country code said back.
        let digits = who.filter(\.isNumber)
        if digits.count >= 10, digits.count == who.filter({ !$0.isWhitespace && $0 != "+" && $0 != "-" }).count,
           let international = InternationalNumber.digits(who, region: region) {
            let shown = "+" + international
            let stranger = SavedContact(id: "number-\(international)", givenName: shown, phones: [ContactPhone(who)])
            return await chosen(MessageRecipient(contact: stranger, phone: ContactPhone(who)), channel: channel, words: words)
        }
        let search = await ContactLookup(store: store).contacts(named: who)
        guard !search.matches.isEmpty else {
            var text = "No contact matches \"\(who)\", so nothing was opened. To save one, say \"save \(who)\" and the number."
            if search.access == .limited {
                text += "\n\n" + ContactDesk.limitedLine((try? store.all()) ?? [])
            }
            return MessageOutput(text: text, spoken: "No contact matches \(who).")
        }
        let reachable = search.matches.filter { !$0.phones.isEmpty }
        guard !reachable.isEmpty else {
            let text = search.matches.count == 1
                ? "\(search.matches[0].name) has no phone number saved, so there is nowhere to send it."
                : "None of the contacts matching \"\(who)\" has a phone number saved, so there is nowhere to send it."
            return MessageOutput(text: text, spoken: text)
        }
        let recipients = reachable.flatMap { contact in contact.phones.map { MessageRecipient(contact: contact, phone: $0) } }
        guard recipients.count == 1 else {
            return ask(Array(recipients.prefix(Self.largestChoice)), channel: channel, words: words,
                       several: reachable.count > 1, who: who)
        }
        return await chosen(recipients[0], channel: channel, words: words)
    }

    /// One short question, with a button per contact or number.
    private func ask(_ recipients: [MessageRecipient], channel: MessageChannel, words: String?,
                     several: Bool, who: String) -> MessageOutput {
        let options = recipients.map { recipient in
            MessageOption(choice: MessageChoice(id: UUID(), title: Self.title(recipient, withName: several)),
                          recipient: recipient)
        }
        state.setPrompt(.choose(options, channel, words: words))
        let question = several
            ? "Which \(who)?"
            : "Which number for \(recipients[0].contact.name)?"
        return MessageOutput(text: question, spoken: question, choices: options.map(\.choice))
    }

    private static func title(_ recipient: MessageRecipient, withName: Bool) -> String {
        let number = recipient.phone.number
        let labelled = recipient.phone.label.map { "\($0) \(number)" } ?? number
        return withName ? "\(recipient.contact.name), \(labelled)" : labelled
    }

    /// The owner tapped one of the choices.
    func choose(_ id: UUID) async -> MessageOutput {
        guard case .choose(let options, let channel, let words) = state.prompt,
              let option = options.first(where: { $0.choice.id == id })
        else {
            return MessageOutput(text: "That question is no longer open. Say who to message again.")
        }
        return await chosen(option.recipient, channel: channel, words: words)
    }

    private func chosen(_ recipient: MessageRecipient, channel: MessageChannel, words: String?) async -> MessageOutput {
        contactState.setFocus(recipient.contact)
        guard let words else {
            state.setPrompt(.words(channel, recipient))
            let what = channel == .whatsApp ? "WhatsApp message" : "message"
            let question = "What should the \(what) to \(recipient.contact.name) say?"
            return MessageOutput(text: question, spoken: question)
        }
        return await open(recipient, channel: channel, words: words)
    }

    private func answer(_ prompt: MessagePrompt, with text: String) async -> MessageOutput? {
        switch prompt {
        case .words(let channel, let recipient):
            // A new request is not taken for the words.
            guard ContactWords.command(text) == nil, ToolRouter.explicitWebRequest(text) == nil,
                  let words = MessageWords.verbatim(text)
            else { return nil }
            return await open(recipient, channel: channel, words: words)
        case .choose(let options, let channel, let words):
            guard let option = Self.option(text, in: options) else { return nil }
            return await chosen(option.recipient, channel: channel, words: words)
        case .draft(let channel, let recipient, let words):
            let said = YesWords.normalized(text)
            guard YesWords.isYes(text) || ["ok", "okay", "ok send", "send it", "open it", "fine", "looks good", "good", "perfect", "ok open it", "ok send it"].contains(said)
            else { return nil }
            return await open(recipient, channel: channel, words: words)
        }
    }

    /// "2", "the second one", "mobile", "Rahul Verma": the one option it picks, or nil.
    static func option(_ raw: String, in options: [MessageOption]) -> MessageOption? {
        let text = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!? "))
        let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth"]
        let words = text.split(separator: " ").map(String.init)
            .filter { !["the", "one", "number", "on", "his", "her", "their", "use", "please"].contains($0) }
        if words.count == 1 {
            let index = Int(words[0]).map { $0 - 1 } ?? ordinals.firstIndex(of: words[0])
            if let index, options.indices.contains(index) {
                return options[index]
            }
        }
        guard !words.isEmpty else { return nil }
        let picked = options.filter { option in
            let title = option.choice.title.lowercased()
            let digits = ContactNumber.digits(option.recipient.phone.number)
            return words.allSatisfy { word in
                title.contains(word) || (word.count >= 4 && ContactNumber.digits(word) == word && digits.hasSuffix(word))
            }
        }
        return picked.count == 1 ? picked[0] : nil
    }

    // MARK: Opening

    private func open(_ recipient: MessageRecipient, channel: MessageChannel, words: String) async -> MessageOutput {
        state.setPrompt(nil)
        let name = recipient.contact.name
        let shown: String
        var link: URL?
        switch channel {
        case .whatsApp:
            guard await apps.whatsAppInstalled() else {
                let text = "WhatsApp isn't installed on this iPhone, so nothing was opened. To send it as a text instead, say \"text \(name)\" and the message."
                return MessageOutput(text: text, spoken: "WhatsApp isn't installed on this iPhone.")
            }
            guard let international = InternationalNumber.digits(recipient.phone.number, region: region),
                  let url = WhatsAppLink.url(number: international, text: words)
            else {
                let text = "I couldn't work out the country code for \(name)'s number \(recipient.phone.number), so WhatsApp wasn't opened. Add the country code to the number in Contacts (starting with +) and try again."
                return MessageOutput(text: text, spoken: "I couldn't work out the country code for \(name)'s number.")
            }
            link = url
            shown = "WhatsApp to \(name) (+\(international)):\n\n\(words)\n\nOpening WhatsApp with this filled in. Tap send there."
        case .messages:
            guard await apps.canSendText() else {
                let text = "This iPhone can't send texts right now, so nothing was opened."
                return MessageOutput(text: text, spoken: text)
            }
            shown = "Message to \(name) (\(recipient.phone.number)):\n\n\(words)\n\nOpening Messages with this filled in. Tap send there."
        }
        state.setLast(LastMessage(channel: channel, name: name, text: words))
        let send = MessageSend(channel: channel, name: name, number: ContactNumber.stored(recipient.phone.number),
                               link: link, text: words)
        return MessageOutput(text: shown, spoken: "Opening \(channel.appName) for \(name). Tap send there.", send: send)
    }

    // MARK: Access

    private func accessProblem() async -> MessageOutput? {
        guard let problem = await ContactDesk(store: store, state: contactState).accessProblem() else { return nil }
        return MessageOutput(text: problem.text, spoken: problem.spoken)
    }
}
