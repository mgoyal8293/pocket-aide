import Foundation

/// The words Friday shows for medicines, built in code from the store and `MedicineMaths`.
struct MedicineReply {
    let calendar: Calendar
    let locale: Locale

    /// A tablet count as people write it: 30, 0.5, 12.25.
    static func number(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        var text = String(format: "%.2f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        return text
    }

    static func tablets(_ value: Double) -> String {
        "\(number(value)) tablet\(value == 1 ? "" : "s")"
    }

    /// "8 days left", "less than a day left", "run out".
    static func daysLeft(_ outlook: MedicineMaths.Outlook) -> String {
        guard let days = outlook.daysRemaining else { return "no dose set" }
        if outlook.remaining <= 0 { return "run out" }
        let whole = Int(days.rounded(.down))
        if whole == 0 { return "less than a day left" }
        return "\(whole) day\(whole == 1 ? "" : "s") left"
    }

    /// "runs out in 8 days", "runs out today", "has run out"; nil with no dose.
    static func runsOut(_ name: String, _ outlook: MedicineMaths.Outlook) -> String? {
        guard let days = outlook.daysRemaining else { return nil }
        if outlook.remaining <= 0 { return "\(name) has run out" }
        let whole = Int(days.rounded(.down))
        if whole == 0 { return "\(name) runs out today" }
        return "\(name) runs out in \(whole) day\(whole == 1 ? "" : "s")"
    }

    /// "Tuesday, December 22".
    func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEEMMMMd")
        return formatter.string(from: date)
    }

    /// "2 tablets a day (morning 1, dinner 1)", or "none set".
    static func dosage(_ doses: DoseSlots) -> String {
        let daily = MedicineMaths.dailyDose(doses)
        guard daily > 0 else { return "none set" }
        let slots = zip(DoseSlots.names, doses.values)
            .filter { $0.1 > 0 }
            .map { "\($0.0) \(number($0.1))" }
            .joined(separator: ", ")
        return "\(tablets(daily)) a day (\(slots))"
    }

    /// The list, soonest to run out first. Its first line is the count, so only that is spoken.
    func list(_ medicines: [Medicine], now: Date) -> String {
        guard !medicines.isEmpty else {
            return "You have no medicines yet. Say \"add a medicine\" to add one."
        }
        var lines = ["\(medicines.count) medicine\(medicines.count == 1 ? "" : "s"):"]
        for medicine in medicines {
            let outlook = MedicineMaths.outlook(medicine, now: now, calendar: calendar)
            lines.append("• \(medicine.name) - \(Self.daysLeft(outlook))")
        }
        lines.append("Tap one to see it, or name it.")
        return lines.joined(separator: "\n")
    }

    /// One medicine: quantity, daily dosage and days left.
    func detail(_ medicine: Medicine, now: Date) -> String {
        let outlook = MedicineMaths.outlook(medicine, now: now, calendar: calendar)
        var lines = [
            medicine.name,
            "Quantity: \(Self.tablets(outlook.remaining))",
            "Daily dosage: \(Self.dosage(medicine.doses))",
        ]
        if let runOut = outlook.runOut, let days = outlook.daysRemaining {
            if outlook.remaining <= 0 {
                lines.append("Days left: 0 - it ran out on \(day(runOut)).")
            } else {
                lines.append("Days left: \(Self.number(days.rounded(.down))) - runs out on \(day(runOut)).")
            }
        } else {
            lines.append("Days left: no dose is set, so the stock is not running down.")
        }
        return lines.joined(separator: "\n")
    }

    /// The buttons under one medicine.
    static func actions(for medicine: Medicine) -> [ChatAction] {
        [
            ChatAction(title: "Refill", kind: .refill(medicine.id)),
            ChatAction(title: "Change dosage", kind: .changeDosage(medicine.id)),
            ChatAction(title: "Update quantity", kind: .updateQuantity(medicine.id)),
        ]
    }

    /// One button per medicine, to open it.
    static func openActions(for medicines: [Medicine]) -> [ChatAction] {
        medicines.map { ChatAction(title: $0.name, kind: .openMedicine($0.id)) }
    }

    /// The question for one dose slot.
    static func slotQuestion(_ name: String, slot index: Int, current: Double?) -> String {
        let slot = DoseSlots.names[index]
        let now = current.map { " It is \(number($0)) now." } ?? ""
        return "\(name): how many tablets at \(slot)? Say 0 for none, or a fraction like 0.5.\(now)"
    }

    /// The text of the notification at the refill lead, worked out for the moment it comes.
    func notice(_ medicine: Medicine, at fireDate: Date) -> RefillNotice {
        let outlook = MedicineMaths.outlook(medicine, now: fireDate, calendar: calendar)
        let line = Self.runsOut(medicine.name, outlook) ?? "\(medicine.name) is running low"
        return RefillNotice(
            medicineID: medicine.id,
            fireDate: fireDate,
            title: "Refill \(medicine.name)",
            body: "About \(Self.tablets(outlook.remaining)) left - \(Self.lowercasedFirst(line, after: medicine.name))."
        )
    }

    /// "Metformin runs out in 8 days" becomes "runs out in 8 days" after the name.
    private static func lowercasedFirst(_ line: String, after name: String) -> String {
        guard line.hasPrefix(name + " ") else { return line }
        return String(line.dropFirst(name.count + 1))
    }

    static let permissionWhy = "Friday will ask to send you notifications, so it can tell you when a medicine is about to run out."
}

/// Reads what the owner types in answer to a medicine question, or as a whole request.
enum MedicineWords {
    private static let numberWords: [String: Double] = [
        "zero": 0, "none": 0, "no": 0, "nothing": 0, "nil": 0, "skip": 0, "-": 0,
        "half": 0.5, "a half": 0.5, "half a tablet": 0.5, "½": 0.5, "quarter": 0.25, "a quarter": 0.25, "¼": 0.25,
        "one": 1, "one tablet": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "one and a half": 1.5, "1 and a half": 1.5,
    ]

    /// Text in lower case with spaces tidied and end punctuation removed.
    static func normalized(_ text: String) -> String {
        var line = text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        while let last = line.last, ".!?,".contains(last) {
            line.removeLast()
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// A number of tablets: "30", "30 tablets", "0.5", "1/2", "half", "none". Nil when it is not one.
    static func amount(_ text: String) -> Double? {
        var line = normalized(text)
        for suffix in [" tablets", " tablet", " tabs", " tab", " pills", " pill"] where line.hasSuffix(suffix) {
            line = String(line.dropLast(suffix.count))
            break
        }
        line = line.trimmingCharacters(in: .whitespaces)
        if let word = numberWords[line] {
            return word
        }
        let parts = line.split(separator: "/")
        if parts.count == 2, let top = Double(parts[0]), let bottom = Double(parts[1]), bottom > 0 {
            return top / bottom
        }
        let decimal = line.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(decimal), value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// "medicines", "medicine list", "refill", "show my medicines": the list.
    static func isListRequest(_ text: String) -> Bool {
        var line = normalized(text)
        for prefix in ["please ", "show me ", "show ", "list ", "open ", "see ", "all my ", "all ", "my ", "the "] {
            if line.hasPrefix(prefix) { line = String(line.dropFirst(prefix.count)) }
        }
        if line.hasSuffix(" please") { line = String(line.dropLast(" please".count)) }
        return [
            "medicines", "medicine", "meds", "medicine list", "medicines list", "list of medicines",
            "refill", "refills", "medicines refill", "medicine refill", "refill medicines", "refill list",
        ].contains(line)
    }

    /// "refill it with 30", "refill 30", "refill with 30 tablets": the number added.
    static func refillAmount(_ text: String) -> Double? {
        let line = normalized(text)
        for prefix in ["refill it with ", "refill with ", "refill it ", "refill "] where line.hasPrefix(prefix) {
            return amount(String(line.dropFirst(prefix.count)))
        }
        return nil
    }

    /// "update quantity to 50", "set the quantity to 50": the new total.
    static func updatedQuantity(_ text: String) -> Double? {
        let line = normalized(text)
        for verb in ["update", "set", "change"] {
            for noun in ["quantity", "qty", "stock", "total"] {
                for prefix in ["\(verb) the \(noun) to ", "\(verb) \(noun) to ", "\(verb) the \(noun) ", "\(verb) \(noun) "]
                    where line.hasPrefix(prefix) {
                    return amount(String(line.dropFirst(prefix.count)))
                }
            }
        }
        return nil
    }

    static func isCancel(_ text: String) -> Bool {
        ["cancel", "stop", "never mind", "nevermind", "forget it", "no thanks"].contains(normalized(text))
    }
}
