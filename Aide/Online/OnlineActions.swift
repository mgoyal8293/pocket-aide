import Foundation
import FoundationModels

/// One of Friday's own tools, called with the arguments an online answer filled in.
struct OnlineToolCall: Equatable, Sendable {
    var tool: String
    var args: JSONValue
}

/// What Friday does with an online answer, decided in code. The online model only says what was
/// asked; Friday's own desks and tools do it, exactly as when its rules or the phone's model
/// understood - cards, Yes before any change, and replies built from what the stores hold.
enum OnlineAction: Equatable, Sendable {
    /// Gmail, through the same reader the rules use, with the request put in words it reads.
    case mail(String)
    /// A reminder with its due date (and repeat) worked out: made like any other.
    case createReminder(ReminderPlan)
    /// A reminder with no day or time yet: asked like any other ("When should I remind you?").
    case askReminder(String)
    /// A question for the web; his notes are searched first.
    case web(String)
    /// His own tools, as the phone's model would call them.
    case tools([OnlineToolCall])

    /// Nil when the answer cannot be carried out as given (a due date already past, a mail cleanup
    /// with nothing to say which mail): Friday then carries on with its own model and rules.
    static func from(_ answer: OnlineAnswer, now: Date, calendar: Calendar, ownerMessage: String) -> OnlineAction? {
        func string(_ name: String) -> JSONValue? { answer.slot(name).map(JSONValue.string) }
        func number(_ name: String) -> JSONValue? { answer.slot(name).flatMap(Double.init).map(JSONValue.number) }
        func object(_ pairs: [String: JSONValue?]) -> JSONValue {
            .object(pairs.compactMapValues { $0 })
        }
        switch answer.intent {
        case .mailSummary:
            return .mail("what did i miss")
        case .mailBills:
            return .mail("check my card bills")
        case .mailSearch:
            if let from = answer.slot("from") {
                return .mail("mails from \(from)")
            }
            guard let words = answer.slot("words") else { return .mail("what did i miss") }
            return .mail("search my mail for \(words)")
        case .mailCleanup:
            guard let from = answer.slot("from") else { return nil }
            let verb = answer.slot("action") == "archive" ? "archive" : "trash"
            let age = answer.slot("olderThan").map { " older than \($0.lowercased().replacingOccurrences(of: "older than ", with: ""))" } ?? ""
            return .mail("\(verb) all \(from) mails\(age)")
        case .reminderCreate:
            guard let title = answer.slot("title") else { return nil }
            let repeatWord = answer.slot("repeat")
            guard let dueText = answer.slot("due") else {
                let every = repeatWord.map { " " + everyPhrase($0) } ?? ""
                return .askReminder("remind me to \(title)\(every)")
            }
            guard var due = DueDateValidator(calendar: calendar).parse(dueText) else { return nil }
            // Midnight the owner never said is a day with no time, as for the phone's model.
            let parts = calendar.dateComponents([.hour, .minute], from: due.date)
            if due.hasTime, parts.hour == 0, parts.minute == 0, !CreateReminderTool.namesMidnight(ownerMessage) {
                due = DueDate(date: calendar.startOfDay(for: due.date), hasTime: false)
            }
            var notes: [String] = []
            if !due.hasTime {
                let day = calendar.startOfDay(for: due.date)
                if let nine = calendar.date(bySettingHour: CreateReminderTool.defaultHour, minute: 0, second: 0, of: day), nine > now {
                    due = DueDate(date: nine, hasTime: true)
                    notes.append("No time was given, so it's set for 9:00 am.")
                }
            }
            if due.hasTime ? due.date < now : calendar.startOfDay(for: due.date) < calendar.startOfDay(for: now) {
                return nil
            }
            let repeats = repeatWord.flatMap { repeatRule($0, due: due.date, calendar: calendar) }
            if repeatWord != nil, repeats == nil { return nil }
            return .createReminder(ReminderPlan(title: title, due: due, repeats: repeats, repeatEnds: nil, notes: notes))
        case .reminderList:
            return .tools([OnlineToolCall(tool: "listReminders", args: object(["range": string("range") ?? .string("all"), "date": string("date")]))])
        case .reminderMove:
            guard answer.slot("newDate") != nil || answer.slot("newTime") != nil else { return nil }
            return .tools([OnlineToolCall(tool: "moveReminder", args: object([
                "title": string("title"), "time": string("time"), "position": number("position"),
                "newDate": string("newDate"), "newTime": string("newTime"),
            ]))])
        case .reminderDelete:
            return .tools([OnlineToolCall(tool: "deleteReminder", args: object([
                "title": string("title"), "time": string("time"), "position": number("position"),
            ]))])
        case .noteSave:
            return .tools([OnlineToolCall(tool: "saveNote", args: object(["text": string("text")]))])
        case .noteFind:
            return .tools([OnlineToolCall(tool: "findNotes", args: object(["subject": string("subject")]))])
        case .documentFind:
            return .tools([OnlineToolCall(tool: "findDocuments", args: object(["kind": string("kind"), "person": string("person")]))])
        case .contactFind:
            return .tools([OnlineToolCall(tool: "findContacts", args: object(["query": string("name"), "wants": string("wants")]))])
        case .contactSave:
            return .tools([OnlineToolCall(tool: "saveContact", args: object([
                "name": string("name"), "phoneNumbers": string("phone"), "email": string("email"),
            ]))])
        case .messageSend:
            return .tools([OnlineToolCall(tool: "sendMessage", args: object([
                "to": string("to"), "app": string("app") ?? .string("whatsapp"), "words": string("words"),
            ]))])
        case .photos:
            return .tools([OnlineToolCall(tool: "sortPhotos", args: object([
                "action": string("action"), "kind": string("kind"), "when": string("when"), "count": number("count"),
                "fromAlbum": string("fromAlbum"), "toAlbum": string("toAlbum"),
            ]))])
        case .news:
            return .tools([OnlineToolCall(tool: "getNews", args: object(["topic": string("topic")]))])
        case .webAnswer:
            guard let query = answer.slot("query") else { return nil }
            return .web(query)
        case .medicineAdd:
            return .tools([OnlineToolCall(tool: "addMedicine", args: object([
                "name": string("name"), "morning": number("morning"), "afternoon": number("afternoon"),
                "lunch": number("lunch"), "dinner": number("dinner"), "quantity": number("quantity"),
            ]))])
        }
    }

    /// "every month", for a reminder still waiting for its day.
    static func everyPhrase(_ word: String) -> String {
        switch word {
        case "daily": return "every day"
        case "weekdays": return "every weekday"
        case "weekly": return "every week"
        case "monthly": return "every month"
        default: return "every year"
        }
    }

    /// The repeat, on the due date's own weekday, day of the month or day of the year.
    static func repeatRule(_ word: String, due: Date, calendar: Calendar) -> ReminderRepeat? {
        let parts = calendar.dateComponents([.weekday, .day, .month], from: due)
        switch word {
        case "daily": return .daily
        case "weekdays": return .weekdays
        case "weekly": return parts.weekday.map { .weekly(weekday: $0) }
        case "monthly": return parts.day.map { .monthly(day: $0) }
        case "yearly":
            guard let month = parts.month, let day = parts.day else { return nil }
            return .yearly(month: month, day: day)
        default: return nil
        }
    }

    /// Every tool Friday has, so an online answer can reach any of them.
    static let everyDomain: Set<ToolDomain> = [.reminders, .notes, .medicines, .news, .contacts, .messages, .photos, .documents]

    /// Calls the tools as the framework would, with the arguments made from generated content. The
    /// words returned stand in for the model's own; the tools' built replies replace them.
    static func run(_ calls: [OnlineToolCall], tools: [any Tool]) async throws -> String {
        for call in calls {
            guard let tool = tools.first(where: { $0.name == call.tool }) else { continue }
            _ = try await invoke(tool, json: call.args.json)
        }
        return "Here it is."
    }

    private static func invoke<T: Tool>(_ tool: T, json: String) async throws -> String {
        let arguments = try T.Arguments(GeneratedContent(json: json))
        let output = try await tool.call(arguments: arguments)
        return String(describing: output)
    }
}
