import Foundation
import FoundationModels

/// Refill ADDS: the tablets bought are added to what is left.
struct RefillMedicineTool: Tool {
    let name = "refillMedicine"
    let description = "Refill: ADDS the number of tablets the owner bought to what is left of a medicine."

    @Generable
    struct Arguments {
        @Guide(description: "The medicine's name. Leave empty for the medicine last talked about (\"refill it\").")
        var name: String?

        @Guide(description: "How many tablets are being added. Leave empty if not said.")
        var tablets: Double?
    }

    let desk: MedicineDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        await perform(name: arguments.name, tablets: arguments.tablets)
    }

    func perform(name: String?, tablets: Double?) async -> String {
        let output = await desk.refill(name: name, tablets: tablets)
        return MedicineToolReply.post(output, board: board, state: desk.state)
    }
}
