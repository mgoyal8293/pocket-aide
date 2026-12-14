import Foundation
import FoundationModels

/// Changes how many tablets are taken in each slot. The stock is left alone.
struct ChangeMedicineDosageTool: Tool {
    let name = "changeMedicineDosage"
    let description = "Changes a medicine's dosage: tablets at morning, afternoon, lunch and dinner. The stock is not changed."

    @Generable
    struct Arguments {
        @Guide(description: "The medicine's name. Leave empty for the medicine last talked about.")
        var name: String?
        @Guide(description: "Tablets in the morning, for example 1 or 0.5. Leave all four empty to ask the owner.")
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
        await perform(name: arguments.name, slots: [arguments.morning, arguments.afternoon, arguments.lunch, arguments.dinner])
    }

    func perform(name: String?, slots: [Double?]) async -> String {
        let output = await desk.changeDosage(name: name, slots: slots)
        return MedicineToolReply.post(output, board: board, state: desk.state)
    }
}
