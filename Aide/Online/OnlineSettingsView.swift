import Observation
import SwiftUI

/// Settings > Online understanding: the Cloudflare account id and an API token limited to Workers
/// AI, kept in the Keychain and shown masked. With neither set, Friday works exactly as before.
@MainActor
@Observable
final class OnlineSettingsModel: Identifiable {
    let id = UUID()
    var accountText = ""
    var tokenText = ""
    private(set) var savedAccount: String?
    private(set) var savedToken: String?
    private(set) var status: String?

    @ObservationIgnored private let keychain: OnlineKeychain

    init(keychain: OnlineKeychain = OnlineKeychain(secrets: KeychainMailSecrets(service: OnlineKeychain.service))) {
        self.keychain = keychain
        refresh()
    }

    var isOn: Bool { savedAccount != nil && savedToken != nil }

    private func refresh() {
        savedAccount = OnlineKeychain.masked(keychain.accountID)
        savedToken = OnlineKeychain.masked(keychain.token)
    }

    func save() {
        let account = accountText.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !account.isEmpty {
            guard OnlineCredentials.isAccountID(account) else {
                status = "That doesn't look like a Cloudflare account id: it is 32 letters and digits, from the dashboard's Workers AI page."
                return
            }
            keychain.setAccountID(account)
        }
        if !token.isEmpty {
            guard OnlineCredentials.isToken(token) else {
                status = "That doesn't look like an API token. Paste the whole token, on one line."
                return
            }
            keychain.setToken(token)
        }
        accountText = ""
        tokenText = ""
        refresh()
        status = isOn
            ? "Saved in this iPhone's Keychain. Requests Friday's own rules don't understand are now checked online."
            : "Saved. Add the other one too - with only one set, nothing goes online."
    }

    func remove() {
        keychain.clear()
        refresh()
        status = "Removed. Nothing goes online; Friday works with the phone's own model and rules."
    }
}

struct OnlineSettingsView: View {
    @Bindable var model: OnlineSettingsModel
    let done: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let account = model.savedAccount {
                        LabeledContent("Saved", value: account)
                    }
                    TextField(model.savedAccount == nil ? "Account id" : "New account id", text: $model.accountText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                } header: {
                    Text("Cloudflare account id")
                }

                Section {
                    if let token = model.savedToken {
                        LabeledContent("Saved", value: token)
                    }
                    SecureField(model.savedToken == nil ? "API token" : "New API token", text: $model.tokenText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                } header: {
                    Text("Workers AI API token")
                } footer: {
                    Text("Make a token limited to Workers AI only - see the README. Both are kept in this iPhone's Keychain and never shown in full.")
                }

                Section {
                    Button("Save") { model.save() }
                        .disabled(model.accountText.trimmingCharacters(in: .whitespaces).isEmpty
                                  && model.tokenText.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Remove both", role: .destructive) { model.remove() }
                        .disabled(model.savedAccount == nil && model.savedToken == nil)
                } footer: {
                    Text("Friday's own rules answer first, with nothing sent. Only a request they don't understand goes online - its words only, with every long number replaced, never your documents, notes, mail or contacts. If the online model is slow or down, Friday answers on the phone as before.")
                }

                if let status = model.status {
                    Section {
                        Text(status)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Online understanding")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done)
                }
            }
        }
    }
}
