import Foundation

/// Everything Friday does with medicines, in code: list, show, refill, update quantity, change
/// dosage, add and remove, the questions it asks along the way, and the refill notifications.
/// Every reply is built from the store; nothing here is the model's words.
///
/// The three changes are Aegis's, and they are not variations on each other:
/// - **Refill ADDS** the tablets bought to what is left.
/// - **Update quantity REPLACES** the stock with the total stated.
/// - **Change dosage** leaves the stock alone; only how fast it runs down changes.
struct MedicineDesk {
    let store: any MedicineStore
    let notifier: any MedicineNotifier
    let state: MedicineConversationState
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date

    /// The most tablets one change may add or set, and the most per dose slot; anything larger is
    /// taken as a slip and asked again.
    static let largestQuantity: Double = 10_000
    static let largestDose: Double = 20

    private var reply: MedicineReply {
        MedicineReply(calendar: calendar, locale: locale)
    }

    // MARK: Finding one

    enum Found {
        case one(Medicine)
        case several([Medicine])
        case missing(String)
    }

    /// The medicine a name means. No name means the one last talked about ("refill it").
    func find(_ name: String?) -> Found {
        let medicines: [Medicine]
        do {
            medicines = try store.all()
        } catch {
            return .missing(Self.unreadable(error))
        }
        let words = MedicineWords.normalized(name ?? "")
        guard !words.isEmpty, !["it", "this", "that", "this one", "that one"].contains(words) else {
            if let focus = state.focus, let medicine = medicines.first(where: { $0.id == focus.id }) {
                return .one(medicine)
            }
            return .missing(medicines.isEmpty
                ? "You have no medicines yet. Say \"add a medicine\" to add one."
                : "Which medicine? Say its name, or say \"medicines\" to see the list.")
        }
        if let exact = medicines.first(where: { MedicineWords.normalized($0.name) == words }) {
            return .one(exact)
        }
        let close = medicines.filter {
            let name = MedicineWords.normalized($0.name)
            return name.contains(words) || words.contains(name)
        }
        switch close.count {
        case 0:
            return .missing("I couldn't find \"\(name ?? "")\" in your medicines. Say \"medicines\" to see the list.")
        case 1:
            return .one(close[0])
        default:
            return .several(MedicineMaths.sortedByRunOut(close, calendar: calendar))
        }
    }

    private func which(_ medicines: [Medicine]) -> MedicineOutput {
        state.setListed(medicines)
        let names = medicines.map(\.name).joined(separator: ", ")
        return MedicineOutput(
            text: "More than one medicine fits: \(names). Which one?",
            actions: MedicineReply.openActions(for: medicines))
    }

    // MARK: List and show

    func list() -> MedicineOutput {
        state.setPrompt(nil)
        do {
            let medicines = MedicineMaths.sortedByRunOut(try store.all(), calendar: calendar)
            state.setListed(medicines)
            return MedicineOutput(
                text: reply.list(medicines, now: now()),
                actions: MedicineReply.openActions(for: medicines))
        } catch {
            return MedicineOutput(text: Self.unreadable(error))
        }
    }

    /// No name lists them all.
    func show(name: String?) -> MedicineOutput {
        if MedicineWords.normalized(name ?? "").isEmpty, state.focus == nil {
            return list()
        }
        switch find(name) {
        case .one(let medicine): return show(medicine)
        case .several(let medicines): return which(medicines)
        case .missing(let text): return MedicineOutput(text: text)
        }
    }

    func show(_ medicine: Medicine) -> MedicineOutput {
        state.setPrompt(nil)
        state.setFocus(medicine)
        return MedicineOutput(
            text: reply.detail(medicine, now: now()),
            actions: MedicineReply.actions(for: medicine))
    }

    // MARK: Refill adds, update replaces

    /// Adds `tablets` to what is left. Nil tablets asks how many.
    func refill(name: String?, tablets: Double?) async -> MedicineOutput {
        switch find(name) {
        case .one(let medicine):
            guard let tablets else { return askRefill(medicine) }
            return await refill(medicine, adding: tablets)
        case .several(let medicines): return which(medicines)
        case .missing(let text): return MedicineOutput(text: text)
        }
    }

    func refill(_ medicine: Medicine, adding tablets: Double) async -> MedicineOutput {
        guard tablets > 0, tablets <= Self.largestQuantity else {
            state.setPrompt(.refill(medicine.id))
            state.setFocus(medicine)
            return MedicineOutput(text: "A refill needs a number of tablets more than 0. How many tablets of \(medicine.name) are you adding?")
        }
        let left = outlook(medicine).remaining
        let changed = MedicineMaths.refilled(medicine, adding: tablets, now: now(), calendar: calendar)
        if let problem = save(changed) { return problem }
        await reschedule(changed)
        state.setPrompt(nil)
        state.setFocus(changed)
        let text = "Refilled \(changed.name): \(MedicineReply.number(left)) left + \(MedicineReply.number(tablets)) added = \(MedicineReply.tablets(changed.quantity)).\n\n"
            + reply.detail(changed, now: now())
        return MedicineOutput(text: text, actions: MedicineReply.actions(for: changed))
    }

    private func askRefill(_ medicine: Medicine) -> MedicineOutput {
        state.setFocus(medicine)
        state.setPrompt(.refill(medicine.id))
        return MedicineOutput(text: "How many tablets of \(medicine.name) are you adding? They are added to the \(MedicineReply.number(outlook(medicine).remaining)) left.")
    }

    /// Replaces the stock with `total`. Nil total asks for it.
    func updateQuantity(name: String?, total: Double?) async -> MedicineOutput {
        switch find(name) {
        case .one(let medicine):
            guard let total else { return askQuantity(medicine) }
            return await updateQuantity(medicine, to: total)
        case .several(let medicines): return which(medicines)
        case .missing(let text): return MedicineOutput(text: text)
        }
    }

    func updateQuantity(_ medicine: Medicine, to total: Double) async -> MedicineOutput {
        guard total >= 0, total <= Self.largestQuantity else {
            state.setPrompt(.quantity(medicine.id))
            state.setFocus(medicine)
            return MedicineOutput(text: "That isn't a quantity I can use. How many tablets of \(medicine.name) do you have in total?")
        }
        let changed = MedicineMaths.updated(medicine, total: total, now: now(), calendar: calendar)
        if let problem = save(changed) { return problem }
        await reschedule(changed)
        state.setPrompt(nil)
        state.setFocus(changed)
        let text = "Updated \(changed.name): the quantity is now \(MedicineReply.tablets(total)).\n\n"
            + reply.detail(changed, now: now())
        return MedicineOutput(text: text, actions: MedicineReply.actions(for: changed))
    }

    private func askQuantity(_ medicine: Medicine) -> MedicineOutput {
        state.setFocus(medicine)
        state.setPrompt(.quantity(medicine.id))
        return MedicineOutput(text: "How many tablets of \(medicine.name) do you have in total? This replaces the \(MedicineReply.number(outlook(medicine).remaining)) I have now.")
    }

    // MARK: Change dosage

    /// Sets the dose per slot, leaving the stock alone. With no slot given, asks for each in turn;
    /// with some given, the slots not named are 0.
    func changeDosage(name: String?, slots: [Double?]) async -> MedicineOutput {
        switch find(name) {
        case .one(let medicine):
            guard slots.contains(where: { $0 != nil }) else { return askDosage(medicine, answered: []) }
            return await changeDosage(medicine, to: DoseSlots(slots.map { $0 ?? 0 }))
        case .several(let medicines): return which(medicines)
        case .missing(let text): return MedicineOutput(text: text)
        }
    }

    func changeDosage(_ medicine: Medicine, to doses: DoseSlots) async -> MedicineOutput {
        guard doses.values.allSatisfy({ $0 >= 0 && $0 <= Self.largestDose }) else {
            return askDosage(medicine, answered: [])
        }
        let changed = MedicineMaths.redosed(medicine, to: doses, now: now(), calendar: calendar)
        if let problem = save(changed) { return problem }
        await reschedule(changed)
        state.setPrompt(nil)
        state.setFocus(changed)
        let text = "Changed the dosage of \(changed.name) to \(MedicineReply.dosage(doses)). The stock is unchanged at \(MedicineReply.tablets(changed.quantity)).\n\n"
            + reply.detail(changed, now: now())
        return MedicineOutput(text: text, actions: MedicineReply.actions(for: changed))
    }

    private func askDosage(_ medicine: Medicine, answered: [Double]) -> MedicineOutput {
        state.setFocus(medicine)
        state.setPrompt(.dosage(medicine.id, answered: answered))
        let index = answered.count
        return MedicineOutput(text: MedicineReply.slotQuestion(medicine.name, slot: index, current: medicine.doses.values[index]))
    }

    // MARK: Add and remove

    /// Adds a medicine. What is not given is asked for: the name, then the tablets in hand, then
    /// each slot. With some slots given, the slots not named are 0.
    func add(name: String?, quantity: Double?, slots: [Double?]) async -> MedicineOutput {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let answered: [Double]? = slots.contains(where: { $0 != nil }) ? slots.map { $0 ?? 0 } : nil
        return await continueAdding(
            name: trimmed.isEmpty ? nil : trimmed, quantity: quantity, answered: answered ?? [])
    }

    private func continueAdding(name: String?, quantity: Double?, answered: [Double]) async -> MedicineOutput {
        guard let name else {
            state.setPrompt(.add(name: nil, quantity: quantity, answered: answered))
            return MedicineOutput(text: "What is the medicine called?")
        }
        if case .one(let existing) = find(name),
           MedicineWords.normalized(existing.name) == MedicineWords.normalized(name) {
            state.setPrompt(nil)
            state.setFocus(existing)
            return MedicineOutput(
                text: "You already have \(existing.name). Refill it or update its quantity instead.\n\n" + reply.detail(existing, now: now()),
                actions: MedicineReply.actions(for: existing))
        }
        guard let quantity else {
            state.setPrompt(.add(name: name, quantity: nil, answered: answered))
            // What was understood is said back, so a wrong dose is caught before it is saved.
            let understood = zip(DoseSlots.names, answered).filter { $0.1 > 0 }.map { slot, count in
                let when = slot == "morning" || slot == "afternoon" ? "in the \(slot)" : "at \(slot)"
                return "\(MedicineReply.number(count)) \(count == 1 ? "tablet" : "tablets") \(when)"
            }
            let lead = understood.isEmpty ? "" : "\(name): \(understood.joined(separator: ", ")). "
            return MedicineOutput(text: lead + "How many tablets of \(name) do you have now?")
        }
        guard quantity >= 0, quantity <= Self.largestQuantity else {
            state.setPrompt(.add(name: name, quantity: nil, answered: answered))
            return MedicineOutput(text: "That isn't a quantity I can use. How many tablets of \(name) do you have now?")
        }
        guard answered.count >= DoseSlots.names.count else {
            state.setPrompt(.add(name: name, quantity: quantity, answered: answered))
            return MedicineOutput(text: MedicineReply.slotQuestion(name, slot: answered.count, current: nil))
        }
        let doses = DoseSlots(answered)
        guard doses.values.allSatisfy({ $0 >= 0 && $0 <= Self.largestDose }) else {
            state.setPrompt(.add(name: name, quantity: quantity, answered: []))
            return MedicineOutput(text: MedicineReply.slotQuestion(name, slot: 0, current: nil))
        }

        let medicine = Medicine(name: name, quantity: quantity, doses: doses,
                                quantitySetOn: calendar.startOfDay(for: now()))
        if let problem = save(medicine) { return problem }
        await reschedule(medicine)
        state.setPrompt(nil)
        state.setFocus(medicine)
        let firstTime = await notifier.permission() == .notDetermined
        var text = "Added \(medicine.name).\n\n" + reply.detail(medicine, now: now())
        if firstTime {
            text += "\n\n" + MedicineReply.permissionWhy
        }
        return MedicineOutput(text: text, actions: MedicineReply.actions(for: medicine),
                              asksNotificationPermission: firstTime)
    }

    /// Offers to remove a medicine; only Yes removes it.
    func offerRemoval(name: String?) -> MedicineOutput {
        switch find(name) {
        case .one(let medicine):
            state.setPrompt(nil)
            state.setFocus(medicine)
            let removal = PendingMedicineRemoval(id: UUID(), medicineID: medicine.id, name: medicine.name)
            state.offerRemoval(removal)
            let left = outlook(medicine).remaining
            return MedicineOutput(
                text: "Remove \(medicine.name) (\(MedicineReply.tablets(left)) left, \(MedicineReply.dosage(medicine.doses))) from your medicines? Its refill notification goes too.",
                confirmation: removal.id)
        case .several(let medicines): return which(medicines)
        case .missing(let text): return MedicineOutput(text: text)
        }
    }

    /// Yes on a removal. Nil when the id is not a medicine removal.
    func confirmRemoval(_ id: UUID) async -> String? {
        guard let removal = state.takeRemoval(id) else { return nil }
        do {
            guard try store.all().contains(where: { $0.id == removal.medicineID }) else {
                return "\(removal.name) is no longer in your medicines, so nothing was changed."
            }
            try store.remove(id: removal.medicineID)
        } catch {
            return "I couldn't remove \(removal.name) (\(error.localizedDescription)). Nothing was changed."
        }
        await notifier.cancel(medicineID: removal.medicineID)
        if state.focus?.id == removal.medicineID {
            state.setFocus(nil)
        }
        return "Removed \(removal.name) from your medicines."
    }

    /// Cancel on a removal. Nil when the id is not a medicine removal.
    func cancelRemoval(_ id: UUID) -> String? {
        guard let removal = state.takeRemoval(id) else { return nil }
        return "Cancelled. \(removal.name) is still in your medicines."
    }

    // MARK: Buttons and answers handled without the model

    /// A button under a reply was tapped.
    func tap(_ kind: ChatAction.Kind) async -> MedicineOutput {
        let id: UUID
        switch kind {
        case .openMedicine(let medicineID), .refill(let medicineID),
             .changeDosage(let medicineID), .updateQuantity(let medicineID):
            id = medicineID
        }
        let medicine: Medicine
        do {
            guard let found = try store.all().first(where: { $0.id == id }) else {
                return MedicineOutput(text: "That medicine is no longer in your list. Say \"medicines\" to see it.")
            }
            medicine = found
        } catch {
            return MedicineOutput(text: Self.unreadable(error))
        }
        switch kind {
        case .openMedicine: return show(medicine)
        case .refill: return askRefill(medicine)
        case .changeDosage: return askDosage(medicine, answered: [])
        case .updateQuantity: return askQuantity(medicine)
        }
    }

    /// A message handled in code: the answer to the question Friday just asked, "medicines" or
    /// "refill", or "refill it with 30" / "update quantity to 50" about the medicine last talked
    /// about. Nil sends the message on to the model.
    func direct(_ text: String) async -> MedicineOutput? {
        if let prompt = state.prompt {
            if MedicineWords.isCancel(text) {
                state.setPrompt(nil)
                return MedicineOutput(text: "Cancelled. Nothing was changed.")
            }
            if let answered = await answer(prompt, with: text) {
                return answered
            }
            // Not an answer: the question is dropped and the message is read as a new request.
            state.setPrompt(nil)
        }
        if MedicineWords.isListRequest(text) {
            return list()
        }
        if state.focus != nil, let tablets = MedicineWords.refillAmount(text) {
            return await refill(name: nil, tablets: tablets)
        }
        if state.focus != nil, let total = MedicineWords.updatedQuantity(text) {
            return await updateQuantity(name: nil, total: total)
        }
        return nil
    }

    /// Whether `direct` would answer this without the model, so it works with the model off.
    func answersInCode(_ text: String) -> Bool {
        if state.prompt != nil || MedicineWords.isListRequest(text) {
            return true
        }
        return state.focus != nil
            && (MedicineWords.refillAmount(text) != nil || MedicineWords.updatedQuantity(text) != nil)
    }

    private func answer(_ prompt: MedicinePrompt, with text: String) async -> MedicineOutput? {
        if case .add(name: nil, quantity: let quantity, answered: let answered) = prompt {
            // A name is a few words. Anything else ("medicines", "remind me to call the pharmacy")
            // is a change of mind: the question is dropped and the message read as a new request.
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = name.split(whereSeparator: \.isWhitespace).count
            guard !name.isEmpty, name.count <= 40, words <= 4, MedicineWords.amount(name) == nil,
                  !MedicineWords.isListRequest(name), MedicineWords.refillAmount(name) == nil
            else { return nil }
            return await continueAdding(name: name, quantity: quantity, answered: answered)
        }
        guard let amount = MedicineWords.amount(text) else { return nil }
        switch prompt {
        case .refill(let id):
            guard let medicine = medicine(id) else { return gone() }
            return await refill(medicine, adding: amount)
        case .quantity(let id):
            guard let medicine = medicine(id) else { return gone() }
            return await updateQuantity(medicine, to: amount)
        case .dosage(let id, answered: let answered):
            guard let medicine = medicine(id) else { return gone() }
            guard amount <= Self.largestDose else {
                return MedicineOutput(text: "That is more than \(MedicineReply.number(Self.largestDose)) tablets in one go. " + MedicineReply.slotQuestion(medicine.name, slot: answered.count, current: medicine.doses.values[answered.count]))
            }
            let next = answered + [amount]
            if next.count < DoseSlots.names.count {
                return askDosage(medicine, answered: next)
            }
            return await changeDosage(medicine, to: DoseSlots(next))
        case .add(name: let name, quantity: let quantity, answered: let answered):
            if quantity == nil {
                return await continueAdding(name: name, quantity: amount, answered: answered)
            }
            guard amount <= Self.largestDose else {
                return MedicineOutput(text: "That is more than \(MedicineReply.number(Self.largestDose)) tablets in one go. " + MedicineReply.slotQuestion(name ?? "", slot: answered.count, current: nil))
            }
            return await continueAdding(name: name, quantity: quantity, answered: answered + [amount])
        }
    }

    private func medicine(_ id: UUID) -> Medicine? {
        (try? store.all())?.first(where: { $0.id == id })
    }

    private func gone() -> MedicineOutput {
        state.setPrompt(nil)
        return MedicineOutput(text: "That medicine is no longer in your list, so nothing was changed.")
    }

    // MARK: Notifications and the line on opening

    /// "Metformin runs out in 8 days" for each medicine at its refill lead, soonest first; nil
    /// when none is. Works whether or not notifications are allowed.
    func lowStockLine() -> String? {
        guard let medicines = try? store.all() else { return nil }
        let at = now()
        let lines = MedicineMaths.sortedByRunOut(medicines, calendar: calendar)
            .filter { MedicineMaths.isDueForRefill($0, now: at, calendar: calendar) }
            .compactMap { MedicineReply.runsOut($0.name, outlook($0)) }
        return lines.isEmpty ? nil : lines.joined(separator: ". ") + "."
    }

    /// Schedules this medicine's refill notice from its run-out date, replacing the one before,
    /// or cancels it when there is none to give (no dose, no stock).
    func reschedule(_ medicine: Medicine) async {
        guard let fireDate = MedicineMaths.refillNotice(medicine, now: now(), calendar: calendar) else {
            await notifier.cancel(medicineID: medicine.id)
            return
        }
        await notifier.schedule(reply.notice(medicine, at: fireDate))
    }

    func rescheduleAll() async {
        guard let medicines = try? store.all() else { return }
        for medicine in medicines {
            await reschedule(medicine)
        }
    }

    /// Asks iOS for notifications; once allowed, every notice is scheduled again, once, since any
    /// scheduled before the answer may not have been kept.
    func requestNotificationPermission() async {
        guard await notifier.permission() == .notDetermined else { return }
        if await notifier.requestPermission() {
            await rescheduleAll()
        }
    }

    // MARK: Support

    private func outlook(_ medicine: Medicine) -> MedicineMaths.Outlook {
        MedicineMaths.outlook(medicine, now: now(), calendar: calendar)
    }

    private func save(_ medicine: Medicine) -> MedicineOutput? {
        do {
            try store.save(medicine)
            return nil
        } catch {
            return MedicineOutput(text: "I couldn't save \(medicine.name) (\(error.localizedDescription)). Nothing was changed.")
        }
    }

    private static func unreadable(_ error: Error) -> String {
        "I couldn't read your medicines (\(error.localizedDescription))."
    }
}
