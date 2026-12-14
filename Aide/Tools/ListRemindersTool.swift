import Foundation
import FoundationModels

/// Reads reminders back from all of the owner's Reminders lists.
///
/// The listing is built in code from exactly what Reminders returned and posted to the
/// `ToolReplyBoard`, which the chat shows in place of the model's own words. A denied or failed
/// read says so and how to fix it; it never says there are none.
struct ListRemindersTool: Tool {
    let name = "listReminders"
    let description = "Lists the owner's reminders from the Reminders app: due today, tomorrow, on a given date, overdue, in the next few days, or all of them. Use it whenever the owner asks what reminders they have or what is due."

    static let rangeNames = ["today", "tomorrow", "date", "overdue", "upcoming", "all"]

    @Generable
    struct Arguments {
        @Guide(description: "Which reminders: today, tomorrow, date (a given day, set in date), overdue, upcoming (the next few days, set in days), or all (every reminder, including ones with no date)",
               .anyOf(["today", "tomorrow", "date", "overdue", "upcoming", "all"]))
        var range: String

        @Guide(description: "The day to list when range is date, as yyyy-MM-dd in local time. Leave empty otherwise.")
        var date: String?

        @Guide(description: "How many days to list when range is upcoming, counting today. Leave empty for 7.")
        var days: Int?

        @Guide(description: "True only when the owner asks to include reminders already completed.")
        var includeCompleted: Bool?
    }

    let store: any ReminderStore
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date
    let board: ToolReplyBoard
    /// Remembers what was listed and how it was asked for, so "delete the 1pm one" can mean one
    /// of these and "what about tomorrow?" can repeat the request.
    var state = ReminderConversationState()

    func call(arguments: Arguments) async throws -> String {
        await perform(
            range: arguments.range,
            date: arguments.date,
            days: arguments.days,
            includeCompleted: arguments.includeCompleted ?? false
        )
    }

    /// The tool's work, apart from the model's argument type so it can be tested directly.
    func perform(range rawRange: String, date rawDate: String?, days: Int?, includeCompleted: Bool) async -> String {
        let range: ReminderRange
        switch resolve(rawRange, date: rawDate, days: days) {
        case .success(let resolved):
            range = resolved
        case .failure(let message):
            return message.text
        }

        let shown = await listing(range, includeCompleted: includeCompleted)
        board.post(shown)
        return "The owner is shown this text exactly as written below, built from Reminders. "
            + "Do not repeat, change or add to it; reply only with: Here they are.\n\n" + shown
    }

    /// Reads Reminders and builds the text the owner sees.
    func listing(_ range: ReminderRange, includeCompleted: Bool) async -> String {
        let access = await store.requestAccess()
        guard access == .granted else {
            return ReminderListReply.accessProblem(access)
        }

        let window = ReminderWindow(range, includeCompleted: includeCompleted, now: now(), calendar: calendar)
        do {
            let items = try await store.reminders(matching: window.query).filter(window.contains)
            var earlierOverdue = 0
            if range.startsToday {
                let overdue = try await store.reminders(matching: window.earlierOverdueQuery)
                earlierOverdue = window.earlierOverdue(in: overdue).count
            }
            // Remembered only once everything shown was read, so "the 1pm one" means one shown,
            // and "what about tomorrow?" can ask for the same listing with a new range.
            state.setLastListed(
                ReminderListReply.sorted(items),
                request: ListedRequest(range: range, includeCompleted: includeCompleted))
            // One reminder is read as itself, title first; a longer list by its count.
            if items.count == 1 {
                var spoken = SpokenReminder.line(items[0], now: window.now, calendar: calendar, locale: locale) + "."
                if earlierOverdue > 0 {
                    spoken += " Plus \(earlierOverdue) overdue from earlier days."
                }
                state.noteSpoken(spoken)
            }
            return ReminderListReply.listing(
                range, items: items, earlierOverdue: earlierOverdue,
                calendar: calendar, locale: locale, now: window.now)
        } catch {
            return ReminderListReply.readFailure(error)
        }
    }

    struct ArgumentProblem: Error, Equatable {
        let text: String
    }

    /// Turns the model's arguments into a range. An unreadable date goes back to the model.
    func resolve(_ rawRange: String, date rawDate: String?, days: Int?) -> Result<ReminderRange, ArgumentProblem> {
        switch rawRange.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "today":
            return .success(.today)
        case "tomorrow":
            return .success(.tomorrow)
        case "overdue":
            return .success(.overdue)
        case "all":
            return .success(.all)
        case "upcoming":
            return .success(.upcoming(days: days ?? ReminderRange.defaultUpcomingDays))
        case "date":
            let text = rawDate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let due = DueDateValidator(calendar: calendar).parse(text) else {
                return .failure(ArgumentProblem(text: "Not listed: the date \"\(text)\" could not be read. Call the tool again with the date as yyyy-MM-dd."))
            }
            return .success(.day(calendar.startOfDay(for: due.date)))
        default:
            return .failure(ArgumentProblem(text: "Not listed: \"\(rawRange)\" is not a range. Call the tool again with range set to one of: \(Self.rangeNames.joined(separator: ", "))."))
        }
    }
}
