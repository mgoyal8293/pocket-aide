import Foundation

/// How many tablets are taken in each of the four slots of the day. A slot may hold a fraction
/// ("half a tablet at lunch" is 0.5).
struct DoseSlots: Codable, Equatable, Sendable {
    var morning: Double
    var afternoon: Double
    var lunch: Double
    var dinner: Double

    /// The slots in the order the owner names them, and the order they are asked for.
    static let names = ["morning", "afternoon", "lunch", "dinner"]

    static let none = DoseSlots(morning: 0, afternoon: 0, lunch: 0, dinner: 0)

    init(morning: Double = 0, afternoon: Double = 0, lunch: Double = 0, dinner: Double = 0) {
        self.morning = morning
        self.afternoon = afternoon
        self.lunch = lunch
        self.dinner = dinner
    }

    /// From values in the order of `names`; missing values are 0.
    init(_ values: [Double]) {
        func value(_ index: Int) -> Double { index < values.count ? values[index] : 0 }
        self.init(morning: value(0), afternoon: value(1), lunch: value(2), dinner: value(3))
    }

    /// The four values in the order of `names`.
    var values: [Double] {
        [morning, afternoon, lunch, dinner]
    }
}

/// One medicine on the phone. The stock is stored as it was when it was last set; what is left
/// today is always worked out from it (`MedicineMaths`), never stored.
struct Medicine: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var name: String
    /// Tablets in hand at the start of `quantitySetOn`.
    var quantity: Double
    var doses: DoseSlots
    /// The start of the local day the quantity was last set (added, refilled, updated, or carried
    /// over when the dose changed).
    var quantitySetOn: Date

    init(id: UUID = UUID(), name: String, quantity: Double, doses: DoseSlots, quantitySetOn: Date) {
        self.id = id
        self.name = name
        self.quantity = quantity
        self.doses = doses
        self.quantitySetOn = quantitySetOn
    }
}
