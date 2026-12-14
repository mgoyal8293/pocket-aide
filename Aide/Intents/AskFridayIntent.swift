import AppIntents
import EventKit
import Photos
import SwiftUI

/// "Ask Friday": the action put on the Action Button. It asks for the request by voice, runs it
/// through the chat's own path (`ChatViewModel.ask`, the same session, router and tools), and
/// answers with a spoken dialog and a small snippet, without bringing Friday to the front.
///
/// Friday is opened only when it has to be: a reply that asks Yes or Cancel (a delete, a move,
/// removing a medicine) opens on that question and nothing is changed from here; a message to send
/// opens Friday, which opens WhatsApp or the message composer with the words filled in; a request that
/// may touch Reminders before iOS has asked for access runs with Friday open, where iOS can ask;
/// and if the system cannot ask for the request, Friday opens listening instead.
struct AskFridayIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Friday"
    static let description = IntentDescription(
        "Say what you want. Friday does it the same way as in the chat and answers here.")

    /// Runs in the background; moves to the front only when `continueInForeground` is called.
    static let supportedModes: IntentModes = [.background, .foreground(.deferred)]

    /// Notes, medicines and reminders are personal, so the phone must be unlocked.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Request", requestValueDialog: "What would you like?")
    var request: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Ask Friday \(\.$request)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let chat = SharedChat.model
        guard let text = try await heardRequest() else {
            chat.requestListening()
            do {
                try await continueInForeground(nil, alwaysConfirm: false)
            } catch {
                // Not left waiting: a later, unrelated open must not start the mic.
                _ = chat.takeListenRequest()
                let line = "Open Friday and tap the mic to speak your request."
                return .result(dialog: "\(line)", view: AskFridaySnippet(request: nil, reply: line))
            }
            let line = "Friday is listening."
            return .result(dialog: "\(line)", view: AskFridaySnippet(request: nil, reply: line))
        }

        let remindersUndecided = EKEventStore.authorizationStatus(for: .reminder) == .notDetermined
        let photosUndecided = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined
        if AskFridayPlan.needsAppFirst(text, remindersUndecided: remindersUndecided, photosUndecided: photosUndecided) {
            // If Friday cannot come forward, the request still runs; the reply then says how to
            // allow Reminders, as it does in the chat.
            try? await continueInForeground(nil, alwaysConfirm: false)
        }

        switch AskFridayPlan.step(for: await chat.ask(text)) {
        case .reply(let dialog, let shown):
            return .result(dialog: "\(dialog)", view: AskFridaySnippet(request: text, reply: shown))
        case .openForConfirm(let dialog, let shown):
            // The question is already in the chat with its Yes and Cancel buttons.
            try? await continueInForeground(nil, alwaysConfirm: false)
            return .result(dialog: "\(dialog)", view: AskFridaySnippet(request: text, reply: shown))
        case .openForMessage(let dialog, let shown):
            // WhatsApp and the message composer open only with Friday in front; the chat opens
            // the message there. If Friday cannot come forward, nothing opens later by surprise.
            do {
                try await continueInForeground(nil, alwaysConfirm: false)
            } catch {
                _ = chat.takePendingSend()
                let line = "Open Friday to send it: the message is in the chat."
                return .result(dialog: "\(line)", view: AskFridaySnippet(request: text, reply: shown + "\n\n" + line))
            }
            return .result(dialog: "\(dialog)", view: AskFridaySnippet(request: text, reply: shown))
        }
    }

    /// The request given, or asked for now by voice. Nil when the system could not ask or
    /// nothing was said.
    @MainActor
    private func heardRequest() async throws -> String? {
        if let given = AskFridayPlan.request(from: request) {
            return given
        }
        do {
            let heard: String? = try await $request.requestValue("\(AskFridayPlan.askDialog)")
            return AskFridayPlan.request(from: heard)
        } catch let cancelled as CancellationError {
            throw cancelled
        } catch {
            return nil
        }
    }
}

/// The small view shown with the answer: what was asked, then Friday's reply.
struct AskFridaySnippet: View {
    let request: String?
    let reply: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let request {
                Text(request)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Text(reply)
                .font(.body)
                .lineLimit(24)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}
