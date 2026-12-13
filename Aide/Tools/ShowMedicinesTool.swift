import Foundation
import FoundationModels

/// Lists the owner's medicines with days left, soonest to run out first, or shows one.
struct ShowMedicinesTool: Tool {
    let name = "showMedicines"
    let description = "Shows the owner's medicines with days left, or one medicine's quantity, daily dosage and days left."

    @Generable
    struct Arguments {
        @Guide(description: "The medicine's name to show one. Leave empty to list them all.")
        var name: String?
    }

    let desk: MedicineDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        perform(name: arguments.name)
    }

    func perform(name: String?) -> String {
        let output = MedicineWords.normalized(name ?? "").isEmpty ? desk.list() : desk.show(name: name)
        return MedicineToolReply.post(output, board: board, state: desk.state)
    }
}
