import Observation
import SwiftUI

/// Settings > Gmail: the OAuth client ID (pasted once, kept in the Keychain), the accounts signed
/// in with Sign out, Add account, Sign in again when Google ended a sign-in, the morning notice,
/// and Sign out everywhere.
@MainActor
@Observable
final class GmailSettingsModel: Identifiable {
    let id = UUID()
    var clientIDText: String
    private(set) var savedClientID: Bool
    private(set) var accounts: [MailAccount]
    private(set) var status: String?
    private(set) var busy = false
    var noticeOn: Bool
    var noticeTime: Date

    @ObservationIgnored private let auth: GoogleAuth
    @ObservationIgnored private let digests: any MailDigestStore
    @ObservationIgnored private let mailState: MailConversationState
    @ObservationIgnored private let changed: () -> Void

    init(auth: GoogleAuth, digests: any MailDigestStore, mailState: MailConversationState, changed: @escaping () -> Void) {
        self.auth = auth
        self.digests = digests
        self.mailState = mailState
        self.changed = changed
        let clientID = auth.keychain.clientID
        clientIDText = clientID ?? ""
        savedClientID = clientID != nil
        accounts = auth.keychain.accounts
        let settings = MailNotice.Settings.read()
        noticeOn = settings.on
        var parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        parts.hour = settings.hour
        parts.minute = settings.minute
        noticeTime = Calendar.current.date(from: parts) ?? Date()
    }

    var canSignIn: Bool { savedClientID && !busy }

    func saveClientID() {
        let text = clientIDText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GoogleOAuth.isClientID(text) else {
            status = "That doesn't look like an iOS client ID. It ends in .apps.googleusercontent.com."
            return
        }
        auth.keychain.setClientID(text)
        clientIDText = text
        savedClientID = true
        status = "Client ID saved in this iPhone's Keychain. Now tap Add account."
    }

    func addAccount() async {
        await signIn(hint: nil)
    }

    func signInAgain(_ account: String) async {
        await signIn(hint: account)
    }

    private func signIn(hint: String?) async {
        guard canSignIn else { return }
        busy = true
        defer { busy = false }
        do {
            let address = try await auth.signIn(loginHint: hint)
            status = "Signed in to \(address)."
        } catch {
            status = "Not signed in: \(MailDesk.reason(error))."
        }
        accounts = auth.keychain.accounts
        changed()
    }

    func signOut(_ account: String) async {
        busy = true
        defer { busy = false }
        await auth.signOut(account)
        digests.save(digests.digests().filter { $0.account.lowercased() != account.lowercased() })
        accounts = auth.keychain.accounts
        status = "Signed out of \(account). Its mail lines on this iPhone are deleted."
        changed()
    }

    /// Every account signed out, every token and every cached mail line deleted.
    func signOutEverywhere() async {
        busy = true
        defer { busy = false }
        await auth.signOutEverywhere()
        digests.deleteAll()
        mailState.reset()
        accounts = auth.keychain.accounts
        status = "Signed out everywhere. Every token and every mail line kept on this iPhone is deleted."
        changed()
    }

    func noticeChanged() async {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: noticeTime)
        if noticeOn, !(await MailNotice.requestPermission()) {
            noticeOn = false
            status = "Notifications are off for Friday. Allow them in Settings > Notifications > Friday."
        }
        MailNotice.Settings(on: noticeOn, hour: parts.hour ?? 8, minute: parts.minute ?? 0).write()
        await MailNotice.schedule()
    }
}

struct GmailSettingsView: View {
    @Bindable var model: GmailSettingsModel
    let done: () -> Void
    @State private var confirmingSignOutEverywhere = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("1234-abc.apps.googleusercontent.com", text: $model.clientIDText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    Button("Save client ID") { model.saveClientID() }
                        .disabled(model.busy || model.clientIDText.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("OAuth client ID")
                } footer: {
                    Text("The iOS client from your Google Cloud project. It is kept in this iPhone's Keychain only. Friday reads, searches and opens your mail, and sends an email only after you tap Yes.")
                }

                Section {
                    ForEach(model.accounts) { account in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(account.address)
                                .font(.body)
                            if account.needsSignIn {
                                Text("Google ended this sign-in. Apps in testing are signed out after 7 days.")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.textSecondary)
                                Button("Sign in to \(account.address) again") {
                                    Task { await model.signInAgain(account.address) }
                                }
                                .disabled(!model.canSignIn)
                            }
                            Button("Sign out", role: .destructive) {
                                Task { await model.signOut(account.address) }
                            }
                            .disabled(model.busy)
                            .font(.footnote)
                        }
                        .padding(.vertical, 2)
                    }
                    Button {
                        Task { await model.addAccount() }
                    } label: {
                        Label("Add account", systemImage: "plus.circle")
                    }
                    .disabled(!model.canSignIn)
                } header: {
                    Text("Accounts")
                } footer: {
                    Text(model.savedClientID ? "Each account signs in with Google's own page." : "Save the client ID first.")
                }

                Section {
                    Toggle("Morning mail notice", isOn: $model.noticeOn)
                    if model.noticeOn {
                        DatePicker("Time", selection: $model.noticeTime, displayedComponents: .hourAndMinute)
                    }
                } footer: {
                    Text("\"Mail summary ready - 4 need you\" at this time. If iOS gives Friday no time in the background, the summary is built when you open Friday.")
                }

                Section {
                    Button("Sign out everywhere", role: .destructive) {
                        confirmingSignOutEverywhere = true
                    }
                    .disabled(model.busy || model.accounts.isEmpty)
                } footer: {
                    Text("Signs out every account and deletes every token and every mail line kept on this iPhone.")
                }

                if let status = model.status {
                    Section {
                        Text(status)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Gmail")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done)
                }
                if model.busy {
                    ToolbarItem(placement: .topBarLeading) {
                        ProgressView()
                    }
                }
            }
            .onChange(of: model.noticeOn) {
                Task { await model.noticeChanged() }
            }
            .onChange(of: model.noticeTime) {
                Task { await model.noticeChanged() }
            }
            .confirmationDialog("Sign out of every Gmail account?", isPresented: $confirmingSignOutEverywhere, titleVisibility: .visible) {
                Button("Sign out everywhere", role: .destructive) {
                    Task { await model.signOutEverywhere() }
                }
            } message: {
                Text("Every token and every mail line on this iPhone is deleted.")
            }
        }
    }
}
