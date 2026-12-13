import Foundation
import FoundationModels

/// Adds a medicine; anything not given is asked for.
struct AddMedicineTool: Tool {
    let name = "addMedicine"
    let description = "Adds a new medicine to the owner's list. Anything not given is asked for."

    @Generable
    struct Arguments {
        @Guide(description: "The medicine's name. Leave empty if not said.")
        var name: String?
        @Guide(description: "Tablets the owner has now. Leave empty if not said.")
        var quantity: Double?
        @Guide(description: "Tablets in the morning. Leave all four doses empty if none was said.")
        var morning: Double?
        @Guide(description: "Tablets in the afternoon.")
        var afternoon: Double?
        @Guide(description: "Tablets at lunch.")
        var lunch: Double?
        @Guide(description: "Tablets at dinner.")
        var dinner: Double?
    }

    let desk: MedicineDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        await perform(name: arguments.name, quantity: arguments.quantity,
                      slots: [arguments.morning, arguments.afternoon, arguments.lunch, arguments.dinner])
    }

    func perform(name: String?, quantity: Double?, slots: [Double?]) async -> String {
        let output = await desk.add(name: name, quantity: quantity, slots: slots)
        return MedicineToolReply.post(output, board: board, state: desk.state)
    }
}
