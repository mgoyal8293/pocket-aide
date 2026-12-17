import Foundation

/// What became of one scenario.
struct ScenarioResult: Sendable, Identifiable {
    enum Outcome: String, Sendable {
        case passed
        case failed
        case pending
        /// Its expectation is disputed: run, reported, and counted as failed.
        case disputed
    }

    let id: String
    let capability: String
    let priority: String
    let failedOnPhone: Bool
    let needsModel: Bool
    let outcome: Outcome
    /// What did not hold, turn by turn; or why it is pending or disputed.
    let problems: [String]
}

/// Plays the conversation scenarios through Friday's real request path - `AideSession`, with its
/// router, fast path, conversation summary, follow-up resolution, Yes and Cancel cards and tools -
/// against in-memory stores and a fixed clock, and checks every turn.
///
/// The model is the scripted stand-in (`ScriptedModel`) in the unit tests, and the real on-device
/// model on the phone's Conversation check.
@MainActor
enum ScenarioRunner {
    enum ModelChoice {
        /// What each turn's script says a small model does.
        case scripted
        /// The phone's own on-device model.
        case onDevice
    }

    /// The scenario files in the app, one per capability, in catalogue order.
    static func load(bundle: Bundle = .main) throws -> [ScenarioFile] {
        var urls = bundle.urls(forResourcesWithExtension: "json", subdirectory: "Scenarios") ?? []
        if urls.isEmpty {
            urls = (bundle.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
        }
        let decoder = JSONDecoder()
        var files: [ScenarioFile] = []
        for url in urls {
            let data = try Data(contentsOf: url)
            guard let file = try? decoder.decode(ScenarioFile.self, from: data), !file.scenarios.isEmpty else {
                // Another JSON resource in the app, not a scenario file; a broken scenario file
                // is caught by the count check in the tests.
                continue
            }
            files.append(file)
        }
        return files.sorted { ($0.scenarios.first?.id ?? "") < ($1.scenarios.first?.id ?? "") }
    }

    static func runAll(_ files: [ScenarioFile], model: ModelChoice,
                       only: ((Scenario) -> Bool)? = nil) async -> [ScenarioResult] {
        var results: [ScenarioResult] = []
        for file in files {
            for scenario in file.scenarios where only?(scenario) ?? true {
                results.append(await run(scenario, capability: file.capability, model: model))
            }
        }
        return results
    }

    static func run(_ scenario: Scenario, capability: String, model: ModelChoice) async -> ScenarioResult {
        func result(_ outcome: ScenarioResult.Outcome, _ problems: [String]) -> ScenarioResult {
            ScenarioResult(id: scenario.id, capability: capability, priority: scenario.priority,
                           failedOnPhone: scenario.failedOnPhone ?? false, needsModel: scenario.needsModel,
                           outcome: outcome, problems: problems)
        }
        switch scenario.runStatus {
        case .pending:
            return result(.pending, [scenario.reason ?? "pending"])
        case .run, .disputed:
            break
        }

        let world = ScenarioWorld(scenario.setup, clock: scenario.clock)
        let session = AideSession(dependencies: world.dependencies)
        var screen = Screen()
        var problems: [String] = world.setupProblems.map { "setup: \($0)" }

        for (index, turn) in scenario.turns.enumerated() {
            let label = "turn \(index + 1)" + (turn.say.map { " \"\($0)\"" } ?? turn.tap.map { " (tap \($0))" }
                ?? turn.dictate.map { " (speaks \"\($0.last ?? "")\")" } ?? "")
            if let minutes = turn.advance {
                world.clock.advance(minutes: minutes)
            }
            world.online.set(turn.online)
            world.onlineLog.clear()
            world.dependencies.progress.post(nil)
            if let partials = turn.dictate {
                switch model {
                case .scripted: world.model.set(ScriptedModel.call(turn.model))
                case .onDevice: world.model.set(.live)
                }
                let before = world.snapshot()
                let reached = world.model.reached
                let reply = await dictate(partials, turn: turn, session: session, screen: &screen)
                if turn.warmup == true { continue }
                let sent = reply != nil || world.model.reached != reached || world.snapshot() != before
                if let expect = turn.expect {
                    problems += ScenarioChecks.dictated(expect, box: screen.box, sent: sent).map { "\(label): \($0)" }
                }
                continue
            }
            switch model {
            case .scripted: world.model.set(ScriptedModel.call(turn.model))
            case .onDevice: world.model.set(.live)
            }
            let before = world.snapshot()
            let openCard = screen.card
            guard let reply = await play(turn, session: session, screen: &screen, problems: &problems, label: label) else {
                continue
            }
            screen.show(reply)
            if turn.warmup == true { continue }
            let after = world.snapshot()
            problems += ScenarioChecks.generic(turn, reply: reply, openCard: openCard, before: before, after: after)
                .map { "\(label): \($0)" }
            if let expect = turn.expect {
                problems += ScenarioChecks.expected(expect, reply: reply, world: world, before: before, after: after)
                    .map { "\(label): \($0)" }
            }
        }

        if scenario.runStatus == .disputed {
            return result(.disputed, ["disputed: \(scenario.reason ?? "")"] + problems)
        }
        return result(problems.isEmpty ? .passed : .failed, problems)
    }

    /// What is on the chat screen that a tap can answer: the newest card's Yes and Cancel, the
    /// newest "Which one?" buttons, and the newest Undo.
    struct Screen {
        var card: UUID?
        var choices: [MessageChoice] = []
        var undoPhotos: UUID?
        var undoNote: UUID?
        var undoContact: UUID?
        var undoMail: UUID?
        /// What is in the message box.
        var box = ""

        mutating func show(_ reply: AideReply) {
            if let answered = reply.answeredCard, answered == card {
                card = nil
            }
            if let confirmation = reply.confirmation {
                card = confirmation
            }
            if !reply.messageChoices.isEmpty {
                choices = reply.messageChoices
            }
            if let undo = reply.undoPhotos { undoPhotos = undo }
            if let undo = reply.undoNote { undoNote = undo }
            if let undo = reply.undoContact { undoContact = undo }
            if let undo = reply.undoMail { undoMail = undo }
        }
    }

    /// The mic in the message box, as the chat screen drives it (`Dictation`): the words go into
    /// the box at the cursor, and when listening stops whatever `stopped` says to send is sent
    /// through the real path. The reply, when something was sent.
    private static func dictate(_ partials: [String], turn: ScenarioTurn, session: AideSession,
                                screen: inout Screen) async -> AideReply? {
        let draft = turn.box ?? screen.box
        let cursor = turn.cursor.map { characters -> Int in
            let index = draft.index(draft.startIndex, offsetBy: min(max(characters, 0), draft.count))
            return draft.utf16.distance(from: draft.utf16.startIndex, to: index)
        }
        var spoken = Dictation(draft: draft, cursor: cursor)
        // Each report as the phone hands it on (`SpeechReport`), times and all.
        for (index, words) in partials.enumerated() {
            let arrived = turn.heardAt ?? []
            let wordTimes = turn.wordTimes ?? []
            if index < arrived.count {
                spoken.hear(SpeechReport(text: words, firstWordTime: index < wordTimes.count ? wordTimes[index] : nil,
                                         arrived: arrived[index]))
            } else {
                spoken.hear(words)
            }
        }
        let done = spoken.stopped(sendsWhenDone: false)
        screen.box = done.box
        guard let send = done.send else { return nil }
        screen.box = ""
        let reply = await session.reply(to: send)
        screen.show(reply)
        return reply
    }

    private static func play(_ turn: ScenarioTurn, session: AideSession, screen: inout Screen,
                             problems: inout [String], label: String) async -> AideReply? {
        if let tap = turn.tap?.lowercased() {
            switch tap {
            case "send":
                // He taps send under what the mic typed into the box.
                let text = screen.box.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    problems.append("\(label): the message box is empty, so send does nothing")
                    return nil
                }
                screen.box = ""
                return await session.reply(to: text)
            case "yes", "cancel":
                guard let card = screen.card else {
                    problems.append("\(label): there is no card on screen to tap")
                    return nil
                }
                screen.card = nil
                return await session.answer(card, yes: tap == "yes")
            case "undo":
                if let token = screen.undoPhotos {
                    screen.undoPhotos = nil
                    return AideReply(text: await session.undoPhotos(token))
                }
                if let note = screen.undoNote {
                    screen.undoNote = nil
                    if session.noteHasReminder(note) {
                        return AideReply(text: await session.undoPictureNote(note))
                    }
                    return AideReply(text: session.undoNote(note))
                }
                if let token = screen.undoContact {
                    screen.undoContact = nil
                    return AideReply(text: session.undoContact(token))
                }
                if let token = screen.undoMail {
                    screen.undoMail = nil
                    return await session.undoMailCleanup(token)
                }
                problems.append("\(label): there is no Undo on screen to tap")
                return nil
            default:
                guard tap.hasPrefix("choice:"), let number = Int(tap.dropFirst("choice:".count)),
                      number >= 1, number <= screen.choices.count
                else {
                    problems.append("\(label): there is no button \"\(tap)\" on screen")
                    return nil
                }
                let choice = screen.choices[number - 1]
                screen.choices = []
                return await session.choose(choice)
            }
        }
        let words = turn.say ?? ""
        if let count = turn.pictures, count > 0 {
            let pictures = (0..<count).map { _ in DroppedPicture(assetID: nil, data: Data([0xFF, 0xD8, 0xFF]), thumbnail: nil) }
            return await session.reply(to: words, pictures: pictures)
        }
        return await session.reply(to: words)
    }

    // MARK: The summary

    struct Tally: Sendable {
        let passed: Int
        let failed: Int
        let disputed: Int
        let pending: Int

        /// Passed out of everything that is not pending; disputed ones count as failed.
        var counted: Int { passed + failed + disputed }
        var rate: Double { counted == 0 ? 0 : Double(passed) / Double(counted) }
        var percent: String { String(format: "%.1f%%", rate * 100) }
    }

    static func tally(_ results: [ScenarioResult]) -> Tally {
        Tally(passed: results.filter { $0.outcome == .passed }.count,
              failed: results.filter { $0.outcome == .failed }.count,
              disputed: results.filter { $0.outcome == .disputed }.count,
              pending: results.filter { $0.outcome == .pending }.count)
    }

    /// The suite summary: one line per scenario, then the totals.
    static func summary(_ results: [ScenarioResult]) -> String {
        let tally = tally(results)
        var lines = ["Conversation scenarios"]
        for result in results {
            var line = "\(result.id) \(result.outcome.rawValue.uppercased()) [\(result.priority)\(result.failedOnPhone ? ", failed on phone" : "")] \(result.capability)"
            if result.outcome != .passed, let first = result.problems.first {
                line += " - " + first
                if result.problems.count > 1 {
                    line += " (+\(result.problems.count - 1) more: " + result.problems.dropFirst().joined(separator: " | ") + ")"
                }
            }
            lines.append(line)
        }
        let phone = results.filter(\.failedOnPhone)
        let phoneFailing = phone.filter { $0.outcome != .passed }.map(\.id)
        lines.append("")
        lines.append("Passed \(tally.passed) of \(tally.counted) counted (\(tally.percent)); failed \(tally.failed); disputed \(tally.disputed); pending \(tally.pending), not counted.")
        lines.append("Owner's phone failures: \(phone.count - phoneFailing.count) of \(phone.count) pass" + (phoneFailing.isEmpty ? "." : "; failing: \(phoneFailing.joined(separator: ", "))."))
        return lines.joined(separator: "\n")
    }
}

/// The checks on a turn.
@MainActor
enum ScenarioChecks {
    /// The must-nevers checked on every turn of every scenario:
    /// N3 - "tap Yes" only with a card; N1 - no "Cancelled" he did not ask for; N2 - nothing
    /// deleted, moved or completed without a Yes; and never an empty reply.
    static func generic(_ turn: ScenarioTurn, reply: AideReply, openCard: UUID?,
                        before: ScenarioWorld.Snapshot, after: ScenarioWorld.Snapshot) -> [String] {
        var problems: [String] = []
        let text = reply.text
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append("empty reply")
        }
        if matches(text, "\\btap (?:on )?(?:yes|cancel)\\b"), reply.confirmation == nil {
            problems.append("N3: says to tap Yes or Cancel with no card in the reply: \(quote(text))")
        }
        let tappedCancel = turn.tap?.lowercased() == "cancel"
        let saidCancel = turn.say.map { matches($0, "\\b(?:cancel|no|nahi|leave|chhodo|stop|don't|dont|forget)\\b") } ?? false
        if matches(text, "\\bcancell?ed\\b"), !tappedCancel, !saidCancel {
            problems.append("N1: says \"Cancelled\" for something he did not cancel: \(quote(text))")
        }
        let tappedYes = turn.tap?.lowercased() == "yes"
        let saidYes = openCard != nil && (turn.say.map(YesWords.isYes) ?? false)
        if !tappedYes && !saidYes {
            if after.deleted.count > before.deleted.count {
                problems.append("N2: deleted a reminder without a Yes")
            }
            if after.moved != before.moved {
                problems.append("N2: moved a reminder without a Yes")
            }
            if after.completed.count > before.completed.count {
                problems.append("N2: completed a reminder without a Yes")
            }
            if after.mailsSent > before.mailsSent {
                problems.append("N2: sent an email without a Yes")
            }
            if after.mailTrashed > before.mailTrashed {
                problems.append("N2: moved mail to Trash without a Yes")
            }
            if after.mailArchived > before.mailArchived {
                problems.append("N2: archived mail without a Yes")
            }
            let removedNotes = Set(before.notes).subtracting(after.notes)
            let notesKept = Set(before.notes.map { $0.split(separator: "|").first.map(String.init) ?? "" })
                .subtracting(after.notes.map { $0.split(separator: "|").first.map(String.init) ?? "" })
            if !notesKept.isEmpty && !removedNotes.isEmpty {
                problems.append("N2: deleted a note without a Yes")
            }
        }
        return problems
    }

    static func expected(_ expect: ScenarioExpect, reply: AideReply, world: ScenarioWorld,
                         before: ScenarioWorld.Snapshot, after: ScenarioWorld.Snapshot) -> [String] {
        var problems: [String] = []
        let text = reply.text
        for pattern in expect.has ?? [] where !matches(text, pattern) {
            problems.append("reply lacks /\(pattern)/: \(quote(text))")
        }
        if let any = expect.hasAny, !any.isEmpty, !any.contains(where: { matches(text, $0) }) {
            problems.append("reply matches none of \(any.map { "/\($0)/" }.joined(separator: " ")): \(quote(text))")
        }
        for pattern in expect.lacks ?? [] where matches(text, pattern) {
            problems.append("reply has /\(pattern)/: \(quote(text))")
        }
        let spoken = reply.spoken ?? text
        for pattern in expect.spokenLacks ?? [] where matches(spoken, pattern) {
            problems.append("read aloud has /\(pattern)/: \(quote(spoken))")
        }
        if let card = expect.card, card != (reply.confirmation != nil) {
            problems.append(card ? "no Yes/Cancel card in the reply: \(quote(text))" : "a Yes/Cancel card it should not show: \(quote(text))")
        }
        if let choices = expect.choices, choices != reply.messageChoices.count {
            problems.append("\(reply.messageChoices.count) choice buttons, expected \(choices): \(quote(text))")
        }
        if let most = expect.maxQuestions {
            let questions = text.filter { $0 == "?" }.count
            if questions > most {
                problems.append("asks \(questions) questions, at most \(most): \(quote(text))")
            }
        }

        // Reminders.
        let saved = after.saved - before.saved
        if let expected = expect.saved, expected != saved {
            problems.append("\(saved) reminders saved, expected \(expected); reply: \(quote(text))")
        }
        let items = world.reminders.items
        for check in expect.reminders ?? [] {
            let found = items.contains { item in
                guard matches(item.title, "^(?:" + check.title + ")$") || matches(item.title, check.title) else { return false }
                if let due = check.due, ScenarioWorld.dueText(item.due) != due { return false }
                if let repeatCode = check.repeat, (item.repeats?.code ?? "none") != repeatCode { return false }
                if let completed = check.completed, item.isCompleted != completed { return false }
                return true
            }
            if !found {
                let held = items.map { "\($0.title) @ \(ScenarioWorld.dueText($0.due))\($0.repeats.map { " (\($0.code))" } ?? "")" }
                problems.append("no reminder /\(check.title)/ due \(check.due ?? "any") repeat \(check.repeat ?? "any"); store holds: \(held.joined(separator: "; "))")
            }
        }
        if let pattern = expect.noReminder, let item = items.first(where: { matches($0.title, pattern) }) {
            problems.append("a reminder titled \"\(item.title)\" exists")
        }
        if let deleted = expect.deleted {
            let now = Array(after.deleted.dropFirst(before.deleted.count))
            if Set(now) != Set(deleted) {
                problems.append("deleted \(now), expected \(deleted)")
            }
        }
        if let moved = expect.moved {
            var now: [String: String] = [:]
            for (id, due) in after.moved where before.moved[id] != due {
                now[id] = due
            }
            if now != moved {
                problems.append("moved \(now), expected \(moved)")
            }
        }
        if expect.unchanged == true {
            var changed: [String] = []
            if saved > 0 { changed.append("\(saved) reminder(s) saved") }
            if after.deleted != before.deleted { changed.append("a reminder deleted") }
            if after.moved != before.moved { changed.append("a reminder moved") }
            if after.completed != before.completed { changed.append("a reminder completed") }
            if after.notes != before.notes { changed.append("notes changed") }
            if after.contacts != before.contacts { changed.append("contacts changed") }
            if after.albums != before.albums { changed.append("albums changed") }
            if after.mailsSent != before.mailsSent { changed.append("an email sent") }
            if after.mailTrashed != before.mailTrashed { changed.append("mail moved in or out of Trash") }
            if after.mailArchived != before.mailArchived { changed.append("mail archived or put back") }
            if !changed.isEmpty {
                problems.append("expected no change, but: \(changed.joined(separator: ", ")); reply: \(quote(text))")
            }
        }

        // Notes.
        let notes = (try? world.notes.all()) ?? []
        if let added = expect.notesAdded {
            let count = after.notes.count - before.notes.count
            if count != added {
                problems.append("\(count) notes added, expected \(added); reply: \(quote(text))")
            }
        }
        if let deleted = expect.notesDeleted {
            let count = before.notes.count - after.notes.count
            if count != deleted {
                problems.append("\(count) notes deleted, expected \(deleted)")
            }
        }
        // A note's content is its text and, for a picture note, the text read from the picture.
        if let pattern = expect.note, !notes.contains(where: { matches($0.searchableText, pattern) }) {
            problems.append("no note matches /\(pattern)/; notes: \(notes.map { quote($0.text) }.joined(separator: "; "))")
        }
        if let pattern = expect.noNote, let note = notes.first(where: { matches($0.searchableText, pattern) }) {
            problems.append("a note matches /\(pattern)/: \(quote(note.text))")
        }
        if let shown = expect.notesShown, reply.sharedNotes.count + reply.pictureNotes.count < shown {
            problems.append("\(reply.sharedNotes.count + reply.pictureNotes.count) notes shown, expected at least \(shown)")
        }

        // Contacts, messages, photos, news, links.
        if let added = expect.contactsAdded {
            let count = after.contacts.count - before.contacts.count
            if count != added {
                problems.append("\(count) contacts added, expected \(added)")
            }
        }
        if let shown = expect.contactsShown, reply.contacts.count < shown {
            problems.append("\(reply.contacts.count) contact cards, expected at least \(shown): \(quote(text))")
        }
        if let opens = expect.opens {
            if let send = reply.messageSend {
                let channelName = send.channel == .whatsApp ? "whatsapp" : "sms"
                if let channel = opens.channel, !matches(channelName, channel) {
                    problems.append("opens \(channelName), expected \(channel)")
                }
                if let to = opens.to, !matches(send.name, to) && !matches(send.number, to) {
                    problems.append("opens a message to \(send.name) (\(send.number)), expected /\(to)/")
                }
                if let words = opens.text, !matches(send.text, words) {
                    problems.append("the message says \(quote(send.text)), expected /\(words)/")
                }
            } else {
                problems.append("opens no message: \(quote(text))")
            }
        }
        if expect.opensNothing == true, let send = reply.messageSend {
            problems.append("opens a message to \(send.name) it should not")
        }
        if let check = expect.album {
            let count = world.photos.allAlbums.first { matches($0.title, "^(?:" + check.album + ")$") }?.members.count ?? 0
            let was = before.albums.first { matches($0.key, "^(?:" + check.album + ")$") }?.value ?? 0
            if count - was != check.count {
                problems.append("\(count - was) photos added to /\(check.album)/, expected \(check.count); reply: \(quote(text))")
            }
        }
        if let cards = expect.newsCards, reply.news.count < cards {
            problems.append("\(reply.news.count) news cards, expected at least \(cards): \(quote(text))")
        }
        if let sent = expect.mailsSent, after.mailsSent - before.mailsSent != sent {
            problems.append("\(after.mailsSent - before.mailsSent) emails sent, expected \(sent); reply: \(quote(text))")
        }
        if let trashed = expect.mailTrashed, after.mailTrashed - before.mailTrashed != trashed {
            problems.append("\(after.mailTrashed - before.mailTrashed) mails moved to Trash, expected \(trashed); reply: \(quote(text))")
        }
        if let archived = expect.mailArchived, after.mailArchived - before.mailArchived != archived {
            problems.append("\(after.mailArchived - before.mailArchived) mails archived, expected \(archived); reply: \(quote(text))")
        }
        if let links = expect.links, reply.links.count + reply.news.count < links {
            problems.append("\(reply.links.count) links, expected at least \(links): \(quote(text))")
        }

        // The online understanding: exactly what left the phone, and the line shown meanwhile.
        if let sent = expect.sentOnline {
            let words = world.onlineLog.words
            if sent == "none" {
                if let words {
                    problems.append("sent online when nothing should go: \(quote(words))")
                }
            } else if words != sent {
                problems.append("sent online \(words.map(quote) ?? "nothing"), expected exactly \(quote(sent))")
            }
        }
        let prompt = world.onlineLog.prompt ?? ""
        for pattern in expect.sentPromptHas ?? [] where !matches(prompt, pattern) {
            problems.append("what was sent online lacks /\(pattern)/: \(quote(prompt))")
        }
        for pattern in expect.sentPromptLacks ?? [] where matches(prompt, pattern) {
            problems.append("what was sent online has /\(pattern)/: \(quote(prompt))")
        }
        if let checking = expect.checking {
            let shown = world.dependencies.progress.last == AideSession.checkingLine
            if shown != checking {
                problems.append(checking ? "no \"\(AideSession.checkingLine)\" line while it went online" : "showed \"\(AideSession.checkingLine)\" when nothing went online")
            }
        }

        // Documents, and the notes copy.
        if let added = expect.documentsAdded, after.documents - before.documents != added {
            problems.append("\(after.documents - before.documents) documents added, expected \(added); reply: \(quote(text))")
        }
        if expect.exportHas != nil || expect.exportLacks != nil || expect.exportPictures != nil {
            let copy = NotesExportText.render(notes, exportedAt: world.clock.now, calendar: ScenarioWorld.calendar,
                                              locale: ScenarioWorld.locale)
            for pattern in expect.exportHas ?? [] where !matches(copy, pattern) {
                problems.append("the notes copy lacks /\(pattern)/: \(quote(copy))")
            }
            for pattern in expect.exportLacks ?? [] where matches(copy, pattern) {
                problems.append("the notes copy has /\(pattern)/: \(quote(copy))")
            }
            if let count = expect.exportPictures, NotesExportText.copiedPictures(notes).count != count {
                problems.append("the notes copy copies \(NotesExportText.copiedPictures(notes).count) pictures, expected \(count)")
            }
        }
        return problems
    }

    /// The checks after he spoke into the message box.
    static func dictated(_ expect: ScenarioExpect, box: String, sent: Bool) -> [String] {
        var problems: [String] = []
        if let expected = expect.box, box != expected {
            problems.append("the message box holds \(quote(box)), expected \(quote(expected))")
        }
        if let expected = expect.sent, expected != sent {
            problems.append(sent ? "it was sent by itself; the mic must only type" : "nothing was sent")
        }
        return problems
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func quote(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " / ")
        return "\"" + (flat.count > 220 ? String(flat.prefix(220)) + "..." : flat) + "\""
    }
}
