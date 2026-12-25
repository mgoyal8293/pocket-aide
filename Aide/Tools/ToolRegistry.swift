import Foundation
import FoundationModels

/// The one place tools are registered. A later capability adds its tool file and one line here.
enum ToolRegistry {
    /// What the tools need from the phone, passed in so tests can supply their own.
    struct Dependencies: Sendable {
        var reminderStore: any ReminderStore
        var calendar: Calendar
        var locale: Locale
        var now: @Sendable () -> Date
        /// Replies a tool built in code, shown to the owner instead of the model's words.
        var replyBoard = ToolReplyBoard()
        /// The running summary of the conversation, and the change waiting for Yes or Cancel.
        var reminderState = ReminderConversationState()
        /// The owner's medicines, kept on the phone.
        var medicineStore: any MedicineStore = InMemoryMedicineStore()
        /// Local notifications for medicines about to run out.
        var medicineNotifier: any MedicineNotifier = SilentMedicineNotifier()
        /// The medicine last talked about, the question waiting for an answer, the removal
        /// waiting for Yes.
        var medicineState = MedicineConversationState()
        /// Where notes are kept on the phone.
        var noteStore: any NoteStore = MemoryNoteStore()
        /// The note last shown, the notes shown this turn and the note delete waiting for Yes.
        var noteState = NoteConversationState()
        /// The weekly copy of the notes to Files, and "export my notes". Nil in tests that do not
        /// need it.
        var notesExporter: NotesExporter?
        /// The news sources, their 15-minute cache and the choosing of stories. The default never
        /// touches the network; the app uses `live()`, and news tests give it recorded feeds.
        var newsDesk = NewsDesk(loader: OfflineNewsLoader(), store: MemoryNewsSourceStore(),
                                picker: TimeOrderPicker(), locale: Locale(identifier: "en_US"), now: { Date() })
        /// The stories the reply shows, and a source name waiting for its website.
        var newsState = NewsConversationState()
        /// Where web questions are searched. Nothing by default, so tests never reach the network.
        var webSearch: any WebSearching = NoWebSearch()
        /// What may shorten a web answer; every word it writes is checked against the source.
        var webSummarizer: any WebSummarizing = NoWebSummary()
        /// The owner's Contacts. In memory by default, so tests never touch the phone's contacts.
        var contactStore: any ContactStore = MemoryContactStore()
        /// The contact last talked about, the question waiting for an answer, and Undo.
        var contactState = ContactConversationState()
        /// The question waiting about a message, and the message last opened.
        var messageState = MessageConversationState()
        /// Whether WhatsApp is installed and texts can be sent. Both yes by default, for tests.
        var messageApps: any MessageApps = EveryMessageApp()
        /// The owner's photo library. In memory by default, so tests never touch the phone's photos.
        var photoStore: any PhotoStore = MemoryPhotoStore()
        /// The photos last talked about, the change waiting for Yes, and Undo.
        var photoState = PhotoConversationState()
        /// How long each kind of wait may take before Friday stops and says what did not finish.
        var waits = WaitLimits.standard
        /// The on-device model. Tests give a stand-in, so a stuck model can be tried.
        var model = ModelCall.live
        /// What finished after Friday stopped waiting for it, for the chat to show.
        var lateNotices = LateNotices()
        /// How far a long request has got (a mail cleanup), shown beside the spinner.
        var progress = RequestProgress()
        /// Pictures kept with notes. A new temporary folder by default.
        var noteImages = NoteImageStore.temporary()
        /// Reads the text in a picture. Nothing by default, so tests never run Vision.
        var pictureReader: any PictureTextReading = NoPictureText()
        /// Labels what kind of item a picture is when code cannot tell. Nothing by default.
        var itemLabeler: any ItemLabeling = NoItemLabel()
        /// Gmail. No mail by default, so tests never reach Google; the scenarios give a fake mailbox.
        var mailService: any MailService = NoMailService()
        /// The one-line digests of new mail, kept 7 days or until summarised.
        var mailDigests: any MailDigestStore = MemoryMailDigestStore()
        /// The mail last listed, the email waiting for Yes, and the account last sent from.
        var mailState = MailConversationState()
        /// The owner's documents: a vault in a new temporary folder with an in-memory box by
        /// default, so tests never touch the Keychain or the Secure Enclave.
        var documentVault: DocumentVault = .temporary()
        /// Whose documents: "me" and the family list.
        var documentPeople: DocumentPeople = .temporary()
        /// The documents shown this turn, for their cards.
        var documentState = DocumentConversationState()
        /// Picks a document's kind from text with every digit hidden. Nothing by default.
        var documentLabeler: any DocumentLabeling = NoDocumentLabel()
        /// Reads a PDF's text. Nothing by default.
        var pdfReader: any PDFTextReading = NoPDFText()
        /// The weekly encrypted backup, its restore and the device list. Nil in tests that do not
        /// need it.
        var backup: BackupService?
        /// Where Friday's own small settings are kept (the card reminders' cycles). A new suite by
        /// default.
        var appDefaults: UserDefaults = UserDefaults(suiteName: "friday-tests-\(UUID().uuidString)") ?? .standard
        /// Understanding with a free online model what Friday's own rules did not. Nil by default, so
        /// tests never reach the network; on the phone it does nothing until Settings has an account
        /// id and a token.
        var online: OnlineBrain?
        /// Why the on-device model cannot answer now, or nil when it can. Nil in tests.
        var modelNotice: @Sendable () -> String? = { nil }
        /// Reads pictures of his sheet of cards. Nil by default: see `sheetPictures`.
        var sheetReader: (any SheetPictureReading)?
        /// Pictures of a sheet of cards handed from the chat to Documents, in memory only.
        var sheetInbox = SheetImportInbox()

        static func live() -> Dependencies {
            let notes = FileNoteStore.live()
            let noteImages = NoteImageStore.live()
            let waits = WaitLimits.standard
            let medicines = FileMedicineStore()
            let keys = KeychainBackupKeyStore()
            let vault = DocumentVault.live(backupKeys: keys)
            let phone = PhoneData(
                vault: vault, notes: notes, medicines: medicines, noteImages: noteImages, defaults: .standard,
                settingsDomain: Bundle.main.bundleIdentifier ?? "io.github.mgoyal8293.pocketaide",
                extraFolders: [FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]])
            var live = Dependencies(
                reminderStore: TimedReminderStore(base: EventKitReminderStore(), limits: waits),
                calendar: .autoupdatingCurrent,
                locale: .autoupdatingCurrent,
                now: { Date() },
                medicineStore: medicines,
                medicineNotifier: LocalMedicineNotifier(),
                noteStore: notes,
                notesExporter: NotesExporter(store: notes, images: noteImages),
                newsDesk: NewsDesk.live(locale: .autoupdatingCurrent),
                webSearch: CombinedWebSearch(),
                webSummarizer: OnDeviceWebSummarizer(),
                contactStore: TimedContactStore(base: SystemContactStore(), limits: waits),
                messageApps: SystemMessageApps(),
                photoStore: TimedPhotoStore(base: PhotoKitStore(), limits: waits),
                waits: waits,
                noteImages: noteImages,
                pictureReader: VisionTextReader(),
                itemLabeler: OnDeviceItemLabel(),
                mailService: GmailService(auth: .shared),
                mailDigests: FileMailDigestStore.live(),
                mailState: MailConversationState(defaults: .standard),
                documentVault: vault,
                documentPeople: DocumentPeople(defaults: .standard),
                documentLabeler: OnDeviceDocumentLabel(),
                pdfReader: PDFKitTextReader(pictures: VisionTextReader()),
                backup: BackupService(phone: phone, keys: keys, settings: BackupSettings(defaults: .standard), limits: waits),
                appDefaults: .standard,
                online: OnlineBrain.live(),
                modelNotice: { ModelStatus(SystemLanguageModel.default.availability).notice }
            )
            live.sheetReader = VisionSheetReader()
            return live
        }

        /// Reads pictures of his sheet into rows of cells: Vision's table reader on the phone, or,
        /// when none is set (tests and scenarios), the picture reader's text split into cells.
        var sheetPictures: any SheetPictureReading {
            sheetReader ?? TextSheetReader(reader: pictureReader)
        }

        /// Finding documents from the chat.
        var documents: DocumentDesk {
            DocumentDesk(vault: documentVault, people: documentPeople, calendar: calendar, locale: locale, now: now)
        }

        /// Reading a scan, picture, PDF or pasted text into a document, and saving it.
        var documentIntake: DocumentIntake {
            DocumentIntake(pictures: pictureReader, pdfs: pdfReader, labeler: documentLabeler, people: documentPeople,
                           limits: waits)
        }

        /// A reminder before each card's payment is due, one per card per cycle.
        var cardReminders: CardDueReminders {
            CardDueReminders(vault: documentVault, reminders: reminderStore, defaults: appDefaults, calendar: calendar,
                             locale: locale, now: now)
        }

        /// Gmail: what he missed, search, open, sending after Yes, and counting and clearing by
        /// sender, category and age after Yes.
        var mail: MailDesk {
            MailDesk(service: mailService, digests: mailDigests, state: mailState, contacts: contactStore,
                     calendar: calendar, locale: locale, now: now, limits: waits, progress: progress, billDesk: bills)
        }

        /// The link between each card (or biller), its bill cycles and their reminders, and the
        /// bill mail already read.
        var billLedger: BillLedger {
            BillLedger(defaults: appDefaults, now: now)
        }

        /// Card statements and bills from mail set the due reminder; payment mail completes it.
        var bills: BillDesk {
            BillDesk(service: mailService, vault: documentVault, reminders: reminderStore, ledger: billLedger,
                     state: mailState, calendar: calendar, locale: locale, now: now, limits: waits)
        }

        /// Notes saved from pictures: reading them, the reminder, finding and deleting them.
        var pictureNotes: PictureNoteDesk {
            PictureNoteDesk(book: noteBook, images: noteImages, reader: pictureReader, labeler: itemLabeler,
                            reminders: reminderStore, reminderState: reminderState, state: noteState, limits: waits)
        }

        /// WhatsApp and text messages to a contact, found with the contacts lookup.
        var messages: MessageDesk {
            let book = noteBook
            return MessageDesk(store: contactStore, contactState: contactState, state: messageState,
                               apps: messageApps, region: InternationalNumber.region(of: locale),
                               noteText: { words in ((try? book.matching(words)) ?? []).first?.text })
        }

        var noteBook: NoteBook {
            NoteBook(store: noteStore, calendar: calendar, locale: locale, now: now)
        }

        /// Saving, finding and Undo for contacts.
        var contacts: ContactDesk {
            ContactDesk(store: contactStore, state: contactState)
        }

        /// Picking, sorting into albums, saving pictures given in the chat, and Undo for photos.
        var photos: PhotoDesk {
            PhotoDesk(store: photoStore, state: photoState, calendar: calendar, now: now,
                      limits: waits, lateNotices: lateNotices)
        }
    }

    /// Every tool, or only those for the domains a message was routed to (`ToolRouter`).
    static func tools(_ dependencies: Dependencies, domains: Set<ToolDomain> = ToolDomain.all) -> [any Tool] {
        var tools: [any Tool] = []
        if domains.contains(.reminders) {
            tools += reminderTools(dependencies)
        }
        if domains.contains(.notes) {
            tools += noteTools(dependencies)
        }
        if domains.contains(.medicines) {
            tools += medicineTools(dependencies)
        }
        if domains.contains(.news) {
            tools.append(newsTool(dependencies))
        }
        if domains.contains(.contacts) {
            tools += contactTools(dependencies)
        }
        if domains.contains(.messages) {
            tools.append(SendMessageTool(desk: dependencies.messages, board: dependencies.replyBoard))
        }
        if domains.contains(.photos) {
            tools.append(SortPhotosTool(desk: dependencies.photos, board: dependencies.replyBoard))
        }
        if domains.contains(.documents) {
            tools.append(FindDocumentsTool(desk: dependencies.documents, state: dependencies.documentState,
                                           board: dependencies.replyBoard))
        }
        return tools
    }

    static func contactTools(_ dependencies: Dependencies) -> [any Tool] {
        let desk = dependencies.contacts
        return [
            SaveContactTool(desk: desk, board: dependencies.replyBoard),
            FindContactsTool(desk: desk, board: dependencies.replyBoard),
            AddContactDetailTool(desk: desk, board: dependencies.replyBoard),
        ]
    }

    static func noteTools(_ dependencies: Dependencies) -> [any Tool] {
        let book = dependencies.noteBook
        return [
            SaveNoteTool(book: book, state: dependencies.noteState, board: dependencies.replyBoard),
            FindNotesTool(book: book, state: dependencies.noteState, board: dependencies.replyBoard),
            DeleteNoteTool(book: book, state: dependencies.noteState, board: dependencies.replyBoard),
        ]
    }

    static func newsTool(_ dependencies: Dependencies) -> NewsTool {
        NewsTool(desk: dependencies.newsDesk, state: dependencies.newsState, board: dependencies.replyBoard)
    }

    static func reminderTools(_ dependencies: Dependencies) -> [any Tool] {
        [
            CreateReminderTool(
                store: dependencies.reminderStore,
                calendar: dependencies.calendar,
                locale: dependencies.locale,
                now: dependencies.now,
                board: dependencies.replyBoard,
                state: dependencies.reminderState
            ),
            ListRemindersTool(
                store: dependencies.reminderStore,
                calendar: dependencies.calendar,
                locale: dependencies.locale,
                now: dependencies.now,
                board: dependencies.replyBoard,
                state: dependencies.reminderState
            ),
            DeleteReminderTool(
                store: dependencies.reminderStore,
                state: dependencies.reminderState,
                calendar: dependencies.calendar,
                locale: dependencies.locale,
                now: dependencies.now,
                board: dependencies.replyBoard
            ),
            MoveReminderTool(
                store: dependencies.reminderStore,
                state: dependencies.reminderState,
                calendar: dependencies.calendar,
                locale: dependencies.locale,
                now: dependencies.now,
                board: dependencies.replyBoard
            ),
        ]
    }

    static func medicineTools(_ dependencies: Dependencies) -> [any Tool] {
        [
            ShowMedicinesTool(desk: medicines(dependencies), board: dependencies.replyBoard),
            RefillMedicineTool(desk: medicines(dependencies), board: dependencies.replyBoard),
            UpdateMedicineQuantityTool(desk: medicines(dependencies), board: dependencies.replyBoard),
            ChangeMedicineDosageTool(desk: medicines(dependencies), board: dependencies.replyBoard),
            AddMedicineTool(desk: medicines(dependencies), board: dependencies.replyBoard,
                            ownerMessage: { [state = dependencies.reminderState] in state.ownerMessage }),
            RemoveMedicineTool(desk: medicines(dependencies), board: dependencies.replyBoard),
        ]
    }

    /// The medicine planner, over the phone's store and notifications.
    static func medicines(_ dependencies: Dependencies) -> MedicineDesk {
        MedicineDesk(
            store: dependencies.medicineStore,
            notifier: dependencies.medicineNotifier,
            state: dependencies.medicineState,
            calendar: dependencies.calendar,
            locale: dependencies.locale,
            now: dependencies.now
        )
    }

    /// Carries out a note delete the owner confirmed with Yes, and Undo on a saved note.
    static func noteChanges(_ dependencies: Dependencies) -> NoteChanges {
        NoteChanges(book: dependencies.noteBook, state: dependencies.noteState, images: dependencies.noteImages)
    }

    /// Carries out a delete or move the owner confirmed with Yes.
    static func changes(_ dependencies: Dependencies) -> ReminderChanges {
        ReminderChanges(
            store: dependencies.reminderStore,
            state: dependencies.reminderState,
            calendar: dependencies.calendar,
            locale: dependencies.locale,
            now: dependencies.now
        )
    }
}
