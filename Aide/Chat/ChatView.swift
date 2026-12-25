import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The app's single screen. While the chat is empty the message box sits in the middle under a
/// greeting; after the first message it moves to the bottom and the conversation scrolls above it.
struct ChatView: View {
    @Bindable var model: ChatViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var speech = SpeechInput()
    /// The words being spoken into the box, at the cursor, while the mic listens.
    @State private var dictation: Dictation?
    /// Where the box's cursor is, so spoken words go in there.
    @State private var cursor = MessageCursor()
    @State private var selfTest: SelfTestRunner?
    @State private var choosingExportFolder = false
    @State private var editingContact: ContactEditTarget?
    /// What the photo button's picker returned, read and cleared at once.
    @State private var pickedPhotos: [PhotosPickerItem] = []
    /// The message composer, open with a recipient and his words filled in.
    @State private var composing: MessageSend?
    /// The voice picker, opened from the More menu.
    @State private var choosingVoice = false
    /// Settings > Gmail, opened from the More menu.
    @State private var gmailSettings: GmailSettingsModel?
    /// Settings > Online understanding, opened from the More menu.
    @State private var onlineSettings: OnlineSettingsModel?
    /// Documents, opened from the More menu, a reply's button, or a document card.
    @State private var showingDocuments: DocumentsSheet?
    /// Backup opened from "Restore from backup?".
    @State private var restoring = false
    /// Backup opened from the More menu.
    @State private var showingBackup = false

    private struct DocumentsSheet: Identifiable {
        let id = UUID()
        var opening: UUID?
        var sheetImport = false
    }

    private static let typingID = "typing"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.layout == .empty {
                    Spacer(minLength: 0)
                    greeting
                } else {
                    conversation
                }
                inputArea
                if model.layout == .empty {
                    Spacer(minLength: 0)
                }
            }
            .animation(.spring(duration: 0.4), value: model.layout)
            .background(Theme.background.ignoresSafeArea())
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if let banner = model.expiryBanner {
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(Theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Theme.noticeBackground)
                            .accessibilityLabel(banner)
                    }
                    if let notice = model.availabilityNotice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(Theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Theme.noticeBackground)
                    }
                    if let lowStock = model.lowStockNotice {
                        topNotice(lowStock)
                    }
                    if let account = model.mailSignInNeeded {
                        // Google ended a Gmail sign-in: one tap opens its sign-in again.
                        Button {
                            Task { await model.signInToMailAgain(account) }
                        } label: {
                            topNotice("Google ended the Gmail sign-in for \(account). Tap to sign in again.")
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isResponding)
                        .accessibilityHint("Opens Google's sign-in for this account")
                    }
                }
            }
            .navigationTitle("Friday")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    themeMenu
                }
                ToolbarItem(placement: .topBarTrailing) {
                    speakerButton
                }
                ToolbarItem(placement: .topBarTrailing) {
                    newConversationButton
                }
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu
                }
            }
            .sheet(item: $selfTest) { runner in
                SelfTestView(runner: runner)
            }
            .sheet(item: $editingContact) { target in
                ContactEditor(contactID: target.id) { editingContact = nil }
                    .ignoresSafeArea()
            }
            .sheet(item: $composing) { send in
                MessageComposer(send: send) { outcome in
                    composing = nil
                    model.noteSendOutcome(outcome.line(to: send.name))
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $choosingVoice) {
                VoicePicker(preferences: model.preferences) { choosingVoice = false }
            }
            .sheet(item: $gmailSettings) { settings in
                GmailSettingsView(model: settings) { gmailSettings = nil }
            }
            .sheet(item: $onlineSettings) { settings in
                OnlineSettingsView(model: settings) { onlineSettings = nil }
            }
            .sheet(item: $showingDocuments) { sheet in
                DocumentsView(library: model.documents, opening: sheet.opening, startsSheetImport: sheet.sheetImport)
            }
            .sheet(isPresented: $restoring, onDismiss: { model.dismissRestoreOffer() }) {
                BackupView(library: model.documents, restoring: true)
            }
            .sheet(isPresented: $showingBackup) {
                BackupView(library: model.documents)
            }
            .fileImporter(isPresented: $choosingExportFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    model.chooseExportFolder(url)
                }
            }
        }
        .tint(Theme.accent)
        .task {
            model.becameActive()
            listenIfAsked()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.becameActive()
                listenIfAsked()
                openPendingSend()
            } else if speech.isListening {
                speech.stop()
            }
        }
        .onChange(of: model.listenRequested) {
            listenIfAsked()
        }
        .onChange(of: model.pendingSend) {
            openPendingSend()
        }
    }

    /// A reply showed a message to send: a moment after it is on screen, WhatsApp or the message
    /// composer opens with his words filled in. From the Action Button this waits until Friday
    /// is in front. Nothing is sent until he taps send there.
    private func openPendingSend() {
        guard scenePhase == .active, model.pendingSend != nil, composing == nil,
              let send = model.takePendingSend()
        else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            switch send.channel {
            case .whatsApp:
                guard let link = send.link else { return }
                if !(await MessageOpener.open(link)) {
                    model.noteSendOutcome("WhatsApp couldn't be opened, so nothing was sent to \(send.name).")
                }
            case .messages:
                composing = send
            }
        }
    }

    /// The Action Button opened Friday to listen: the mic starts once the screen is in front.
    /// This one listening sends what was heard by itself, as the Action Button always has - he
    /// pressed a button on the side of the phone, not the mic in the box.
    private func listenIfAsked() {
        guard scenePhase == .active, !speech.isListening, !model.isResponding,
              model.takeListenRequest()
        else { return }
        toggleListening(sendsWhenDone: true)
    }

    private func topNotice(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.noticeBackground)
    }

    private var greeting: some View {
        VStack(spacing: 16) {
            if model.showsRestoreOffer {
                restoreOffer
            }
            Text("What can I do for you?")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    /// On a new phone with nothing saved: bring everything back from the iCloud Drive backup.
    private var restoreOffer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Restore from backup?")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text("If you used Friday on another iPhone, pick its backup folder in iCloud Drive and type your passphrase. Your documents, notes, medicines and settings come back.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 12) {
                Button("Restore") { restoring = true }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accentStrong)
                Button("Not now") { model.dismissRestoreOffer() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(model.messages) { message in
                        MessageRow(message: message, canAnswer: !model.isResponding, onAnswer: { yes in
                            Task { await model.answer(messageID: message.id, yes: yes) }
                        }, onAction: { action in
                            Task { await model.tap(action) }
                        }, onUndo: {
                            model.undo(messageID: message.id)
                        }, onUndoContact: {
                            model.undoContact(messageID: message.id)
                        }, onEditContact: { id in
                            editingContact = ContactEditTarget(id: id)
                        }, onChoose: { choice in
                            Task { await model.choose(messageID: message.id, choice) }
                        }, onReopen: { send in
                            model.reopen(send)
                        }, onUndoPhotos: {
                            Task { await model.undoPhotos(messageID: message.id) }
                        }, onUndoMail: {
                            Task { await model.undoMail(messageID: message.id) }
                        }, loadThumbnail: { thumb in
                            await model.thumbnail(thumb)
                        }, loadNotePicture: { name in
                            model.notePicture(name)
                        }, onOpenDocument: { id in
                            showingDocuments = DocumentsSheet(opening: id)
                        }, loadDocumentFile: { file in
                            model.documents.vault.fileData(file.name)
                        }, onOpenSheetImport: {
                            showingDocuments = DocumentsSheet(sheetImport: true)
                        })
                        .id(message.id)
                    }
                    if model.isResponding {
                        HStack(spacing: 8) {
                            ProgressView()
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
                            // A long mail cleanup says how far it has got.
                            if let line = model.progressLine {
                                Text(line)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            // Every wait has a limit; Cancel stops waiting at once.
                            Button("Cancel", role: .cancel) {
                                model.cancelWaiting()
                            }
                            .font(.footnote.weight(.medium))
                            .buttonStyle(.bordered)
                            .accessibilityHint("Stops waiting for this request")
                            Spacer()
                        }
                        .id(Self.typingID)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.messages.count) {
                scrollToEnd(proxy)
            }
            .onChange(of: model.isResponding) {
                scrollToEnd(proxy)
            }
        }
        .transition(.opacity)
    }

    /// The message box, and the one line under it when the mic cannot be used.
    private var inputArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            messageBox
            if let problem = speech.problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(Theme.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Theme.background)
    }

    private var messageBox: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.attachments.isEmpty {
                attachmentStrip
            }
            HStack(alignment: .bottom, spacing: 2) {
                photoButton
                // Long-press Paste takes a picture as well as text; a picture waits in the box.
                MessageTextView(
                    text: $model.draft,
                    placeholder: speech.isListening ? "Listening..." : "Message Friday",
                    onPasteImages: { images in
                        guard !model.isResponding else { return }
                        model.attach(images.compactMap(PhotoPicking.picture(from:)))
                    },
                    cursor: cursor,
                    // While the mic listens the box shows the words as they come and takes no
                    // typing, so nothing typed is overwritten by the next words heard.
                    isEditable: !speech.isListening
                )
                .padding(.leading, 2)
                .onChange(of: model.draft) { _, text in
                    draftChanged(text)
                }

                micButton
                sendButton
            }
        }
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .background(Theme.inputBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(speech.isListening ? Theme.accent : Theme.inputBorder,
                        lineWidth: speech.isListening ? 2 : 1)
        )
    }

    /// Pictures waiting in the box, each with an x to take it out. They go when send is tapped.
    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(model.attachments.enumerated()), id: \.element.id) { index, picture in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let data = picture.thumbnail, let image = UIImage(data: data) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "photo")
                                    .foregroundStyle(Theme.textSecondary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Theme.panel)
                            }
                        }
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("Picture \(index + 1) of \(model.attachments.count), waiting to send")

                        Button {
                            model.removeAttachment(picture.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 20))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Theme.onAccent, Theme.accentStrong)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: 8, y: -8)
                        .disabled(model.isResponding)
                        .accessibilityLabel("Remove picture \(index + 1)")
                    }
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
    }

    /// The system photo picker: pictures picked wait in the box with his words and go when he taps
    /// send. Picking needs no Photos permission.
    private var photoButton: some View {
        PhotosPicker(selection: $pickedPhotos, maxSelectionCount: ChatViewModel.mostAttachments, matching: .images, photoLibrary: .shared()) {
            Image(systemName: "photo.badge.plus")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(model.isResponding ? Theme.accentDisabled : Theme.accent)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 4)
        .disabled(model.isResponding || speech.isListening)
        .accessibilityLabel("Attach pictures")
        .accessibilityHint("They wait in the message box until you tap send")
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            pickedPhotos = []
            Task {
                let pictures = await PhotoPicking.pictures(from: items)
                model.attach(pictures)
            }
        }
    }

    private var micButton: some View {
        Button {
            toggleListening()
        } label: {
            ZStack {
                if speech.isListening {
                    Circle()
                        .fill(Theme.accentStrong)
                        .frame(width: 36, height: 36)
                    Image(systemName: "waveform")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.onAccent)
                        .symbolEffect(.variableColor.iterative, isActive: speech.isListening)
                } else {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(model.isResponding ? Theme.accentDisabled : Theme.accent)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isResponding && !speech.isListening)
        .accessibilityLabel(speech.isListening ? "Stop listening" : "Speak into the message box")
        .accessibilityHint(speech.isListening ? "Your words stay in the box" : "Nothing is sent until you tap send")
    }

    private var sendButton: some View {
        Button(action: send) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 32))
                .foregroundStyle(model.canSend ? Theme.accent : Theme.accentDisabled)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canSend || speech.isListening)
        .accessibilityLabel("Send")
    }

    private var themeMenu: some View {
        Menu {
            Picker("Appearance", selection: Binding(
                get: { model.preferences.theme },
                set: { model.preferences.setTheme($0) }
            )) {
                ForEach(ThemeChoice.allCases) { choice in
                    Label(choice.title, systemImage: choice.symbol).tag(choice)
                }
            }
        } label: {
            Image(systemName: model.preferences.theme.symbol)
                .foregroundStyle(Theme.accent)
        }
        .accessibilityLabel("Appearance: \(model.preferences.theme.title)")
    }

    private var speakerButton: some View {
        Button {
            model.setSpeaksReplies(!model.preferences.speaksReplies)
        } label: {
            Image(systemName: model.preferences.speaksReplies ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .foregroundStyle(Theme.accent)
        }
        .accessibilityLabel(model.preferences.speaksReplies ? "Spoken replies on" : "Spoken replies off")
    }

    /// Clears the chat and what Friday remembers of it, so the next message starts a new thread.
    private var newConversationButton: some View {
        let enabled = model.canStartOver && !speech.isListening
        return Button {
            model.startNewConversation()
        } label: {
            Image(systemName: "square.and.pencil")
                .foregroundStyle(enabled ? Theme.accent : Theme.accentDisabled)
        }
        .disabled(!enabled)
        .accessibilityLabel("New conversation")
    }

    /// The voice picker, self-test, and the notes copy to Files.
    private var moreMenu: some View {
        Menu {
            Button {
                model.stopSpeaking()
                choosingVoice = true
            } label: {
                Label("Voice", systemImage: "waveform.circle")
            }
            Button {
                gmailSettings = model.makeGmailSettings()
            } label: {
                Label("Gmail", systemImage: "envelope")
            }
            Button {
                onlineSettings = OnlineSettingsModel()
            } label: {
                Label("Online understanding", systemImage: "cloud")
            }
            Button {
                showingDocuments = DocumentsSheet()
            } label: {
                Label("Documents", systemImage: "doc.text.magnifyingglass")
            }
            Button {
                showingBackup = true
            } label: {
                Label("Backup", systemImage: "lock.icloud")
            }
            Button {
                selfTest = model.makeSelfTest()
            } label: {
                Label("Self-test", systemImage: "checkmark.seal")
            }
            Button {
                model.exportNotesNow()
            } label: {
                Label("Copy notes to Files now", systemImage: "square.and.arrow.down")
            }
            Button {
                choosingExportFolder = true
            } label: {
                Label("Choose folder for notes copy", systemImage: "folder")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(Theme.accent)
        }
        .disabled(model.isResponding)
        .accessibilityLabel("More: documents, backup, voice, self-test and notes copy")
    }

    private func draftChanged(_ text: String) {
        guard !speech.isListening else { return }
        // Return in the growing box adds a line break at the end; it sends instead, as before.
        // Line breaks inside pasted text become spaces and nothing is sent until he taps send.
        if text.contains("\n") {
            let returnPressed = text.hasSuffix("\n")
            model.draft = text
                .trimmingCharacters(in: .newlines)
                .replacingOccurrences(of: "\n", with: " ")
            if returnPressed {
                send()
            }
            return
        }
        if !text.isEmpty {
            model.stopSpeaking()
            speech.clearProblem()
        }
    }

    /// The mic types only: what he says goes into the box at the cursor, after whatever is there,
    /// and stays there to correct. A second tap or a pause stops listening; nothing is sent until
    /// he taps send. Only the Action Button's listening sends by itself (`sendsWhenDone`).
    private func toggleListening(sendsWhenDone: Bool = false) {
        model.stopSpeaking()
        if speech.isListening {
            speech.stop()
            return
        }
        dictation = Dictation(draft: model.draft, cursor: cursor.location)
        Task {
            await speech.start(
                onHeard: { report in
                    guard var spoken = dictation else { return }
                    spoken.hear(report)
                    dictation = spoken
                    cursor.place(spoken.cursorAfterWords)
                    model.draft = spoken.text
                },
                onFinished: { _ in
                    guard let spoken = dictation else { return }
                    dictation = nil
                    let done = spoken.stopped(sendsWhenDone: sendsWhenDone)
                    cursor.place(spoken.cursorAfterWords)
                    model.draft = done.box
                    if let send = done.send {
                        Task { await model.sendSpoken(send) }
                    }
                }
            )
        }
    }

    private func send() {
        guard model.canSend, !speech.isListening else { return }
        Task { await model.send() }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if model.isResponding {
                proxy.scrollTo(Self.typingID, anchor: .bottom)
            } else if let last = model.messages.last {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let canAnswer: Bool
    let onAnswer: (Bool) -> Void
    let onAction: (ChatAction) -> Void
    let onUndo: () -> Void
    let onUndoContact: () -> Void
    let onEditContact: (String) -> Void
    let onChoose: (MessageChoice) -> Void
    let onReopen: (MessageSend) -> Void
    let onUndoPhotos: () -> Void
    let onUndoMail: () -> Void
    let loadThumbnail: (PhotoThumb) async -> Data?
    let loadNotePicture: (String) -> Data?
    let onOpenDocument: (UUID?) -> Void
    let loadDocumentFile: (DocumentFile) -> Data?
    var onOpenSheetImport: () -> Void = {}

    var body: some View {
        switch message.role {
        case .owner:
            VStack(alignment: .trailing, spacing: 6) {
                HStack {
                    Spacer(minLength: 48)
                    bubble(foreground: Theme.onAccent, background: Theme.accentStrong)
                }
                if let photos = message.photos {
                    PhotoSection(strip: photos, undo: nil, enabled: canAnswer, onUndo: {}, load: loadThumbnail)
                        .padding(.leading, 48)
                }
            }
        case .aide:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    bubble(foreground: Theme.textPrimary, background: Theme.panel)
                    Spacer(minLength: 48)
                }
                if let confirmation = message.confirmation {
                    ConfirmationButtons(state: confirmation.state, enabled: canAnswer, onAnswer: onAnswer)
                }
                if !message.actions.isEmpty {
                    ActionButtons(actions: message.actions, enabled: canAnswer, onAction: onAction)
                }
                if !message.pictureNotes.isEmpty {
                    PictureNoteCards(cards: message.pictureNotes, load: loadNotePicture)
                }
                if !message.documents.isEmpty {
                    DocumentCards(cards: message.documents, onOpen: { onOpenDocument($0) }, load: loadDocumentFile)
                }
                if message.opensSheetImport {
                    Button {
                        onOpenSheetImport()
                    } label: {
                        Label("Check and save the cards", systemImage: "tablecells")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accentStrong)
                    .padding(.leading, 4)
                } else if message.opensDocuments {
                    Button {
                        onOpenDocument(nil)
                    } label: {
                        Label("Open Documents", systemImage: "doc.text.magnifyingglass")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .padding(.leading, 4)
                }
                if !message.sharedNotes.isEmpty || message.undo != nil {
                    NoteButtons(notes: message.sharedNotes, undo: message.undo, enabled: canAnswer, onUndo: onUndo)
                }
                if !message.news.isEmpty {
                    NewsCards(cards: message.news)
                }
                if !message.links.isEmpty {
                    WebLinks(links: message.links)
                }
                // Undo under a mail cleanup: the mail it moved goes back.
                if let undo = message.mailUndo {
                    if undo.used {
                        Text("You chose Undo")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                    } else {
                        Button("Undo", action: onUndoMail)
                            .font(.footnote.weight(.medium))
                            .buttonStyle(.bordered)
                            .disabled(!canAnswer)
                    }
                }
                if !message.contacts.isEmpty || message.contactUndo != nil {
                    ContactCards(cards: message.contacts, undo: message.contactUndo, enabled: canAnswer,
                                 onUndo: onUndoContact, onEdit: onEditContact)
                }
                if message.photos != nil || message.photoUndo != nil {
                    PhotoSection(strip: message.photos, undo: message.photoUndo, enabled: canAnswer,
                                 onUndo: onUndoPhotos, load: loadThumbnail)
                }
                if !message.messageChoices.isEmpty {
                    MessageChoiceButtons(choices: message.messageChoices, chosen: message.chosenMessageChoice,
                                         enabled: canAnswer, onChoose: onChoose)
                }
                if let send = message.messageSend {
                    Button {
                        onReopen(send)
                    } label: {
                        Label("Open \(send.channel.appName) again",
                              systemImage: send.channel == .whatsApp ? "arrow.up.right.square" : "message.fill")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canAnswer)
                    .padding(.leading, 4)
                    .accessibilityHint("Opens \(send.channel.appName) to \(send.name) with the message filled in")
                }
            }
        case .notice:
            Text(message.text)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
    }

    private func bubble(foreground: Color, background: Color) -> some View {
        Text(message.text)
            .foregroundStyle(foreground)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(background, in: RoundedRectangle(cornerRadius: 18))
    }
}

/// Yes and Cancel under a reply that asks before deleting or moving a reminder. Once answered,
/// the buttons give way to what was chosen.
private struct ConfirmationButtons: View {
    let state: ChatMessage.Confirmation.State
    let enabled: Bool
    let onAnswer: (Bool) -> Void

    var body: some View {
        switch state {
        case .waiting:
            HStack(spacing: 12) {
                Button("Yes") { onAnswer(true) }
                    .buttonStyle(.borderedProminent)
                    // White on the strong accent stays readable in the dark theme too.
                    .tint(Theme.accentStrong)
                Button("Cancel", role: .cancel) { onAnswer(false) }
                    .buttonStyle(.bordered)
            }
            .disabled(!enabled)
            .padding(.leading, 4)
        case .confirmed:
            label("You chose Yes")
        case .cancelled:
            label("You chose Cancel")
        case .expired:
            label("Replaced by a newer request")
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.textSecondary)
            .padding(.leading, 4)
    }
}

/// News under a reply: per story the publisher's headline, "Source · 2h" and two lines of the
/// feed's description. Tapping a story opens the article in Safari.
private struct NewsCards: View {
    let cards: [NewsCard]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(cards) { card in
                Link(destination: card.link) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(card.headline)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(card.byline)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                        if !card.summary.isEmpty {
                            Text(card.summary)
                                .font(.footnote)
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(card.headline). \(card.byline)")
                .accessibilityHint("Opens the article in Safari")
            }
        }
        .padding(.trailing, 24)
    }
}

/// Buttons under a reply: one per medicine in a list, or Refill, Change dosage and Update quantity
/// under one medicine. They sit side by side when they fit, one under another when not.
private struct ActionButtons: View {
    let actions: [ChatAction]
    let enabled: Bool
    let onAction: (ChatAction) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                buttons
            }
            VStack(alignment: .leading, spacing: 8) {
                buttons
            }
        }
        .disabled(!enabled)
        .padding(.leading, 4)
    }

    private var buttons: some View {
        ForEach(actions) { action in
            Button(action.title) { onAction(action) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .lineLimit(1)
        }
    }
}

/// Contacts under a reply: every saved field, Call and Message for each number, Edit (the system
/// contact card), and Undo under a contact just saved or changed.
private struct ContactCards: View {
    let cards: [ContactCard]
    let undo: ContactUndoButton?
    let enabled: Bool
    let onUndo: () -> Void
    let onEdit: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(cards) { card in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(card.fields.enumerated()), id: \.offset) { _, field in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(field.label)
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 96, alignment: .leading)
                            Text(field.value)
                                .font(.subheadline)
                                .foregroundStyle(Theme.textPrimary)
                                .textSelection(.enabled)
                        }
                    }
                    ForEach(Array(card.phones.enumerated()), id: \.offset) { _, phone in
                        HStack(spacing: 8) {
                            if let call = Self.url("tel:", phone.number) {
                                Link(destination: call) {
                                    Label("Call", systemImage: "phone.fill")
                                }
                                .accessibilityLabel("Call \(card.name) on \(phone.number)")
                            }
                            if let text = Self.url("sms:", phone.number) {
                                Link(destination: text) {
                                    Label("Message", systemImage: "message.fill")
                                }
                                .accessibilityLabel("Message \(card.name) on \(phone.number)")
                            }
                        }
                        .font(.footnote.weight(.medium))
                        .buttonStyle(.bordered)
                    }
                    Button {
                        onEdit(card.id)
                    } label: {
                        Label("Edit", systemImage: "pencil")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Edit \(card.name) in Contacts")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            }
            if let undo {
                if undo.used {
                    Text("You chose Undo")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Button("Undo", action: onUndo)
                        .font(.footnote.weight(.medium))
                        .buttonStyle(.bordered)
                        .disabled(!enabled)
                }
            }
        }
        .padding(.trailing, 24)
    }

    /// tel: and sms: links take the number's digits and a leading +.
    private static func url(_ scheme: String, _ number: String) -> URL? {
        let stored = ContactNumber.stored(number)
        guard !ContactNumber.digits(stored).isEmpty else { return nil }
        return URL(string: scheme + stored)
    }
}

/// Under "Which Rahul?": a button per contact or number. Once one is tapped, the rest give way to
/// what was chosen.
private struct MessageChoiceButtons: View {
    let choices: [MessageChoice]
    let chosen: UUID?
    let enabled: Bool
    let onChoose: (MessageChoice) -> Void

    var body: some View {
        if let chosen, let picked = choices.first(where: { $0.id == chosen }) {
            Text("You chose \(picked.title)")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, 4)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(choices) { choice in
                    Button(choice.title) { onChoose(choice) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .lineLimit(1)
                }
            }
            .disabled(!enabled)
            .padding(.leading, 4)
        }
    }
}

/// Under a photo reply, or pictures given in the chat: a strip of thumbnails with the count, and
/// Undo under photos just added or moved.
private struct PhotoSection: View {
    let strip: PhotoStrip?
    let undo: PhotoUndoButton?
    let enabled: Bool
    let onUndo: () -> Void
    let load: (PhotoThumb) async -> Data?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let strip, !strip.thumbs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(strip.thumbs) { thumb in
                            PhotoThumbView(thumb: thumb, load: load)
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(strip.total == 1 ? "1 photo" : "\(strip.total) photos")
                if strip.total > strip.thumbs.count {
                    Text("Showing \(strip.thumbs.count) of \(strip.total)")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if let undo {
                if undo.used {
                    Text("You chose Undo")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Button("Undo", action: onUndo)
                        .font(.footnote.weight(.medium))
                        .buttonStyle(.bordered)
                        .disabled(!enabled)
                }
            }
        }
        .padding(.leading, 4)
    }
}

/// One thumbnail, read when it comes on screen.
private struct PhotoThumbView: View {
    let thumb: PhotoThumb
    let load: (PhotoThumb) async -> Data?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.panel)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: thumb.id) {
            if let data = await load(thumb) {
                image = UIImage(data: data)
            }
        }
    }
}

/// Under a web answer: the pages it came from, each opening in Safari.
private struct WebLinks: View {
    let links: [WebLink]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(links) { link in
                Link(destination: link.url) {
                    Label(link.title, systemImage: "safari")
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                }
                .accessibilityHint(link.url.host() ?? "")
            }
        }
        .padding(.leading, 8)
    }
}

/// Under a reply that shows notes: a Share button per note, which opens the system share sheet
/// (Apple Notes is one of its targets), and Undo under a note just saved.
private struct NoteButtons: View {
    let notes: [SharedNote]
    let undo: ChatMessage.Undo?
    let enabled: Bool
    let onUndo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(notes) { note in
                ShareLink(item: note.text, subject: Text("Note")) {
                    Label(notes.count == 1 ? "Share note" : note.label, systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.medium))
                }
                .buttonStyle(.bordered)
            }
            if let undo {
                if undo.used {
                    Text("You chose Undo")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Button("Undo", action: onUndo)
                        .font(.footnote.weight(.medium))
                        .buttonStyle(.bordered)
                        .disabled(!enabled)
                }
            }
        }
        .padding(.leading, 4)
    }
}

/// Notes saved with a picture, under a reply: the picture (tap to see it whole), the description,
/// the code with a Copy button, and the date, amount and reminder.
private struct PictureNoteCards: View {
    let cards: [PictureNoteCard]
    let load: (String) -> Data?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(cards) { card in
                PictureNoteCardView(card: card, load: load)
            }
        }
        .padding(.trailing, 24)
    }
}

private struct PictureNoteCardView: View {
    let card: PictureNoteCard
    let load: (String) -> Data?
    @State private var copied = false
    @State private var viewing: ViewedPicture?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !card.images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(card.images, id: \.self) { name in
                            if let data = load(name), let image = UIImage(data: data) {
                                Button {
                                    viewing = ViewedPicture(image: image)
                                } label: {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxHeight: 160)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Picture of \(card.title)")
                                .accessibilityHint("Shows it full size")
                            } else {
                                Label("Picture not found", systemImage: "photo")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }
            }
            Text(card.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
            if let code = card.code {
                HStack(spacing: 8) {
                    Text("Code")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                    Text(code)
                        .font(.body.monospaced().weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = code
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(copied ? "Code copied" : "Copy code \(code)")
                }
            }
            ForEach(card.lines, id: \.self) { line in
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        .sheet(item: $viewing) { picture in
            NavigationStack {
                Image(uiImage: picture.image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .accessibilityLabel("Picture of \(card.title)")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { viewing = nil }
                        }
                    }
            }
        }
    }
}

/// Documents found, under a reply: title, whose, the details with numbers masked, and the scan's
/// picture. Tapping one opens it, where Reveal (Face ID) and Share are.
private struct DocumentCards: View {
    let cards: [DocumentCard]
    let onOpen: (UUID) -> Void
    let load: (DocumentFile) -> Data?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(cards) { card in
                Button {
                    onOpen(card.id)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        thumbnail(card)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text(card.subtitle)
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                            ForEach(Array(card.lines.prefix(5).enumerated()), id: \.offset) { _, line in
                                Text("\(line.label): \(line.value)")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(Theme.textPrimary)
                            }
                            Text("Open to reveal or share")
                                .font(.caption)
                                .foregroundStyle(Theme.accent)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(card.title), \(card.subtitle)")
                .accessibilityHint("Opens it. Reveal shows the full numbers after Face ID.")
            }
        }
        .padding(.trailing, 24)
    }

    @ViewBuilder
    private func thumbnail(_ card: DocumentCard) -> some View {
        if let file = card.file, file.type == .image, let data = load(file), let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            Image(systemName: card.file?.type == .pdf ? "doc.richtext" : "doc.text")
                .font(.system(size: 28))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 64, height: 64)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// A picture opened full size from its card.
private struct ViewedPicture: Identifiable {
    let id = UUID()
    let image: UIImage
}