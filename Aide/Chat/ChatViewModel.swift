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
        if reply.confirmation != nil {
            expireWaitingConfirmations()
        }
        messages.append(ChatMessage(
            role: .aide,
            text: reply.text,
            confirmation: reply.confirmation.map { ChatMessage.Confirmation(changeID: $0) }
        ))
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
    }

    /// Only the newest request keeps its buttons; an older one can no longer be answered.
    private func expireWaitingConfirmations() {
        for index in messages.indices where messages[index].confirmation?.state == .waiting {
            messages[index].confirmation?.state = .expired
        }
    }
}
