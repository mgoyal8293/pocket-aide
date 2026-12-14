import Foundation
import FoundationModels

/// Posts a contact tool's reply for the owner exactly as built, keeps its cards and Undo for the
/// chat, and tells the model not to reword it.
enum ContactToolReply {
    static func post(_ output: ContactOutput, board: ToolReplyBoard, state: ContactConversationState) -> String {
        board.post(output.text)
        state.noteTurn(output)
        return ToolReplyText.shown(output.text)
    }
}

/// Saves a contact from what the owner said. Every field is checked in code against his own
/// message before anything is written; a field not in his words is left out.
struct SaveContactTool: Tool {
    let name = "saveContact"
    let description = "Saves a new contact to the owner's Contacts from what they said, at once. Undo is offered."

    @Generable
    struct Arguments {
        @Guide(description: "The person's name, exactly as the owner said it. Leave empty if not said.")
        var name: String?
        @Guide(description: "Phone numbers exactly as the owner said them, separated by commas. Never add a country code.")
        var phoneNumbers: String?
        @Guide(description: "Email address, exactly as said. Leave empty if not said.")
        var email: String?
        @Guide(description: "Company, exactly as said. Leave empty if not said.")
        var company: String?
        @Guide(description: "Anything else said about the person, such as plumber. Leave empty if nothing.")
        var note: String?
    }

    let desk: ContactDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        let phones = (arguments.phoneNumbers ?? "")
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
            .flatMap { ContactWords.phones(in: $0) }
        let parse = ContactParse(
            name: Self.filled(arguments.name),
            phones: phones,
            emails: ContactWords.emails(in: arguments.email ?? ""),
            company: Self.filled(arguments.company) ?? "",
            note: Self.filled(arguments.note) ?? "",
            explicit: true)
        let output = await desk.save(parse, said: desk.state.message)
        return ContactToolReply.post(output, board: board, state: desk.state)
    }

    private static func filled(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Finds contacts by name, part of a name, company or note words, and answers what a contact's
/// number or email is.
struct FindContactsTool: Tool {
    let name = "findContacts"
    let description = "Finds the owner's contacts by name, part of a name, company or note, with their numbers."

    @Generable
    struct Arguments {
        @Guide(description: "Who to look for: a name, part of one, a company or a word such as plumber.")
        var query: String
        @Guide(description: "What the owner asked for: number, email, or details.")
        var wants: String?
    }

    let desk: ContactDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        let query = ContactWords.queryText(arguments.query)
        let wants = (arguments.wants ?? "").lowercased()
        let output: ContactOutput
        if wants.contains("mail") {
            output = await desk.ask(query, field: .email)
        } else if wants.contains("number") || wants.contains("phone") {
            output = await desk.ask(query, field: .phone)
        } else {
            output = await desk.find(query)
        }
        return ContactToolReply.post(output, board: board, state: desk.state)
    }
}

/// Adds a number, email, company or note to a contact - by default the one last talked about
/// ("add his email too").
struct AddContactDetailTool: Tool {
    let name = "addContactDetail"
    let description = "Adds a phone number, email, company or note to an existing contact."

    @Generable
    struct Arguments {
        @Guide(description: "The contact's name. Leave empty for the contact last talked about (his, her).")
        var name: String?
        @Guide(description: "Which detail: number, email, company or note.")
        var detail: String
        @Guide(description: "The new value exactly as the owner said it. Leave empty if not said.")
        var value: String?
    }

    let desk: ContactDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        let field = Self.field(arguments.detail)
        let output: ContactOutput
        if let contactID = await contact(named: arguments.name) {
            output = await desk.addDetail(field, value: arguments.value.flatMap { ContactWords.value(of: field, in: $0) },
                                          to: contactID, said: desk.state.message)
        } else {
            output = ContactOutput(text: "Which contact? Say their name.")
        }
        return ContactToolReply.post(output, board: board, state: desk.state)
    }

    /// The contact named, only if exactly one matches; with no name ("his", "her"), the one last
    /// talked about. A name that matches none or several is asked about, never guessed.
    private func contact(named name: String?) async -> String? {
        let wanted = ContactWords.queryText(name ?? "")
        let pronouns: Set<String> = ["he", "she", "him", "her", "his", "they", "them", "their", "it"]
        if !wanted.isEmpty, !pronouns.contains(wanted.lowercased()) {
            let matches = await ContactLookup(store: desk.store).contacts(named: wanted).matches
            return matches.count == 1 ? matches[0].id : nil
        }
        return desk.state.focus?.id
    }

    private static func field(_ word: String) -> ContactField {
        let lower = word.lowercased()
        if lower.contains("mail") { return .email }
        if lower.contains("company") || lower.contains("work") { return .company }
        if lower.contains("note") || lower.contains("job") { return .note }
        return .phone
    }
}
