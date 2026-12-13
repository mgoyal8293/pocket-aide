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

    @ObservationIgnored private let session: AideSession

    init(session: AideSession? = nil) {
        self.session = session ?? AideSession()
        refreshAvailability()
    }

    var canSend: Bool {
        !isResponding && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Reads the model's availability and sets the one-line notice shown above the chat.
    func refreshAvailability() {
        availabilityNotice = ModelStatus(SystemLanguageModel.default.availability).notice
    }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isResponding else { return }
        draft = ""
        messages.append(ChatMessage(role: .owner, text: text))

        refreshAvailability()
        if let notice = availabilityNotice {
            messages.append(ChatMessage(role: .notice, text: notice))
            return
        }

        isResponding = true
        defer { isResponding = false }
        let reply = await session.reply(to: text)
        messages.append(ChatMessage(role: .aide, text: reply))
    }
}
