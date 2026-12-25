import SwiftUI
import UIKit

/// Cards from pictures of his sheet: one list with how many were found and how many need fixing,
/// numbers masked to the last 4 and CVVs hidden until Face ID, the columns he can change, and one
/// Yes that saves every good row.
struct SheetImportView: View {
    @Bindable var model: SheetImportModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var now = Date()

    var body: some View {
        NavigationStack {
            List {
                switch model.stage {
                case .reading:
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Reading \(model.pictures.count) picture\(model.pictures.count == 1 ? "" : "s") on the phone...")
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                case .ready, .saving:
                    listSections
                case .done:
                    resultSections
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Cards from pictures")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in
                SheetCardDetailView(model: model, id: id)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.stage == .done ? "Done" : "Cancel") {
                        model.close()
                        dismiss()
                    }
                }
                if model.stage == .ready || model.stage == .saving {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(model.readyCount == 1 ? "Yes, save 1 card" : "Yes, save \(model.readyCount) cards") {
                            Task { await model.save() }
                        }
                        .disabled(model.readyCount == 0 || model.stage == .saving)
                    }
                }
            }
        }
        .tint(Theme.accent)
        .interactiveDismissDisabled(model.stage == .saving)
        .task {
            if model.stage == .reading {
                await model.read()
            }
        }
        .task(id: model.revealedUntil) {
            // Hidden again when the 5 minutes are up.
            while model.isRevealed(at: Date()) {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
            }
            model.hide()
        }
        .onChange(of: scenePhase) { _, phase in
            // Hidden before iOS takes the app switcher's snapshot.
            if phase != .active { model.hide() }
        }
        .onDisappear { model.close() }
    }

    private var revealed: Bool { model.isRevealed(at: now) }

    @ViewBuilder
    private var listSections: some View {
        Section {
            ForEach(model.summary, id: \.self) { line in
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Theme.textPrimary)
            }
            Text(SheetImportModel.noCheckDigit)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
            if let line = model.result.first {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Theme.error)
            }
        }
        Section {
            if revealed {
                Button {
                    model.hide()
                } label: {
                    Label("Hide the numbers", systemImage: "eye.slash")
                }
            } else {
                Button {
                    Task {
                        await model.reveal()
                        now = Date()
                    }
                } label: {
                    Label("Show the numbers in full", systemImage: "faceid")
                }
            }
            if let problem = model.revealProblem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(Theme.error)
            }
        } footer: {
            Text("Face ID every time. They show for 5 minutes, then hide again.")
        }
        Section("Cards") {
            ForEach(model.cards) { card in
                HStack(alignment: .top, spacing: 10) {
                    Toggle("Save", isOn: Binding(get: { card.included }, set: { model.setIncluded(card.id, $0) }))
                        .labelsHidden()
                        .disabled(!card.isReady)
                    NavigationLink(value: card.id) {
                        SheetCardRow(card: card, revealed: revealed)
                    }
                }
            }
        }
        if let reading = model.reading {
            ForEach(Array(reading.layouts.enumerated()), id: \.offset) { layoutIndex, layout in
                Section {
                    ForEach(Array(layout.headers.enumerated()), id: \.offset) { index, header in
                        let name = header.isEmpty ? "Column \(index + 1)" : header
                        if DocumentCSVImport.isForbidden(header) {
                            LabeledContent(name, value: "Left out: never kept")
                        } else {
                            Picker(name, selection: Binding(
                                get: { index < layout.mapping.count ? layout.mapping[index] : .ignore },
                                set: { model.setColumn(layout: layoutIndex, column: index, to: $0) })) {
                                ForEach(DocumentCSVImport.Column.choices, id: \.self) { column in
                                    Text(column.label).tag(column)
                                }
                            }
                        }
                    }
                } header: {
                    let pictures = layout.pictures.map { "\($0 + 1)" }.joined(separator: ", ")
                    Text("Columns in picture\(layout.pictures.count == 1 ? "" : "s") \(pictures)")
                } footer: {
                    Text("Changing a column reads its rows again.")
                }
            }
        }
    }

    @ViewBuilder
    private var resultSections: some View {
        Section {
            ForEach(model.result, id: \.self) { line in
                Text(line)
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        if !model.fillOffers.isEmpty {
            Section {
                ForEach(model.fillOffers) { offer in
                    Text("\(offer.title) •••• \(offer.lastFour): add \(offer.adds.keys.map { $0.label.lowercased() }.sorted().joined(separator: ", "))")
                        .font(.footnote)
                }
                HStack(spacing: 12) {
                    Button("Fill in what's missing") { model.fillMissing() }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accentStrong)
                    Button("No") { model.declineFill() }
                        .buttonStyle(.bordered)
                }
            } footer: {
                Text("Only what a saved card doesn't have is added. Nothing it already has is changed.")
            }
        }
    }
}

/// One row in the list: its title, the number masked to the last 4 (in full while revealed), the
/// CVV hidden, the expiry, and what needs fixing.
private struct SheetCardRow: View {
    let card: SheetCardImport.Card
    let revealed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(card.title.isEmpty ? "Card" : card.title)
                .foregroundStyle(Theme.textPrimary)
            Text(SheetCardText.line(card, revealed: revealed))
                .font(.caption.monospaced())
                .foregroundStyle(Theme.textSecondary)
            ForEach(card.flags, id: \.self) { flag in
                Text(flag)
                    .font(.caption)
                    .foregroundStyle(Theme.error)
            }
            if card.isReady && !card.included {
                Text("Left out")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

/// How a card from a picture is shown: masked unless revealed.
enum SheetCardText {
    static func number(_ card: SheetCardImport.Card, revealed: Bool) -> String {
        guard let raw = card.raw[.cardNumber], !raw.isEmpty else { return "No number" }
        if revealed { return raw }
        return card.lastFour.isEmpty ? "••••" : "•••• \(card.lastFour)"
    }

    static func cvv(_ card: SheetCardImport.Card, revealed: Bool) -> String? {
        guard let raw = card.raw[.cvv], !raw.isEmpty else { return nil }
        return revealed ? raw : SensitiveText.hiddenCVV
    }

    static func line(_ card: SheetCardImport.Card, revealed: Bool) -> String {
        var parts = [number(card, revealed: revealed)]
        if let cvv = cvv(card, revealed: revealed) { parts.append("CVV \(cvv)") }
        if let expiry = card.raw[.expiry] { parts.append("Exp \(expiry)") }
        return parts.joined(separator: " · ")
    }
}

/// One row opened: the picture it was read from to compare with, its values (in full only while
/// revealed), and where he fixes them.
private struct SheetCardDetailView: View {
    @Bindable var model: SheetImportModel
    let id: UUID
    @State private var now = Date()

    var body: some View {
        Group {
            if let card = model.card(id) {
                List {
                    Section {
                        ForEach(card.flags, id: \.self) { flag in
                            Text(flag)
                                .foregroundStyle(Theme.error)
                        }
                        if card.flags.isEmpty {
                            Text("Nothing to fix. \(SheetImportModel.noCheckDigit)")
                                .font(.footnote)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    ForEach(card.pictures, id: \.self) { index in
                        if index < model.pictures.count, let image = UIImage(data: model.pictures[index]) {
                            Section("Picture \(index + 1)") {
                                // At its own size, so the row can be read: scroll to it.
                                ScrollView([.horizontal, .vertical]) {
                                    Image(uiImage: image)
                                }
                                .frame(height: 300)
                                .accessibilityLabel("The picture it was read from")
                            }
                        }
                    }
                    Section {
                        TextField("Title", text: Binding(get: { card.title }, set: { model.setTitle(id, $0) }))
                        if model.isRevealed(at: now) {
                            field("Card number", .cardNumber, card)
                            field("CVV", .cvv, card)
                        } else {
                            LabeledContent("Card number", value: SheetCardText.number(card, revealed: false))
                            LabeledContent("CVV", value: SheetCardText.cvv(card, revealed: false) ?? "None read")
                            Button {
                                Task {
                                    await model.reveal()
                                    now = Date()
                                }
                            } label: {
                                Label("Show in full to check or fix", systemImage: "faceid")
                            }
                        }
                        field("Expiry (MM/YY)", .expiry, card)
                        field("Name", .name, card)
                    } header: {
                        Text("Details")
                    }
                    if !card.doubts.isEmpty {
                        Section {
                            Toggle("I checked it against the picture", isOn: Binding(get: { card.checked }, set: { model.setChecked(id, $0) }))
                        }
                    }
                    Section {
                        Toggle("Save this card", isOn: Binding(get: { card.included }, set: { model.setIncluded(id, $0) }))
                    } footer: {
                        Text("A row that needs fixing is not saved until it's fixed. Turn this off to leave it out.")
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Theme.background.ignoresSafeArea())
                .navigationTitle(card.title.isEmpty ? "Card" : card.title)
                .navigationBarTitleDisplayMode(.inline)
            } else {
                Text("This row is no longer in the list.")
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func field(_ label: String, _ key: FieldKey, _ card: SheetCardImport.Card) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            TextField("Not read", text: Binding(get: { card.raw[key] ?? "" }, set: { model.update(id, key, $0) }))
                .keyboardType(key == .name ? .default : .numbersAndPunctuation)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(key == .name ? .body : .body.monospaced())
        }
    }
}
