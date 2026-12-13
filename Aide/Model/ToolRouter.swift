import Foundation

/// The areas Friday has tools for.
enum ToolDomain: Hashable, Sendable {
    case reminders
    case notes

    static let all: Set<ToolDomain> = [.reminders, .notes]
}

/// Picks which tools a message's session is given, in code, so the model's small window holds
/// only the tools that message can need. It narrows only when the message plainly belongs to one
/// area; anything unclear gets every tool, as before.
enum ToolRouter {
    /// Only words that plainly mean notes. A general question ("did I ...", "what was ...") is
    /// not narrowed, so a reminder question worded that way keeps the reminder tools.
    private static let notesCues = [
        "\\bnotes?\\b", "\\bremember that\\b", "\\bwhen did (?:i|we) last\\b", "\\blast time\\b",
    ]
    private static let remindersCues = [
        "\\bremind", "\\breminders?\\b", "\\bdue\\b", "\\boverdue\\b", "\\bmove\\b", "\\breschedule",
        "\\btomorrow\\b", "\\btoday\\b", "\\bschedule",
    ]

    static func domains(for message: String) -> Set<ToolDomain> {
        let text = message.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let notes = notesCues.contains { text.range(of: $0, options: .regularExpression) != nil }
        let reminders = remindersCues.contains { text.range(of: $0, options: .regularExpression) != nil }
        switch (notes, reminders) {
        case (true, false): return [.notes]
        case (false, true): return [.reminders]
        default: return ToolDomain.all
        }
    }
}
