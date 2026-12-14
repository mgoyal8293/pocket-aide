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
    /// The owner's words this turn: "papa" and "twice daily" in them are kept, whatever the model
    /// passed.
    var ownerMessage: (@Sendable () -> String?)? = nil

    func call(arguments: Arguments) async throws -> String {
        await perform(name: arguments.name, quantity: arguments.quantity,
                      slots: [arguments.morning, arguments.afternoon, arguments.lunch, arguments.dinner])
    }

    /// "add papa medicine Ecosprin 75": the medicine is named for whom it is.
    static let family = ["papa", "mummy", "mom", "dad", "mother", "father", "bhaiya", "didi", "wife", "husband",
                         "son", "daughter", "beta", "beti", "nani", "dadi", "nana", "dada", "grandma", "grandpa"]

    func perform(name rawName: String?, quantity: Double?, slots rawSlots: [Double?]) async -> String {
        var name = rawName
        var slots = rawSlots
        if let message = ownerMessage?()?.lowercased() {
            let words = message.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
            if let who = Self.family.first(where: { words.contains($0) || words.contains($0 + "s") || words.contains($0 + "'s") }),
               let given = name, !given.lowercased().contains(who) {
                name = "\(given) (\(who.prefix(1).uppercased() + who.dropFirst()))"
            }
            // "twice daily", "2 times a day", "thrice": that many doses, morning first, said back.
            let count = message.contains("twice") || message.contains("2 times") || message.contains("two times") ? 2
                : message.contains("thrice") || message.contains("3 times") || message.contains("three times") ? 3 : 0
            if count > 0, slots.compactMap({ $0 }).filter({ $0 > 0 }).count != count {
                slots = count == 2 ? [1, nil, nil, 1] : [1, nil, 1, 1]
            }
        }
        var output = await desk.add(name: name, quantity: quantity, slots: slots)
        // "for 5 days": when the course ends is said, and that Friday does not stop it by itself.
        if let message = ownerMessage?()?.lowercased(),
           let match = message.range(of: "for (\\d+) days?", options: .regularExpression),
           let days = Int(message[match].filter(\.isNumber)), days > 0, days <= 365 {
            let calendar = desk.calendar
            let end = calendar.date(byAdding: .day, value: days - 1, to: calendar.startOfDay(for: desk.now())) ?? desk.now()
            let spelled = DueDateFormat.spelledOut(DueDate(date: end, hasTime: false), calendar: calendar, locale: desk.locale)
            output.text += "\n\nA \(days)-day course ends on \(spelled). Friday doesn't stop a medicine by itself yet - say \"stop \(name ?? "it")\" after the last dose."
        }
        return MedicineToolReply.post(output, board: board, state: desk.state)
    }
}
