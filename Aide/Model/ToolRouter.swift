import Foundation

/// The areas Friday has tools for.
enum ToolDomain: Hashable, Sendable {
    case reminders
    case notes
    case medicines
    case news

    /// What an unclear message is given. News joins only when the message names news or
    /// headlines, so its tool never takes room in the model's small window otherwise.
    static let all: Set<ToolDomain> = [.reminders, .notes, .medicines]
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

    private static let medicinesCues = [
        "\\bmedicin", "\\bmeds?\\b", "\\btablets?\\b", "\\btabs?\\b", "\\bpills?\\b", "\\brefill",
        "\\bdosage\\b", "\\bdoses?\\b", "\\bquantity\\b",
    ]

    private static let newsCues = ["\\bnews\\b", "\\bheadlines?\\b"]

    static func domains(for message: String) -> Set<ToolDomain> {
        let text = message.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        func matches(_ cues: [String]) -> Bool {
            cues.contains { text.range(of: $0, options: .regularExpression) != nil }
        }
        let matched = [
            (ToolDomain.notes, matches(notesCues)),
            (ToolDomain.reminders, matches(remindersCues)),
            (ToolDomain.medicines, matches(medicinesCues)),
            (ToolDomain.news, matches(newsCues)),
        ].filter { $0.1 }.map { $0.0 }
        // Exactly one area named narrows to it; none, or more than one, keeps every tool, with
        // news added when it was named.
        if matched.count == 1 {
            return [matched[0]]
        }
        return matched.contains(.news) ? ToolDomain.all.union([.news]) : ToolDomain.all
    }
}
