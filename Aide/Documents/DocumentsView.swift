import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

/// The Documents screen: every saved document by person, adding by scan, file, photo, paste or
/// CSV, and the way to Backup and the family list.
struct DocumentsView: View {
    @Bindable var library: DocumentLibrary
    /// A document to open straight away (tapped in the chat).
    var opening: UUID?
    /// Open the import of the pictures of a sheet of cards given in the chat.
    var startsSheetImport = false
    @Environment(\.dismiss) private var dismiss
    @State private var path: [UUID] = []
    @State private var scanning = false
    @State private var importMode: ImportMode?
    @State private var choosingPhotos = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var showingBackup = false
    @State private var showingFamily = false
    @State private var csv: CSVSheet?
    @State private var pickingSheet = false
    @State private var sheetImport: SheetImportModel?

    private enum ImportMode {
        case files, csv
    }

    private struct CSVSheet: Identifiable {
        let id = UUID()
        let table: DocumentCSVImport.Table
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let status = library.status {
                    Section {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(Theme.textPrimary)
                    }
                }
                if library.isReading {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Reading on the phone...")
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                Section {
                    Button {
                        showingBackup = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Backup", systemImage: "lock.icloud")
                            Text(library.lastBackupLine)
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    Button {
                        showingFamily = true
                    } label: {
                        Label("Family list (\(library.people.count))", systemImage: "person.2")
                    }
                }
                if library.documents.isEmpty {
                    Section {
                        Text("No documents yet. Tap + to scan one with the camera, pick pictures or PDFs (your Adobe Scan files too), paste one, import rows from your sheet saved as CSV, or save every card from pictures of the sheet.")
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                ForEach(library.people.filter { person in library.documents.contains { $0.person == person } }, id: \.self) { person in
                    Section(person == DocumentPeople.me ? "Yours" : person) {
                        ForEach(library.documents.filter { $0.person == person }) { document in
                            NavigationLink(value: document.id) {
                                DocumentRow(document: document)
                            }
                        }
                    }
                }
                let others = library.documents.filter { document in !library.people.contains(document.person) }
                if !others.isEmpty {
                    Section("Others") {
                        ForEach(others) { document in
                            NavigationLink(value: document.id) {
                                DocumentRow(document: document)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Documents")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in
                DocumentDetailView(library: library, id: id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    addMenu
                }
            }
            .sheet(isPresented: Binding(get: { library.current != nil }, set: { if !$0 { library.cancelQueue() } })) {
                DocumentConfirmView(library: library)
            }
            .fullScreenCover(isPresented: $scanning) {
                DocumentScanner { pages in
                    scanning = false
                    guard !pages.isEmpty, let pdf = DocumentScanner.pdf(from: pages) else { return }
                    Task { await library.read([(files: [PendingFile(data: pdf, type: .pdf)], pasted: "", name: nil)]) }
                }
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: Binding(get: { importMode != nil }, set: { if !$0 { importMode = nil } }),
                          allowedContentTypes: importMode == .csv ? [.commaSeparatedText, .plainText] : [.pdf, .image],
                          allowsMultipleSelection: importMode != .csv) { result in
                let mode = importMode
                importMode = nil
                guard case .success(let urls) = result else { return }
                if mode == .csv {
                    readCSV(urls.first)
                } else {
                    readFiles(urls)
                }
            }
            .photosPicker(isPresented: $choosingPhotos, selection: $pickedPhotos, maxSelectionCount: 20, matching: .images)
            .onChange(of: pickedPhotos) { _, items in
                guard !items.isEmpty else { return }
                pickedPhotos = []
                if pickingSheet {
                    pickingSheet = false
                    Task {
                        // Held in memory for the list only: no copy is written anywhere.
                        var datas: [Data] = []
                        for item in items {
                            if let data = try? await item.loadTransferable(type: Data.self) {
                                datas.append(data)
                            }
                        }
                        guard !datas.isEmpty else {
                            library.status = "Those pictures couldn't be opened."
                            return
                        }
                        sheetImport = SheetImportModel(library: library, pictures: datas)
                    }
                    return
                }
                Task {
                    var batch: [(files: [PendingFile], pasted: String, name: String?)] = []
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self) {
                            batch.append((files: [PendingFile(data: DocumentScanner.jpeg(data), type: .image)], pasted: "", name: nil))
                        }
                    }
                    await library.read(batch)
                }
            }
            .sheet(isPresented: $showingBackup) {
                BackupView(library: library)
            }
            .sheet(isPresented: $showingFamily) {
                FamilyView(library: library)
            }
            .sheet(item: $csv) { sheet in
                CSVImportView(library: library, table: sheet.table)
            }
            .sheet(item: $sheetImport) { model in
                SheetImportView(model: model)
            }
        }
        .tint(Theme.accent)
        .onAppear {
            library.reload()
            if let line = SheetImportJournal.interrupted(library.dependencies.appDefaults) {
                library.status = line
            }
            if let opening, library.document(opening) != nil {
                path = [opening]
            }
            if startsSheetImport, let given = library.dependencies.sheetInbox.take() {
                sheetImport = SheetImportModel(library: library, pictures: given.pictures, rows: given.rows)
            }
        }
    }

    private var addMenu: some View {
        Menu {
            if VNDocumentCameraViewController.isSupported {
                Button {
                    scanning = true
                } label: {
                    Label("Scan with the camera", systemImage: "doc.viewfinder")
                }
            }
            Button {
                importMode = .files
            } label: {
                Label("Pick PDFs or pictures", systemImage: "folder")
            }
            Button {
                pickingSheet = false
                choosingPhotos = true
            } label: {
                Label("Pick from Photos", systemImage: "photo.on.rectangle")
            }
            Button {
                paste()
            } label: {
                Label("Paste", systemImage: "doc.on.clipboard")
            }
            Button {
                importMode = .csv
            } label: {
                Label("Import rows from a CSV", systemImage: "tablecells")
            }
            Button {
                pickingSheet = true
                choosingPhotos = true
            } label: {
                Label("Cards from pictures of a sheet", systemImage: "photo.stack")
            }
        } label: {
            Image(systemName: "plus")
        }
        .disabled(library.isReading)
        .accessibilityLabel("Add a document")
    }

    private func paste() {
        let board = UIPasteboard.general
        if let image = board.image, let jpeg = image.jpegData(compressionQuality: 0.9) {
            Task { await library.read([(files: [PendingFile(data: jpeg, type: .image)], pasted: board.string ?? "", name: nil)]) }
        } else if let text = board.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Task { await library.read([(files: [], pasted: text, name: nil)]) }
        } else {
            library.status = "There's nothing to paste. Copy a picture or the document's text first."
        }
    }

    private func readFiles(_ urls: [URL]) {
        var batch: [(files: [PendingFile], pasted: String, name: String?)] = []
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            let isPDF = url.pathExtension.lowercased() == "pdf"
            batch.append((files: [PendingFile(data: isPDF ? data : DocumentScanner.jpeg(data), type: isPDF ? .pdf : .image)],
                          pasted: "", name: url.deletingPathExtension().lastPathComponent))
        }
        if batch.count < urls.count {
            library.status = "\(urls.count - batch.count) file\(urls.count - batch.count == 1 ? "" : "s") couldn't be opened."
        }
        Task { await library.read(batch) }
    }

    private func readCSV(_ url: URL?) {
        guard let url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              let table = DocumentCSVImport.table(text)
        else {
            library.status = "That file couldn't be read as CSV. In Excel, use File > Save As > CSV."
            return
        }
        csv = CSVSheet(table: table)
    }
}

/// One document in the list: title, kind and the first masked line.
private struct DocumentRow: View {
    let document: StoredDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(document.title)
                .foregroundStyle(Theme.textPrimary)
            Text(([document.kind.title] + document.shownLines().prefix(1).map { "\($0.label) \($0.value)" }).joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

// MARK: Confirming a new document

/// A document read and labelled, before it is saved: the kind and whose it is are one tap each;
/// a field code is unsure of is asked about in one short question.
struct DocumentConfirmView: View {
    @Bindable var library: DocumentLibrary
    @State private var draft: DocumentDraft?
    @State private var edits: [FieldKey: String] = [:]

    var body: some View {
        NavigationStack {
            Form {
                if let draft {
                    content(draft)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(library.progress.map { "New document, \($0)" } ?? "New document")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") {
                        library.skipCurrent()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                    .disabled(draft == nil)
                }
            }
        }
        .tint(Theme.accent)
        .interactiveDismissDisabled()
        .task(id: library.current?.id) {
            draft = library.current
            edits = [:]
        }
    }

    @ViewBuilder
    private func content(_ current: DocumentDraft) -> some View {
        if let name = current.sourceName {
            Section {
                Text(name)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        if let file = current.files.first {
            Section {
                FilePreview(data: file.data, type: file.type)
                    .frame(maxHeight: 220)
            }
        }
        if let problem = current.problem {
            Section {
                Text("I couldn't read the text (\(problem)). Fill in what you need below.")
                    .font(.footnote)
                    .foregroundStyle(Theme.error)
            }
        }
        if let question = current.question {
            Section {
                Text(question)
                    .foregroundStyle(Theme.textPrimary)
                HStack(spacing: 12) {
                    Button("Yes") { draft?.confirmUnsure() }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accentStrong)
                    Button("No") { draft?.rejectUnsure() }
                        .buttonStyle(.bordered)
                }
            }
        }
        Section {
            Picker("Kind", selection: Binding(get: { draft?.kind ?? .other }, set: { draft?.kind = $0 })) {
                ForEach(DocumentKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            Picker("Whose", selection: Binding(get: { draft?.person ?? DocumentPeople.me }, set: { draft?.person = $0 })) {
                ForEach(peopleChoices(current), id: \.self) { person in
                    Text(person == DocumentPeople.me ? "Mine" : person).tag(person)
                }
            }
            TextField("Title", text: Binding(get: { draft?.title ?? "" }, set: { draft?.title = $0 }))
        } footer: {
            if current.kindIsGuess {
                Text("The kind is a guess - change it if it's wrong.")
            }
        }
        Section {
            ForEach(current.kind.fields) { key in
                fieldRow(key, current: current)
            }
        } header: {
            Text("Details")
        } footer: {
            Text("Every detail must be in the scan or typed by you; anything else is left out. Never type a PIN or a password - Friday doesn't keep them.")
        }
    }

    @ViewBuilder
    private func fieldRow(_ key: FieldKey, current: DocumentDraft) -> some View {
        let binding = Binding<String>(
            get: { edits[key] ?? current.values[key] ?? "" },
            set: { edits[key] = $0 })
        VStack(alignment: .leading, spacing: 2) {
            Text(key.label)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            if key == .cvv {
                SecureField("Type it if you want it kept", text: binding)
                    .keyboardType(.numberPad)
            } else {
                TextField("Not found", text: binding)
                    .keyboardType(key == .statementDay || key == .dueDay ? UIKeyboardType.numberPad : UIKeyboardType.default)
                    .textInputAutocapitalization(key == .ifsc || key == .number
                                                 ? TextInputAutocapitalization.characters : TextInputAutocapitalization.sentences)
                    .autocorrectionDisabled()
            }
        }
    }

    private func peopleChoices(_ current: DocumentDraft) -> [String] {
        library.people.contains(current.person) ? library.people : library.people + [current.person]
    }

    private func save() {
        guard var current = draft else { return }
        for (key, value) in edits where value != (current.values[key] ?? "") {
            current.set(key, value)
        }
        // A question not answered keeps the field: he saw it and saved.
        current.unsure = []
        library.updateCurrent(current)
        library.saveCurrent()
    }
}

// MARK: A saved document

/// A saved document: the scan, the details with numbers masked, Reveal (Face ID every time; the
/// full numbers and the CVV for 5 minutes), Copy (cleared after 60 seconds), Share as text, file
/// or both, change and delete.
struct DocumentDetailView: View {
    let library: DocumentLibrary
    let id: UUID
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var window = RevealWindow()
    @State private var now = Date()
    @State private var problem: String?
    @State private var sharing: ShareItems?
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var copied: String?

    var body: some View {
        Group {
            if let document = library.document(id) {
                List {
                    if let file = document.files.first {
                        Section {
                            FilePreview(url: library.fileURL(file), type: file.type)
                                .frame(minHeight: 220, maxHeight: 360)
                        }
                    }
                    details(document)
                    revealSection(document)
                    shareSection(document)
                    Section {
                        Button("Change kind, whose or title") { editing = true }
                        Button("Delete", role: .destructive) { confirmingDelete = true }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Theme.background.ignoresSafeArea())
                .navigationTitle(document.title)
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $editing) {
                    DocumentEditView(library: library, document: document)
                }
                .confirmationDialog("Delete \(document.title)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) {
                        library.delete(document.id)
                        dismiss()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Its scan and numbers are deleted from this iPhone and from the next backup.")
                }
            } else {
                Text("This document is no longer saved.")
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .sheet(item: $sharing) { items in
            ShareSheet(items: items.items)
        }
        .task(id: window.until) {
            // Hidden again when the 5 minutes are up.
            while window.isOpen(at: Date()) {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
            }
            if window.secrets != nil { window.close() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Hidden before iOS takes the app switcher's snapshot.
            if phase != .active { window.close() }
        }
        .onDisappear { window.close() }
    }

    private var revealed: [String: String]? { window.shown(at: now) }

    @ViewBuilder
    private func details(_ document: StoredDocument) -> some View {
        Section {
            LabeledContent("Kind", value: document.kind.title)
            LabeledContent("Whose", value: document.person == DocumentPeople.me ? "Mine" : document.person)
            ForEach(Array((revealed.map { document.revealedLines($0) } ?? document.shownLines()).enumerated()), id: \.offset) { _, line in
                HStack {
                    LabeledContent(line.label, value: line.value)
                        .font(isSensitive(line.label) ? .body.monospaced() : .body)
                    if let revealed, let key = sensitiveKey(line.label), let full = revealed[key.rawValue] {
                        Button {
                            SecureClipboard.copy(full)
                            copied = key.label
                        } label: {
                            Image(systemName: copied == key.label ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Copy \(key.label.lowercased())")
                    }
                }
            }
        } footer: {
            if copied != nil {
                Text("Copied. It stays on this iPhone only and clears from the clipboard in 60 seconds.")
            }
        }
    }

    @ViewBuilder
    private func revealSection(_ document: StoredDocument) -> some View {
        if !document.lastFour.isEmpty {
            Section {
                if revealed != nil {
                    Button {
                        window.close()
                    } label: {
                        Label("Hide now (\(Self.countdown(window.remaining(at: now))) left)", systemImage: "eye.slash")
                    }
                } else {
                    Button {
                        Task { await reveal(document) }
                    } label: {
                        Label("Reveal full numbers", systemImage: "faceid")
                    }
                }
                if let problem {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(Theme.error)
                }
            } footer: {
                Text("Face ID every time. They show for 5 minutes, then hide again.")
            }
        }
    }

    @ViewBuilder
    private func shareSection(_ document: StoredDocument) -> some View {
        Section {
            Button {
                sharing = ShareItems(items: [DocumentShareText.text(document, revealed: revealed)])
            } label: {
                Label("Share details as text", systemImage: "text.bubble")
            }
            if let file = document.files.first, let url = shareCopy(file, document: document) {
                Button {
                    sharing = ShareItems(items: [url])
                } label: {
                    Label("Share the \(file.type == .pdf ? "PDF" : "picture")", systemImage: "doc")
                }
                Button {
                    sharing = ShareItems(items: [DocumentShareText.text(document, revealed: revealed), url])
                } label: {
                    Label("Share both", systemImage: "square.and.arrow.up")
                }
            }
        } footer: {
            Text(revealed == nil ? "The text has the numbers masked. Tap Reveal first to share them in full." : "The text has the full numbers while they are revealed.")
        }
    }

    private func reveal(_ document: StoredDocument) async {
        problem = nil
        do {
            let secrets = try await library.reveal(document.id)
            now = Date()
            window.open(secrets, at: now)
        } catch {
            problem = "Not shown: \(error.localizedDescription)."
        }
    }

    /// The file under a readable name ("PAN card - brother.pdf") in a temporary folder, for sharing.
    private func shareCopy(_ file: DocumentFile, document: StoredDocument) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share", isDirectory: true)
        let safe = "\(document.title) - \(document.person)".replacingOccurrences(of: "/", with: "-")
        let target = folder.appendingPathComponent(safe).appendingPathExtension(file.type == .pdf ? "pdf" : "jpg")
        guard let data = library.vault.fileData(file.name) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? data.write(to: target, options: [.atomic, .completeFileProtection])) != nil else { return nil }
        return target
    }

    private func isSensitive(_ label: String) -> Bool { sensitiveKey(label) != nil }

    private func sensitiveKey(_ label: String) -> FieldKey? {
        FieldKey.allCases.first { $0.label == label && $0.isSensitive }
    }

    static func countdown(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// Changing a document's kind, whose it is and its title.
private struct DocumentEditView: View {
    let library: DocumentLibrary
    let document: StoredDocument
    @Environment(\.dismiss) private var dismiss
    @State private var kind: DocumentKind
    @State private var person: String
    @State private var title: String

    init(library: DocumentLibrary, document: StoredDocument) {
        self.library = library
        self.document = document
        _kind = State(initialValue: document.kind)
        _person = State(initialValue: document.person)
        _title = State(initialValue: document.title)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Kind", selection: $kind) {
                    ForEach(DocumentKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                Picker("Whose", selection: $person) {
                    ForEach(library.people.contains(person) ? library.people : library.people + [person], id: \.self) { person in
                        Text(person == DocumentPeople.me ? "Mine" : person).tag(person)
                    }
                }
                TextField("Title", text: $title)
            }
            .navigationTitle("Change")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        library.change(document, kind: kind, person: person, title: title)
                        dismiss()
                    }
                }
            }
        }
        .tint(Theme.accent)
    }
}

// MARK: Family

/// "me" and the people documents can belong to.
struct FamilyView: View {
    @Bindable var library: DocumentLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(library.people, id: \.self) { person in
                        Text(person == DocumentPeople.me ? "Me" : person)
                    }
                    .onDelete { offsets in
                        for index in offsets where library.people[index] != DocumentPeople.me {
                            library.removePerson(library.people[index])
                        }
                    }
                } footer: {
                    Text("Asking for a document without naming anyone means yours. Name someone (\"brother's PAN\") for theirs.")
                }
                Section {
                    HStack {
                        TextField("Add someone, like brother or Priya", text: $newName)
                        Button("Add") {
                            library.addPerson(newName)
                            newName = ""
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .navigationTitle("Family list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
    }
}

// MARK: CSV

/// Rows from his sheet: each column mapped to a field, then every row confirmed like a scan.
struct CSVImportView: View {
    let library: DocumentLibrary
    let table: DocumentCSVImport.Table
    @Environment(\.dismiss) private var dismiss
    @State private var mapping: [DocumentCSVImport.Column]
    @State private var defaultKind: DocumentKind?

    init(library: DocumentLibrary, table: DocumentCSVImport.Table) {
        self.library = library
        self.table = table
        _mapping = State(initialValue: DocumentCSVImport.guessMapping(table.headers))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("\(table.rows.count) row\(table.rows.count == 1 ? "" : "s"). Check where each column goes; you confirm every row before it is saved.")
                        .font(.footnote)
                }
                Section("Columns") {
                    ForEach(Array(table.headers.enumerated()), id: \.offset) { index, header in
                        if DocumentCSVImport.isForbidden(header) {
                            LabeledContent(header.isEmpty ? "Column \(index + 1)" : header, value: "Left out: never kept")
                        } else {
                            Picker(header.isEmpty ? "Column \(index + 1)" : header, selection: $mapping[index]) {
                                ForEach(DocumentCSVImport.Column.choices, id: \.self) { column in
                                    Text(column.label).tag(column)
                                }
                            }
                        }
                    }
                }
                Section {
                    Picker("Kind when the sheet doesn't say", selection: $defaultKind) {
                        Text("Work it out").tag(DocumentKind?.none)
                        ForEach(DocumentKind.allCases) { kind in
                            Text(kind.title).tag(DocumentKind?.some(kind))
                        }
                    }
                }
            }
            .navigationTitle("Import CSV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Read rows") {
                        let result = DocumentCSVImport.drafts(table, mapping: mapping, defaultKind: defaultKind,
                                                              people: library.people, calendar: library.dependencies.calendar)
                        let notes = result.notes + ["\(result.drafts.count) row\(result.drafts.count == 1 ? "" : "s") to confirm."]
                        library.status = notes.joined(separator: " ")
                        dismiss()
                        library.enqueue(result.drafts)
                    }
                }
            }
        }
        .tint(Theme.accent)
    }
}

// MARK: Pieces

/// A picture or the first pages of a PDF.
struct FilePreview: View {
    var data: Data?
    var url: URL?
    let type: DocumentFile.FileType

    init(data: Data, type: DocumentFile.FileType) {
        self.data = data
        self.type = type
    }

    init(url: URL, type: DocumentFile.FileType) {
        self.url = url
        self.type = type
    }

    var body: some View {
        switch type {
        case .image:
            if let image = (data ?? url.flatMap { try? Data(contentsOf: $0) }).flatMap(UIImage.init(data:)) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("The scan")
            } else {
                Label("Picture not found", systemImage: "photo")
                    .foregroundStyle(Theme.textSecondary)
            }
        case .pdf:
            PDFPreview(data: data, url: url)
                .accessibilityLabel("The PDF")
        }
    }
}

private struct PDFPreview: UIViewRepresentable {
    let data: Data?
    let url: URL?

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = data.flatMap(PDFDocument.init(data:)) ?? url.flatMap(PDFDocument.init(url:))
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

struct ShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

/// The system share sheet with text, a file, or both.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The document camera. Its pages become one PDF.
struct DocumentScanner: UIViewControllerRepresentable {
    let onFinish: ([UIImage]) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: ([UIImage]) -> Void

        init(onFinish: @escaping ([UIImage]) -> Void) {
            self.onFinish = onFinish
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            onFinish((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onFinish([])
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            onFinish([])
        }
    }

    /// The scanned pages as one PDF, each page the size of its picture.
    static func pdf(from pages: [UIImage]) -> Data? {
        guard let first = pages.first else { return nil }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: first.size))
        return renderer.pdfData { context in
            for page in pages {
                let bounds = CGRect(origin: .zero, size: page.size)
                context.beginPage(withBounds: bounds, pageInfo: [:])
                page.draw(in: bounds)
            }
        }
    }

    /// A picture kept as a JPEG no larger than the notes' pictures are.
    static func jpeg(_ data: Data) -> Data {
        guard let image = UIImage(data: data) else { return data }
        let longest = max(image.size.width, image.size.height, 1)
        let scale = min(1, NoteImageStore.largestSide / longest)
        let sized = scale < 1
            ? (image.preparingThumbnail(of: CGSize(width: image.size.width * scale, height: image.size.height * scale)) ?? image)
            : image
        return sized.jpegData(compressionQuality: 0.85) ?? data
    }
}
