import Foundation
import FoundationModels
import Observation

/// Holds the conversation and passes each message to the on-device model.
@MainActor
@Observable
final class ChatViewModel {
    var messages: [ChatMessage] = []
    var draft = ""
    private(set) var isResponding = false
    private(set) var availabilityNotice: String?
    /// "Metformin runs out in 8 days": medicines at their refill lead, shown at the top.
    private(set) var lowStockNotice: String?
    /// From day 5 of AltStore's 7 days: how many are left before a refresh is needed.
    private(set) var expiryBanner: String?

    @ObservationIgnored private let session: AideSession
    @ObservationIgnored let preferences: Preferences
    @ObservationIgnored private let speaker: any ReplySpeaking
    /// The English used for listening, and for the voice that reads replies.
    @ObservationIgnored private var cachedSpeechLanguage: String?

    init(session: AideSession? = nil, preferences: Preferences? = nil, speaker: (any ReplySpeaking)? = nil) {
        self.session = session ?? AideSession()
        self.preferences = preferences ?? Preferences()
        self.speaker = speaker ?? ReplySpeaker()
        refreshAvailability()
        refreshLowStock()
    }

    /// Reads which medicines are at their refill lead, for the line at the top. It works whether
    /// or not notifications are allowed.
    func refreshLowStock() {
        lowStockNotice = session.lowStockLine()
    }

    /// The owner tapped a button under a reply. What was tapped shows as their message, and the
    /// reply is built in code.
    func tap(_ action: ChatAction) async {
        guard !isResponding else { return }
        speaker.stop()
        messages.append(ChatMessage(role: .owner, text: action.title))
        isResponding = true
        defer { isResponding = false }
        let reply = await session.tap(action)
        await show(reply)
    }

    /// Centred box while nothing has been said; the conversation once something has.
    var layout: ChatLayout {
        ChatLayout(messageCount: messages.count)
    }

    var canSend: Bool {
        !isResponding && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Reads the model's availability and sets the one-line notice shown above the chat.
    func refreshAvailability() {
        availabilityNotice = ModelStatus(SystemLanguageModel.default.availability).notice
    }

    /// The app came to the front: the notices are read again (the low-stock line too) and, once a
    /// week, the notes are copied to Files. Refill notifications are not touched here; they move
    /// only when the stock or dose changes, so opening the app never sends another one.
    func becameActive() {
        refreshAvailability()
        refreshLowStock()
        let dependencies = session.dependencies
        let now = dependencies.now()
        expiryBanner = RefreshExpiry.banner(RefreshExpiry.current(), now: now)
        dependencies.notesExporter?.exportIfDue(now: now, calendar: dependencies.calendar, locale: dependencies.locale)
    }

    /// What the self-test screen runs against.
    func makeSelfTest() -> SelfTestRunner {
        SelfTestRunner(dependencies: session.dependencies)
    }

    /// The top bar's "Copy notes to Files now".
    func exportNotesNow() {
        let dependencies = session.dependencies
        guard let exporter = dependencies.notesExporter else { return }
        let text = NotesExporter.reply(exporter.export(now: dependencies.now(), calendar: dependencies.calendar, locale: dependencies.locale))
        messages.append(ChatMessage(role: .notice, text: text))
    }

    /// The owner picked a folder in Files for the notes copies.
    func chooseExportFolder(_ url: URL) {
        guard let exporter = session.dependencies.notesExporter else { return }
        do {
            try exporter.setFolder(url)
            messages.append(ChatMessage(role: .notice, text: "Notes will be copied to \(exporter.placeName) every week."))
        } catch {
            messages.append(ChatMessage(role: .notice, text: "That folder can't be used (\(error.localizedDescription)). Notes are still copied to Files > On My iPhone > Friday."))
        }
    }

    /// The owner tapped Undo under a saved note.
    func undo(messageID: UUID) {
        guard !isResponding,
              let index = messages.firstIndex(where: { $0.id == messageID }),
              let undo = messages[index].undo, !undo.used
        else { return }
        messages[index].undo?.used = true
        let text = session.undoNote(undo.noteID)
        messages.append(ChatMessage(role: .aide, text: text))
        speakIfOn(text)
    }

    /// The owner tapped Undo under a saved contact, or a detail added to one.
    func undoContact(messageID: UUID) {
        guard !isResponding,
              let index = messages.firstIndex(where: { $0.id == messageID }),
              let undo = messages[index].contactUndo, !undo.used
        else { return }
        messages[index].contactUndo?.used = true
        let text = session.undoContact(undo.token)
        messages.append(ChatMessage(role: .aide, text: text))
        speakIfOn(text)
    }

    /// Listening stopped: what was heard is sent as the owner's message. Nothing heard, nothing sent.
    func sendSpoken(_ transcript: String) async {
        guard let text = SpeechSend.message(from: transcript) else {
            draft = ""
            return
        }
        draft = text
        await send()
    }

    /// Stops any reply being read out - the owner tapped the mic or started typing.
    func stopSpeaking() {
        speaker.stop()
    }

    func setSpeaksReplies(_ on: Bool) {
        preferences.setSpeaksReplies(on)
        if !on {
            speaker.stop()
        }
    }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isResponding else { return }
        speaker.stop()
        draft = ""
        messages.append(ChatMessage(role: .owner, text: text))

        refreshAvailability()
        // The fast path's commands - a note, a reminder at a time, today's reminders - work
        // without the model, so they are answered even while it is unavailable.
        if let notice = availabilityNotice, !session.answersWithoutModel(text) {
            messages.append(ChatMessage(role: .notice, text: notice))
            return
        }

        isResponding = true
        defer { isResponding = false }
        let reply = await session.reply(to: text)
        if reply.startedFresh {
            // Earlier replies can no longer be answered, and the owner sees where the new
            // conversation begins: just above the message that began it.
            expireWaitingConfirmations()
            let ownerIndex = messages.lastIndex(where: { $0.role == .owner }) ?? messages.endIndex
            if ownerIndex > 0 {
                messages.insert(ChatMessage(role: .notice, text: FreshStart.notice), at: ownerIndex)
            }
        }
        await show(reply)
    }

    private func show(_ reply: AideReply) async {
        if reply.confirmation != nil {
            expireWaitingConfirmations()
        }
        messages.append(ChatMessage(
            role: .aide,
            text: reply.text,
            confirmation: reply.confirmation.map { ChatMessage.Confirmation(changeID: $0) },
            actions: reply.actions,
            sharedNotes: reply.sharedNotes,
            undo: reply.undoNote.map { ChatMessage.Undo(noteID: $0) },
            news: reply.news,
            links: reply.links,
            contacts: reply.contacts,
            contactUndo: reply.undoContact.map { ContactUndoButton(token: $0) }
        ))
        // News speaks only its count; a web answer speaks its one or two lines, never its links.
        speakIfOn(reply.spoken ?? reply.text)
        refreshLowStock()
        if reply.asksNotificationPermission {
            // Asked only after the reply saying why is on screen.
            await session.requestNotificationPermission()
        }
    }

    /// Whether the top bar's new-conversation button can be used now.
    var canStartOver: Bool {
        !isResponding && !messages.isEmpty
    }

    /// The owner tapped the new-conversation button: the chat is cleared and nothing said so far
    /// is remembered, including any change still waiting for Yes.
    func startNewConversation() {
        guard !isResponding else { return }
        speaker.stop()
        session.startOver()
        messages = []
    }

    /// The owner tapped Yes or Cancel on a reply asking before a delete or move.
    func answer(messageID: UUID, yes: Bool) async {
        guard !isResponding,
              let index = messages.firstIndex(where: { $0.id == messageID }),
              let confirmation = messages[index].confirmation,
              confirmation.state == .waiting
        else { return }

        messages[index].confirmation?.state = yes ? .confirmed : .cancelled
        isResponding = true
        defer { isResponding = false }
        let text: String
        if yes {
            text = await session.confirm(confirmation.changeID)
        } else {
            text = session.cancel(confirmation.changeID)
        }
        messages.append(ChatMessage(role: .aide, text: text))
        speakIfOn(text)
        refreshLowStock()
    }

    private func speakIfOn(_ reply: String) {
        guard preferences.speaksReplies, let line = SpokenReply.line(for: reply) else { return }
        speaker.speak(line, language: speechLanguage())
    }

    private func speechLanguage() -> String {
        if let cachedSpeechLanguage { return cachedSpeechLanguage }
        let language = SpeechInput.currentLocale()
        cachedSpeechLanguage = language
        return language
    }

    /// Only the newest request keeps its buttons; an older one can no longer be answered.
    private func expireWaitingConfirmations() {
        for index in messages.indices where messages[index].confirmation?.state == .waiting {
            messages[index].confirmation?.state = .expired
        }
    }
}

/// Where the message box sits: centred while the chat is empty, at the bottom once it is not.
enum ChatLayout: Equatable {
    case empty
    case conversation

    init(messageCount: Int) {
        self = messageCount == 0 ? .empty : .conversation
    }
}
