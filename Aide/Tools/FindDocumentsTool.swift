import Foundation
import FoundationModels

/// The model's way to find a saved document when code could not read the request. The reply is
/// built in code and shown with masked numbers; the model is told only how many were shown, so no
/// document's details - masked or not - ever reach it.
struct FindDocumentsTool: Tool {
    let name = "findDocuments"
    let description = "Shows the owner's saved document of one kind, such as an Aadhaar card, PAN card, passport, bank account, credit card, insurance policy or bill."

    @Generable
    struct Arguments {
        @Guide(description: "The kind of document, one of: aadhaar, pan, passport, drivingLicence, voterID, bankAccount, card, healthInsurance, termInsurance, waterBill, propertyTax, otherBill, other")
        var kind: String

        @Guide(description: "Whose it is as the owner said it, for example: brother, or: mom. Leave empty for the owner's own.")
        var person: String?
    }

    let desk: DocumentDesk
    let state: DocumentConversationState
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        let output = perform(kind: arguments.kind, person: arguments.person)
        return ToolReplyText.shown(Self.modelLine(output))
    }

    func perform(kind: String, person: String?) -> DocumentOutput {
        let chosen = DocumentKind(rawValue: kind) ?? DocumentIntake.acceptedKind(kind)
        let output = desk.find(kind: chosen, person: person?.isEmpty == true ? nil : person)
        state.show(output)
        board.post(output.text)
        return output
    }

    /// All the model learns: a count, never a field.
    static func modelLine(_ output: DocumentOutput) -> String {
        output.cards.isEmpty ? "No document was found." : "\(output.cards.count) document\(output.cards.count == 1 ? "" : "s") shown on screen."
    }
}

/// The documents shown this turn, for their cards under the reply.
final class DocumentConversationState: @unchecked Sendable {
    private let lock = NSLock()
    private var shown: DocumentOutput?
    private var _lastPerson: String?

    init() {}

    func show(_ output: DocumentOutput) {
        lock.withLock {
            shown = output
            if let person = output.person { _lastPerson = person }
        }
    }

    /// Whose documents were talked about last, for "and his aadhaar". Kept across turns.
    var lastPerson: String? {
        lock.withLock { _lastPerson }
    }

    func setLastPerson(_ person: String?) {
        lock.withLock { _lastPerson = person }
    }

    /// What was shown since the last call, emptying it.
    func take() -> DocumentOutput? {
        lock.withLock {
            defer { shown = nil }
            return shown
        }
    }
}
