import Foundation
import FoundationModels

/// Offers to remove a medicine. Nothing is removed until the owner taps Yes.
struct RemoveMedicineTool: Tool {
    let name = "removeMedicine"
    let description = "Offers to remove a medicine from the owner's list. The owner must tap Yes before it is removed."

    @Generable
    struct Arguments {
        @Guide(description: "The medicine's name. Leave empty for the medicine last talked about.")
        var name: String?
    }

    let desk: MedicineDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        perform(name: arguments.name)
    }

    func perform(name: String?) -> String {
        let output = desk.offerRemoval(name: name)
        return MedicineToolReply.post(output, board: board, state: desk.state)
    }
}
