import Foundation
import FoundationModels

/// Update quantity REPLACES: the total the owner states becomes the stock.
struct UpdateMedicineQuantityTool: Tool {
    let name = "updateMedicineQuantity"
    let description = "Update quantity: REPLACES a medicine's stock with the actual total the owner states (not a refill)."

    @Generable
    struct Arguments {
        @Guide(description: "The medicine's name. Leave empty for the medicine last talked about.")
        var name: String?

        @Guide(description: "The actual total number of tablets the owner has now. Leave empty if not said.")
        var total: Double?
    }

    let desk: MedicineDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        await perform(name: arguments.name, total: arguments.total)
    }

    func perform(name: String?, total: Double?) async -> String {
        let output = await desk.updateQuantity(name: name, total: total)
        return MedicineToolReply.post(output, board: board, state: desk.state)
    }
}
