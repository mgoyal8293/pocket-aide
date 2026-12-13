import Foundation

/// One line in the conversation.
struct ChatMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case owner
        case aide
        case notice
    }

    let id = UUID()
    let role: Role
    let text: String
}
