import Foundation

/// What every medicine tool does with its output: the owner is shown the text as built, the
/// buttons and any Yes or notification question go to the chat, and the model is told to add
/// nothing.
enum MedicineToolReply {
    static func post(_ output: MedicineOutput, board: ToolReplyBoard, state: MedicineConversationState) -> String {
        board.post(output.text)
        state.noteTurn(output)
        if output.confirmation != nil {
            return ToolReplyText.confirmation(output.text, change: "removed")
        }
        return ToolReplyText.shown(output.text)
    }
}
