import Foundation
import FoundationModels
import Observation

/// One line on the self-test screen.
struct SelfTestCheck: Identifiable, Equatable {
    enum Result: Equatable {
        case passed
        case failed
        /// Shown for information; neither passes nor fails.
        case info
    }

    let id = UUID()
    let name: String
    let result: Result
    let detail: String
}

/// What the model made of the sample reminder in the self-test.
@Generable
struct SampleReminderParse {
    @Guide(description: "What to be reminded about, for example: Call the plumber")
    var title: String

    @Guide(description: "When it is due, in local time, as yyyy-MM-dd'T'HH:mm")
    var due: String
}

/// The on-phone checks, run from the top bar, because GitHub's Mac runners cannot run the
/// on-device model: is the model there and how large is its window, how long a sample reminder
/// takes to read by code and by the model, and whether a note survives a save, a question and a
/// delete. Nothing here touches the owner's reminders or notes.
@MainActor
@Observable
final class SelfTestRunner: Identifiable {
    static let sampleReminder = "remind me to call the plumber tomorrow at 7pm"
    static let sampleNote = "bought engine oil for the self-test yesterday 5 litres"

    private(set) var checks: [SelfTestCheck] = []
    private(set) var isRunning = false

    @ObservationIgnored private let dependencies: ToolRegistry.Dependencies

    init(dependencies: ToolRegistry.Dependencies) {
        self.dependencies = dependencies
    }

    /// Whether every check that can pass or fail passed.
    var allPassed: Bool {
        !checks.isEmpty && !checks.contains { $0.result == .failed }
    }

    func run() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        checks = []

        let status = ModelStatus(SystemLanguageModel.default.availability)
        checks.append(SelfTestCheck(
            name: "On-device model",
            result: status == .available ? .passed : .failed,
            detail: status.notice ?? "Available."
        ))
        if status == .available {
            checks.append(await contextSizeCheck())
        }
        checks.append(await reminderParseCheck(modelAvailable: status == .available))
        checks.append(noteRoundTripCheck())
        checks.append(refreshCheck())
        checks.append(exportCheck())
        checks.append(SelfTestCheck(
            name: "Face ID lock for numbers",
            result: SecureEnclaveSecretBox.isAvailable ? .passed : .failed,
            detail: SecureEnclaveSecretBox.isAvailable
                ? "The Secure Enclave is there: full numbers and CVVs open only after Face ID."
                : "No Secure Enclave here, so card and ID numbers can't be saved."))
        checks.append(await restoreCheck())
    }

    /// The backup in iCloud Drive restored into a scratch store - never the owner's own - and the
    /// counts compared with what the backup says it holds.
    private func restoreCheck() async -> SelfTestCheck {
        guard let backup = dependencies.backup else {
            return SelfTestCheck(name: "Restore from backup", result: .info, detail: "Backup isn't part of this build.")
        }
        guard backup.isSetUp else {
            return SelfTestCheck(name: "Restore from backup", result: .failed,
                                 detail: "Backup isn't set up yet: open Documents > Backup, pick a folder in iCloud Drive and set a passphrase.")
        }
        let outcome = await backup.restoreTest()
        return SelfTestCheck(name: "Restore from backup", result: outcome.passed ? .passed : .failed, detail: outcome.detail)
    }

    // MARK: Checks

    private func contextSizeCheck() async -> SelfTestCheck {
        if #available(iOS 26.4, *) {
            do {
                let size = try await SystemLanguageModel.default.contextSize
                return SelfTestCheck(name: "Context size", result: .info, detail: "\(size) tokens per session.")
            } catch {
                return SelfTestCheck(name: "Context size", result: .info, detail: "Could not be read (\(error.localizedDescription)).")
            }
        }
        return SelfTestCheck(name: "Context size", result: .info, detail: "Needs iOS 26.4 or later to read; about 4,096 tokens on iOS 26.")
    }

    /// The same sentence read by the fast path and by the model, each timed.
    private func reminderParseCheck(modelAvailable: Bool) async -> SelfTestCheck {
        let now = dependencies.now()
        let calendar = dependencies.calendar
        let clock = ContinuousClock()

        var fast: FastCommand?
        let fastTime = clock.measure {
            fast = FastPath.parse(Self.sampleReminder, now: now, calendar: calendar)
        }
        guard case .remind(let title, let due) = fast else {
            return SelfTestCheck(name: "Reminder parse", result: .failed,
                                 detail: "The fast path did not read \"\(Self.sampleReminder)\".")
        }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let expected = String(DueDateFormat.localTimestamp(tomorrow, timeZone: calendar.timeZone).prefix(10)) + "T19:00"
        let fastRight = due == expected && title.lowercased().contains("plumber")
        var lines = ["Fast path (code): \(Self.format(fastTime)) - \(fastRight ? "read it right" : "read it wrong: \(title), \(due)")."]

        guard modelAvailable else {
            lines.append("The model is not available, so it was not timed.")
            return SelfTestCheck(name: "Reminder parse", result: fastRight ? .passed : .failed, detail: lines.joined(separator: "\n"))
        }

        let session = LanguageModelSession(instructions: """
            Read the owner's reminder request. It is now \(DueDateFormat.localTimestamp(now, timeZone: calendar.timeZone)) \
            in the time zone \(calendar.timeZone.identifier). Give the due time in local time.
            """)
        var parsed: SampleReminderParse?
        var problem: String?
        let modelTime = await clock.measure {
            do {
                parsed = try await session.respond(to: Self.sampleReminder, generating: SampleReminderParse.self).content
            } catch {
                problem = error.localizedDescription
            }
        }
        if let problem {
            lines.append("Model: failed after \(Self.format(modelTime)) (\(problem)).")
            return SelfTestCheck(name: "Reminder parse", result: .failed, detail: lines.joined(separator: "\n"))
        }
        let modelRight = parsed.map { $0.due.hasPrefix(expected) && $0.title.lowercased().contains("plumber") } ?? false
        lines.append("Model: \(Self.format(modelTime)) - \(modelRight ? "read it right" : "read it differently: \(parsed?.title ?? ""), \(parsed?.due ?? "")").")
        let saved = modelTime - fastTime
        lines.append("Time saved by the fast path on this command: \(Self.format(saved)).")
        return SelfTestCheck(name: "Reminder parse", result: fastRight ? .passed : .failed, detail: lines.joined(separator: "\n"))
    }

    /// Save, ask, delete - against a store in a temporary folder, never the owner's notes.
    private func noteRoundTripCheck() -> SelfTestCheck {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("friday-self-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileNoteStore(url: folder.appendingPathComponent("notes.json"))
        let book = NoteBook(store: store, calendar: dependencies.calendar, locale: dependencies.locale, now: dependencies.now)
        let clock = ContinuousClock()
        var failure: String?

        let time = clock.measure {
            guard case .saved(let note, _) = book.save(Self.sampleNote) else {
                failure = "The note was not saved."
                return
            }
            let yesterday = book.today.adding(days: -1)
            guard note.about == NoteSpan(day: yesterday) else {
                failure = "\"yesterday\" was dated \(note.when.first), not \(yesterday)."
                return
            }
            guard case .latest(let found, _, _) = book.find(subject: "buy engine oil self-test", period: nil), found.id == note.id else {
                failure = "Asking \"when did I last buy engine oil\" did not find it."
                return
            }
            let answer = NoteReply.answer(.latest(found, earlier: [], total: 1), book: book).text
            guard answer.contains("\"\(Self.sampleNote)\""), answer.contains(NoteDateText.label(note.when, locale: dependencies.locale)),
                  answer.contains("5 litres") else {
                failure = "The answer did not quote the note, its date and its amount as saved."
                return
            }
            guard (try? store.delete(id: note.id)) == true, (try? store.all())?.isEmpty == true else {
                failure = "The note could not be deleted."
                return
            }
        }
        if let failure {
            return SelfTestCheck(name: "Note round trip", result: .failed, detail: failure)
        }
        return SelfTestCheck(name: "Note round trip", result: .passed,
                             detail: "Saved, dated yesterday, found by asking, quoted with its date and amount, and deleted in \(Self.format(time)).")
    }

    private func refreshCheck() -> SelfTestCheck {
        guard let window = RefreshExpiry.current() else {
            return SelfTestCheck(name: "AltStore refresh", result: .info, detail: "The signing dates could not be read.")
        }
        let now = dependencies.now()
        let formatter = DateFormatter()
        formatter.locale = dependencies.locale
        formatter.timeZone = dependencies.calendar.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let left = RefreshExpiry.daysLeft(window, now: now)
        return SelfTestCheck(
            name: "AltStore refresh",
            result: .info,
            detail: "Signed \(formatter.string(from: window.signedAt)); runs out \(formatter.string(from: window.expiresAt)) (\(left) day\(left == 1 ? "" : "s") left, from \(window.source))."
        )
    }

    private func exportCheck() -> SelfTestCheck {
        guard let exporter = dependencies.notesExporter else {
            return SelfTestCheck(name: "Weekly notes copy", result: .info, detail: "Not set up.")
        }
        var detail = "Copies go to \(exporter.placeName)."
        if let last = exporter.lastExport {
            let formatter = DateFormatter()
            formatter.locale = dependencies.locale
            formatter.timeZone = dependencies.calendar.timeZone
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            detail += " Last copy: \(formatter.string(from: last))."
        } else {
            detail += " No copy made yet."
        }
        if let problem = exporter.lastProblem {
            detail += " " + problem
            return SelfTestCheck(name: "Weekly notes copy", result: .failed, detail: detail)
        }
        return SelfTestCheck(name: "Weekly notes copy", result: .info, detail: detail)
    }

    // MARK: Conversation check

    /// The Conversation check: the scenarios whose turns need the model, replayed through the
    /// phone's own on-device model against stores in memory - never the owner's reminders, notes,
    /// contacts or photos.
    private(set) var conversationRunning = false
    /// "12 of 80" while it runs.
    private(set) var conversationProgress: String?
    /// The pass rate and the failing ids, once it has run.
    private(set) var conversationResult: SelfTestCheck?

    func runConversationCheck() async {
        guard !conversationRunning else { return }
        conversationRunning = true
        defer {
            conversationRunning = false
            conversationProgress = nil
        }
        let status = ModelStatus(SystemLanguageModel.default.availability)
        guard status == .available else {
            conversationResult = SelfTestCheck(name: "Conversation check", result: .failed,
                                               detail: status.notice ?? "The on-device model is not available.")
            return
        }
        let files: [ScenarioFile]
        do {
            files = try ScenarioRunner.load()
        } catch {
            conversationResult = SelfTestCheck(name: "Conversation check", result: .failed,
                                               detail: "The scenarios could not be read (\(error.localizedDescription)).")
            return
        }
        let chosen = files.flatMap { file in
            file.scenarios.filter { $0.needsModel && $0.runStatus != .pending }.map { (file.capability, $0) }
        }
        var results: [ScenarioResult] = []
        let clock = ContinuousClock()
        let time = await clock.measure {
            for (index, pair) in chosen.enumerated() {
                conversationProgress = "\(index + 1) of \(chosen.count): \(pair.1.id)"
                results.append(await ScenarioRunner.run(pair.1, capability: pair.0, model: .onDevice))
            }
        }
        conversationResult = Self.conversationCheck(results, time: time)
    }

    static func conversationCheck(_ results: [ScenarioResult], time: Duration) -> SelfTestCheck {
        let tally = ScenarioRunner.tally(results)
        let failing = results.filter { $0.outcome != .passed && $0.outcome != .pending }.map(\.id)
        var detail = "Passed \(tally.passed) of \(tally.counted) scenarios that need the model (\(tally.percent)), through the on-device model, in \(format(time))."
        detail += failing.isEmpty ? " None failed." : "\nFailing: \(failing.joined(separator: ", "))."
        return SelfTestCheck(name: "Conversation check", result: tally.rate >= 0.95 ? .passed : .failed, detail: detail)
    }

    // MARK: Formatting

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    /// "0.4 ms" below a second, "2.31 s" from a second up.
    static func format(_ duration: Duration) -> String {
        let value = seconds(duration)
        if abs(value) < 1 {
            return String(format: "%.1f ms", value * 1000)
        }
        return String(format: "%.2f s", value)
    }
}
