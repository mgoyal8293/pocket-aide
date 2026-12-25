import Foundation
import FoundationModels
import Observation

/// Holds the conversation and passes each message to the on-device model.
@MainActor
@Observable
final class ChatViewModel {
    var messages: [ChatMessage] = []
    var draft = ""
    /// Pictures picked or pasted into the message box. They wait there, each with an x to take it
    /// out, and go only when he taps send - together with his words.
    private(set) var attachments: [DroppedPicture] = []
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
    /// Exchanges made from the Action Button, kept until the app is next opened.
    @ObservationIgnored private let inbox: any ChatInbox
    /// Set while a request from the Action Button runs: its reply is spoken by the system as the
    /// intent's dialog, so the chat's own voice stays quiet.
    @ObservationIgnored private var askedFromOutside = false
    /// The Action Button asked for Friday to open listening: the mic starts once the screen is up.
    private(set) var listenRequested = false
    /// A message to open in WhatsApp or the composer once the chat screen is in front: set when a
    /// reply that shows it has been added, so he sees the words before anything opens.
    private(set) var pendingSend: MessageSend?
    /// Stops the request now running: the spinner's Cancel.
    @ObservationIgnored private var cancelHandle: CancelHandle?
    /// How far a long request has got ("Moving to Trash: 1,000 of 3,100"), beside the spinner.
    private(set) var progressLine: String?
    /// The documents, the backup and the restore, for their screens.
    let documents: DocumentLibrary
    /// "Restore from backup?" on first launch with nothing saved; gone once answered.
    private(set) var showsRestoreOffer = false
    /// Set while the weekly backup or the removed-device check runs, so two never overlap.
    @ObservationIgnored private var checkingBackup = false

    static let requestCancelled = "Cancelled. If that was already making a change, its reply will show here when it finishes."
    static let requestTookTooLong = "That took too long, so I stopped waiting. If it was already making a change, its reply will show here when it finishes."
    static let finishedLate = "This finished after you stopped waiting:"
    /// A request that ended without an answer for a reason other than Cancel or the limit.
    static let requestStopped = "That request stopped before it finished. If it was already making a change, its reply will show here when it finishes."

    init(session: AideSession? = nil, preferences: Preferences? = nil, speaker: (any ReplySpeaking)? = nil,
         inbox: (any ChatInbox)? = nil) {
        let aide = session ?? AideSession()
        self.session = aide
        let owner = preferences ?? Preferences()
        self.preferences = owner
        self.speaker = speaker ?? ReplySpeaker(savedVoice: { owner.replyVoice })
        self.inbox = inbox ?? MemoryChatInbox()
        documents = DocumentLibrary(dependencies: aide.dependencies)
        // Exchanges from the Action Button that iOS ended the app before they were seen.
        messages = self.inbox.lines().map(\.message)
        refreshAvailability()
        refreshLowStock()
        // A Photos change, or a tool, that finished after Friday stopped waiting says so here.
        self.session.dependencies.lateNotices.listen { [weak self] line in
            Task { @MainActor in self?.showLateText(line) }
        }
        self.session.dependencies.progress.listen { [weak self] line in
            Task { @MainActor in
                guard let self, self.isResponding else { return }
                self.progressLine = line
            }
        }
    }

    /// A request from outside the chat screen - the Action Button's "Ask Friday". It is sent
    /// exactly as if it had been typed, through the same path as the chat, so it joins the
    /// conversation; what came of it is returned for the intent to show and say.
    func ask(_ text: String) async -> AskOutcome {
        guard !isResponding else { return .busy }
        let typed = draft
        let before = messages.count
        askedFromOutside = true
        defer { askedFromOutside = false }
        draft = text
        await send(includingPictures: false)
        if draft.isEmpty {
            draft = typed
        }
        let added = Array(messages[min(before, messages.count)...])
        inbox.append(added.map(InboxLine.init))
        return AskOutcome(added: added)
    }

    /// Open listening: the mic starts as soon as the chat screen is up.
    func requestListening() {
        listenRequested = true
    }

    /// Whether the screen should start listening now; the request is used up.
    func takeListenRequest() -> Bool {
        guard listenRequested else { return false }
        listenRequested = false
        return true
    }

    /// The message waiting to be opened; it is used up.
    func takePendingSend() -> MessageSend? {
        defer { pendingSend = nil }
        return pendingSend
    }

    /// The owner tapped "Open WhatsApp again" or "Open Messages again" under a reply.
    func reopen(_ send: MessageSend) {
        guard !isResponding else { return }
        pendingSend = send
    }

    /// What became of a message: the composer was closed, or WhatsApp could not be opened.
    func noteSendOutcome(_ line: String) {
        messages.append(ChatMessage(role: .notice, text: line))
    }

    /// The owner tapped "Rahul Verma" or "mobile" under "Which Rahul?".
    func choose(messageID: UUID, _ choice: MessageChoice) async {
        guard !isResponding,
              let index = messages.firstIndex(where: { $0.id == messageID }),
              messages[index].chosenMessageChoice == nil
        else { return }
        speaker.stop()
        messages[index].chosenMessageChoice = choice.id
        messages.append(ChatMessage(role: .owner, text: choice.title))
        isResponding = true
        defer { isResponding = false }
        let session = self.session
        guard let reply = await waitFor({ await session.choose(choice) }, late: { [weak self] in self?.showLateReply($0) }) else { return }
        await show(reply)
    }

    // MARK: Waiting

    /// The spinner's Cancel: the request stops being waited for at once, and the screen is usable.
    func cancelWaiting() {
        cancelHandle?.cancel()
    }

    /// Runs one request's work under the chat's last limit and Cancel. Nil when it was stopped;
    /// the reply saying so is added here. The work's own waits have shorter limits that answer
    /// first and say exactly what did not finish; this one catches anything without one.
    private func waitFor<T: Sendable>(_ work: @escaping @MainActor @Sendable () async -> T,
                                      late: @escaping @MainActor @Sendable (T) -> Void) async -> T? {
        let handle = CancelHandle()
        cancelHandle = handle
        progressLine = nil
        defer {
            if cancelHandle === handle { cancelHandle = nil }
            progressLine = nil
        }
        let limit = session.dependencies.waits.request
        // Run apart from whoever asked: when iOS ends an Action Button request (or anything else
        // cancels the caller's task), the request still finishes and its reply shows in the chat.
        // Only the spinner's own Cancel and the limit stop the wait.
        let waiting = Task { @MainActor in
            try await Wait.run(within: limit, cancel: handle, late: { outcome in
                guard case .success(let value) = outcome else { return }
                Task { @MainActor in late(value) }
            }) {
                await work()
            }
        }
        do {
            return try await waiting.value
        } catch {
            let text: String
            if (error as? WaitError) == .timedOut {
                text = Self.requestTookTooLong
            } else if handle.isCancelled {
                // He tapped Cancel under the spinner.
                text = Self.requestCancelled
            } else {
                // Never claimed as a cancel he did not make.
                text = Self.requestStopped
            }
            messages.append(ChatMessage(role: .aide, text: text))
            speakIfOn(text)
            return nil
        }
    }

    /// A reply that arrived after the owner stopped waiting for it, shown so he knows what happened.
    private func showLateReply(_ reply: AideReply) {
        guard reply.text != AideSession.modelStopped else { return }
        messages.append(ChatMessage(role: .notice, text: Self.finishedLate))
        Task { await show(reply) }
    }

    private func showLateText(_ text: String) {
        guard text != AideSession.modelStopped else { return }
        messages.append(ChatMessage(role: .notice, text: Self.finishedLate))
        messages.append(ChatMessage(role: .aide, text: text))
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
        let session = self.session
        guard let reply = await waitFor({ await session.tap(action) }, late: { [weak self] in self?.showLateReply($0) }) else { return }
        await show(reply)
    }

    /// Centred box while nothing has been said; the conversation once something has.
    var layout: ChatLayout {
        ChatLayout(messageCount: messages.count)
    }

    var canSend: Bool {
        !isResponding && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    /// The most pictures the box holds at once.
    static let mostAttachments = 10

    /// Pictures picked with the photo button or pasted: they wait in the box. Nothing is sent.
    func attach(_ pictures: [DroppedPicture]) {
        let usable = pictures.filter { $0.data != nil || $0.assetID != nil }
        guard !usable.isEmpty else { return }
        speaker.stop()
        let room = max(0, Self.mostAttachments - attachments.count)
        attachments += usable.prefix(room)
    }

    /// The x on a picture in the box.
    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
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
        // The Action Button's exchanges are on screen now; the copy kept for them can go.
        inbox.clear()
        refreshMailSignIn()
        prepareMailIfDue(now: now)
        // A first medicine added from the Action Button leaves iOS's notifications question for
        // here, where it can be shown. Asking does nothing once it has been answered.
        if let medicines = try? dependencies.medicineStore.all(), !medicines.isEmpty {
            Task { await session.requestNotificationPermission() }
        }
        checkBackup()
    }

    /// On opening: an install another phone marked removed wipes itself; otherwise the weekly
    /// backup runs when due, and each card's due reminder is made for this cycle. A new, empty
    /// install is offered a restore.
    private func checkBackup() {
        guard let backup = session.dependencies.backup else { return }
        if backup.settings.defaults.string(forKey: BackupSettings.Keys.deviceName) == nil {
            backup.settings.deviceName = DeviceName.current()
        }
        showsRestoreOffer = !backup.settings.restoreOfferDone && backup.phone.isEmpty && messages.isEmpty
        guard !checkingBackup else { return }
        checkingBackup = true
        let library = documents
        let cards = session.dependencies.cardReminders
        Task { [weak self] in
            // The folder is read away from the screen and under a limit: iCloud Drive may have to
            // download it, and a slow download must not stop the weekly backup.
            let wiped = await backup.wipeIfRemoved()
            guard let self else { return }
            if wiped {
                session.startOver()
                messages = [ChatMessage(role: .notice, text: Self.wipedNotice)]
                library.reload()
                checkingBackup = false
                return
            }
            if backup.settings.wipedNotice {
                backup.settings.wipedNotice = false
            }
            if let report = await backup.backUpIfDue() {
                messages.append(ChatMessage(role: .notice, text: "Weekly backup: " + report.line))
            }
            await cards.sync()
            // Card statements and payments that came in: their reminders set or completed.
            if let bills = await self.session.dependencies.bills.checkOnOpen() {
                messages.append(ChatMessage(role: .notice, text: bills))
            }
            checkingBackup = false
        }
    }

    static let wipedNotice = "Another iPhone marked this one removed from Friday's backup, so everything Friday kept here has been erased. Your documents are safe in the backup; restore them on the iPhone you use now."

    /// "Not now" on the restore offer.
    func dismissRestoreOffer() {
        session.dependencies.backup?.settings.restoreOfferDone = true
        showsRestoreOffer = false
    }

    /// A Gmail account Google signed out ("Sign in to <account> again"), for the line at the top.
    private(set) var mailSignInNeeded: String?

    /// Reads whether Google ended a Gmail sign-in.
    func refreshMailSignIn() {
        let service = session.dependencies.mailService
        Task { [weak self] in
            let accounts = await service.accounts()
            self?.mailSignInNeeded = accounts.first(where: \.needsSignIn)?.address
        }
    }

    /// Settings > Gmail, from the More menu.
    func makeGmailSettings() -> GmailSettingsModel {
        let dependencies = session.dependencies
        return GmailSettingsModel(auth: .shared, digests: dependencies.mailDigests, mailState: dependencies.mailState,
                                  changed: { [weak self] in self?.refreshMailSignIn() })
    }

    /// The line at the top was tapped: Google's sign-in for that account, in one tap.
    func signInToMailAgain(_ account: String) async {
        do {
            let address = try await GoogleAuth.shared.signIn(loginHint: account)
            messages.append(ChatMessage(role: .notice, text: "Signed in to \(address) again."))
        } catch {
            messages.append(ChatMessage(role: .notice, text: "Not signed in to \(account): \(MailDesk.reason(error))."))
        }
        refreshMailSignIn()
    }

    /// New mail read into one-line digests for the morning notice; how many need him, or nil.
    func prepareMail() async -> Int? {
        await session.dependencies.mail.prepare()
    }

    /// The morning check of bill mail; the notice's bills line ("2 card bills due this week, 1
    /// paid"), or nil.
    func checkBills() async -> String? {
        let bills = session.dependencies.bills
        _ = await bills.check()
        return bills.summaryLine()
    }

    /// On every open the next two morning notices are set again, so one is always waiting. When
    /// today's notice time has passed and iOS gave no background time for it, the digests are
    /// read now, so "what did I miss?" is ready.
    private func prepareMailIfDue(now: Date) {
        let settings = MailNotice.Settings.read()
        guard settings.on else { return }
        let preparedDay = UserDefaults.standard.string(forKey: MailNotice.Keys.preparedDay)
        let due = MailNotice.dueOnOpen(settings, now: now, preparedDay: preparedDay, calendar: session.dependencies.calendar)
        Task { [weak self] in
            var prepared = false
            if due, let self {
                prepared = await self.prepareMail() != nil
                _ = await self.checkBills()
            }
            await MailNotice.schedule(needYou: nil, prepared: prepared)
        }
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
        // A note saved with a picture may have made a reminder, which Undo deletes too.
        if session.noteHasReminder(undo.noteID) {
            isResponding = true
            let session = self.session
            let noteID = undo.noteID
            Task { [self] in
                let text = await self.waitFor({ await session.undoPictureNote(noteID) }, late: { [weak self] in self?.showLateText($0) })
                self.isResponding = false
                guard let text else { return }
                self.messages.append(ChatMessage(role: .aide, text: text))
                self.speakIfOn(text)
            }
            return
        }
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

    /// The owner tapped Undo under a mail cleanup: the mail it moved goes back, by its ids.
    func undoMail(messageID: UUID) async {
        guard !isResponding,
              let index = messages.firstIndex(where: { $0.id == messageID }),
              let undo = messages[index].mailUndo, !undo.used
        else { return }
        messages[index].mailUndo?.used = true
        isResponding = true
        defer { isResponding = false }
        let session = self.session
        let token = undo.token
        guard let reply = await waitFor({ await session.undoMailCleanup(token) }, late: { [weak self] in self?.showLateReply($0) }) else { return }
        await show(reply)
    }

    /// The owner tapped Undo under photos added or moved to an album.
    func undoPhotos(messageID: UUID) async {
        guard !isResponding,
              let index = messages.firstIndex(where: { $0.id == messageID }),
              let undo = messages[index].photoUndo, !undo.used
        else { return }
        messages[index].photoUndo?.used = true
        isResponding = true
        defer { isResponding = false }
        let session = self.session
        let token = undo.token
        guard let text = await waitFor({ await session.undoPhotos(token) }, late: { [weak self] in self?.showLateText($0) }) else { return }
        messages.append(ChatMessage(role: .aide, text: text))
        speakIfOn(text)
    }

    /// Pictures the owner picked with the photo button: they show as his message, and Friday asks
    /// which album they go to.
    func give(_ pictures: [DroppedPicture]) {
        guard !pictures.isEmpty, !isResponding else { return }
        speaker.stop()
        let label = pictures.count == 1 ? "1 picture" : "\(pictures.count) pictures"
        messages.append(ChatMessage(role: .owner, text: label, photos: PhotoStrip(pictures: pictures)))
        let reply = session.receive(pictures)
        messages.append(ChatMessage(role: .aide, text: reply.text, spoken: reply.spoken, photos: reply.photos))
        speakIfOn(reply.spoken ?? reply.text)
    }

    /// A picture kept with a note, for its card.
    func notePicture(_ name: String) -> Data? {
        session.notePicture(name)
    }

    /// A thumbnail for the strip under a message: the picture's own small copy, or one read from
    /// the photo library.
    func thumbnail(_ thumb: PhotoThumb) async -> Data? {
        if let data = thumb.data { return data }
        guard let id = thumb.assetID else { return nil }
        return await session.dependencies.photoStore.thumbnail(id: id, side: 216)
    }

    /// The Action Button's listening stopped: what was heard is sent as the owner's message.
    /// Nothing heard, nothing sent. The mic in the message box never calls this; it only types.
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
        await send(includingPictures: true)
    }

    /// Sends what is in the box. A request from the Action Button leaves pictures in the box alone.
    private func send(includingPictures: Bool) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let pictures = includingPictures ? attachments : []
        guard !text.isEmpty || !pictures.isEmpty, !isResponding else { return }
        speaker.stop()
        draft = ""
        if !pictures.isEmpty {
            attachments = []
            let label = pictures.count == 1 ? "1 picture" : "\(pictures.count) pictures"
            // An ID, card or account number typed with the pictures shows masked, as on the text path.
            messages.append(ChatMessage(role: .owner, text: text.isEmpty ? label : SensitiveText.redacted(text),
                                        photos: PhotoStrip(pictures: pictures)))
            // Read on the phone and saved in code: answered with the model unavailable too.
            isResponding = true
            defer { isResponding = false }
            let session = self.session
            guard let reply = await waitFor({ await session.reply(to: text, pictures: pictures) },
                                            late: { [weak self] in self?.showLateReply($0) }) else { return }
            markFreshStart(reply)
            await show(reply)
            return
        }
        // An ID, card or account number he typed shows masked in the chat, as in Friday's memory.
        messages.append(ChatMessage(role: .owner, text: SensitiveText.redacted(text)))

        refreshAvailability()
        // The fast path's commands - a note, a reminder at a time, today's reminders - work
        // without the model, so they are answered even while it is unavailable.
        if let notice = availabilityNotice, !session.answersWithoutModel(text) {
            messages.append(ChatMessage(role: .notice, text: notice))
            return
        }

        isResponding = true
        defer { isResponding = false }
        let session = self.session
        guard let reply = await waitFor({ await session.reply(to: text) }, late: { [weak self] in self?.showLateReply($0) }) else {
            return
        }
        markFreshStart(reply)
        await show(reply)
    }

    /// A reply that began a new conversation: earlier replies can no longer be answered, and the
    /// owner sees where the new conversation begins - just above the message that began it.
    private func markFreshStart(_ reply: AideReply) {
        guard reply.startedFresh else { return }
        expireWaitingConfirmations()
        let ownerIndex = messages.lastIndex(where: { $0.role == .owner }) ?? messages.endIndex
        if ownerIndex > 0 {
            messages.insert(ChatMessage(role: .notice, text: FreshStart.notice), at: ownerIndex)
        }
    }

    private func show(_ reply: AideReply) async {
        if let answered = reply.answeredCard {
            for index in messages.indices where messages[index].confirmation?.changeID == answered
                && messages[index].confirmation?.state == .waiting {
                messages[index].confirmation?.state = reply.answeredYes ? .confirmed : .cancelled
            }
        }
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
            spoken: reply.spoken,
            links: reply.links,
            contacts: reply.contacts,
            contactUndo: reply.undoContact.map { ContactUndoButton(token: $0) },
            messageChoices: reply.messageChoices,
            messageSend: reply.messageSend,
            photos: reply.photos,
            photoUndo: reply.undoPhotos.map { PhotoUndoButton(token: $0) },
            pictureNotes: reply.pictureNotes,
            documents: reply.documents,
            opensDocuments: reply.opensDocuments,
            opensSheetImport: reply.opensSheetImport,
            mailUndo: reply.undoMail.map { MailUndoButton(token: $0) }
        ))
        if let send = reply.messageSend {
            pendingSend = send
        }
        // News speaks only its count; a web answer speaks its one or two lines, never its links.
        speakIfOn(reply.spoken ?? reply.text)
        refreshLowStock()
        // Reading mail may have found that Google ended a sign-in.
        if !reply.links.isEmpty || reply.text.contains("Sign in to") {
            refreshMailSignIn()
        }
        // From the Action Button, iOS's question waits until Friday is next opened (`becameActive`).
        if reply.asksNotificationPermission, !askedFromOutside {
            // Asked only after the reply saying why is on screen, and apart from the request: iOS's
            // own alert is the only thing on screen while it waits, so the chat is never left on
            // its spinner (with a Cancel that could not reach it) for the owner's answer.
            let session = self.session
            Task { await session.requestNotificationPermission() }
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
        pendingSend = nil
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
        let session = self.session
        let changeID = confirmation.changeID
        guard let reply = await waitFor({ await session.answer(changeID, yes: yes) },
                                        late: { [weak self] in self?.showLateReply($0) }) else { return }
        await show(reply)
    }

    private func speakIfOn(_ reply: String) {
        // An ID, card or account number is never read aloud.
        guard !askedFromOutside, preferences.speaksReplies, let line = SpokenReply.line(for: reply),
              !SensitiveText.containsSensitive(line), !line.contains("•")
        else { return }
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
