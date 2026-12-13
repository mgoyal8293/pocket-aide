import Foundation

/// One line in the conversation.
struct ChatMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case owner
        case aide
        case notice
    }

    /// Yes and Cancel on a reply that asks before deleting or moving a reminder.
    struct Confirmation: Equatable {
        enum State: Equatable {
            case waiting
            case confirmed
            case cancelled
            /// A newer request replaced it before it was answered.
            case expired
        }

        let changeID: UUID
        var state: State = .waiting
    }

    let id = UUID()
    let role: Role
    let text: String
    var confirmation: Confirmation?
    /// Buttons under the reply: a medicine to open, or Refill, Change dosage, Update quantity.
    var actions: [ChatAction] = []
}

/// A reply from Friday: its text, the change waiting for Yes when it asks for one, and whether
/// the conversation was started fresh before it (asked for, or after a long gap).
struct AideReply: Equatable, Sendable {
    var text: String
    var confirmation: UUID?
    var startedFresh = false
    /// Buttons to show under the reply.
    var actions: [ChatAction] = []
    /// Set on the first medicine added: iOS is asked for notifications once the reply, which
    /// says why, has been shown.
    var asksNotificationPermission = false
}

extension AideReply {
    init(_ output: MedicineOutput, startedFresh: Bool) {
        self.init(
            text: output.text,
            confirmation: output.confirmation,
            startedFresh: startedFresh,
            actions: output.actions,
            asksNotificationPermission: output.asksNotificationPermission
        )
    }
}
