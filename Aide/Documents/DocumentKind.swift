import Foundation

/// The fixed list of kinds a document can be. The model may only pick one of these, and the owner
/// confirms it with one tap.
enum DocumentKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case aadhaar
    case pan
    case passport
    case drivingLicence
    case voterID
    case bankAccount
    case card
    case healthInsurance
    case termInsurance
    case waterBill
    case propertyTax
    case otherBill
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aadhaar: return "Aadhaar"
        case .pan: return "PAN card"
        case .passport: return "Passport"
        case .drivingLicence: return "Driving licence"
        case .voterID: return "Voter ID"
        case .bankAccount: return "Bank account"
        case .card: return "Card"
        case .healthInsurance: return "Health insurance"
        case .termInsurance: return "Term insurance"
        case .waterBill: return "Water bill"
        case .propertyTax: return "Property tax receipt"
        case .otherBill: return "Bill receipt"
        case .other: return "Other document"
        }
    }

    var group: DocumentGroup {
        switch self {
        case .aadhaar, .pan, .passport, .drivingLicence, .voterID: return .identity
        case .bankAccount: return .bank
        case .card: return .card
        case .healthInsurance, .termInsurance: return .insurance
        case .waterBill, .propertyTax, .otherBill: return .bill
        case .other: return .other
        }
    }

    /// How often a bill of this kind comes: water monthly, property tax yearly.
    var cycle: BillCycle? {
        switch self {
        case .waterBill: return .monthly
        case .propertyTax: return .yearly
        default: return nil
        }
    }

    /// The fields the form shows for this kind, in order.
    var fields: [FieldKey] {
        switch self {
        case .aadhaar: return [.number, .name, .dateOfBirth]
        case .pan: return [.number, .name, .dateOfBirth]
        case .passport: return [.number, .name, .dateOfBirth, .issued, .expiry]
        case .drivingLicence: return [.number, .name, .dateOfBirth, .issued, .expiry]
        case .voterID: return [.number, .name]
        case .bankAccount: return [.accountNumber, .name, .bank, .ifsc, .branch]
        case .card: return [.cardNumber, .name, .bank, .expiry, .cvv, .statementDay, .dueDay]
        case .healthInsurance, .termInsurance: return [.policyNumber, .name, .insurer, .amount, .issued, .expiry]
        case .waterBill, .propertyTax, .otherBill: return [.consumerNumber, .amount, .billDate, .period]
        case .other: return [.number, .name, .issued, .expiry]
        }
    }

    /// The words he may use for it, typos tolerated by `FuzzyWords`. Multi-word phrases are
    /// matched as phrases.
    var words: [String] {
        switch self {
        case .aadhaar: return ["aadhaar", "aadhar", "adhar", "adhaar", "aadar", "adhar card", "uid", "uidai", "aadhaar card"]
        case .pan: return ["pan", "pan card", "pan number", "permanent account number"]
        case .passport: return ["passport", "passports"]
        case .drivingLicence: return ["driving licence", "driving license", "licence", "license", "dl", "driver licence", "driving licence card"]
        case .voterID: return ["voter id", "voter card", "voter", "epic", "election card"]
        case .bankAccount: return ["bank account", "bank details", "account details", "bank", "ifsc", "account number", "savings account"]
        case .card: return ["card", "cards", "credit card", "credit cards", "debit card", "debit cards"]
        case .healthInsurance: return ["health insurance", "mediclaim", "medical insurance", "health policy", "health cover"]
        case .termInsurance: return ["term insurance", "term plan", "life insurance", "term policy", "life cover"]
        case .waterBill: return ["water bill", "water bills", "water receipt", "water tax"]
        case .propertyTax: return ["property tax", "house tax", "property tax receipt", "municipal tax"]
        case .otherBill: return ["bill", "bills", "receipt", "receipts", "electricity bill", "gas bill", "phone bill"]
        case .other: return ["certificate", "certificates", "papers"]
        }
    }

    /// Kinds whose number is found by code alone, so the model is never asked.
    static func byNumber(_ found: [FieldKey: FoundField]) -> DocumentKind? {
        if found[.cardNumber] != nil { return .card }
        if let number = found[.number] {
            switch number.idType {
            case .pan: return .pan
            case .aadhaar: return .aadhaar
            case .passport: return .passport
            case nil: break
            }
        }
        return nil
    }
}

enum DocumentGroup: String, Codable, Sendable {
    case identity, bank, card, insurance, bill, other

    var title: String {
        switch self {
        case .identity: return "Identity"
        case .bank: return "Bank accounts"
        case .card: return "Cards"
        case .insurance: return "Insurance"
        case .bill: return "Bills and receipts"
        case .other: return "Other documents"
        }
    }
}

enum BillCycle: String, Codable, Sendable {
    case monthly, yearly
}

/// The fields a document can hold. The sensitive ones are kept sealed and shown masked.
enum FieldKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case number
    case accountNumber
    case cardNumber
    case cvv
    case policyNumber
    case name
    case dateOfBirth
    case bank
    case ifsc
    case branch
    case insurer
    case consumerNumber
    case amount
    case billDate
    case period
    case issued
    case expiry
    case statementDay
    case dueDay

    var id: String { rawValue }

    var label: String {
        switch self {
        case .number: return "Number"
        case .accountNumber: return "Account number"
        case .cardNumber: return "Card number"
        case .cvv: return "CVV"
        case .policyNumber: return "Policy number"
        case .name: return "Name"
        case .dateOfBirth: return "Date of birth"
        case .bank: return "Bank"
        case .ifsc: return "IFSC"
        case .branch: return "Branch"
        case .insurer: return "Insurer"
        case .consumerNumber: return "Consumer number"
        case .amount: return "Amount"
        case .billDate: return "Bill date"
        case .period: return "For"
        case .issued: return "Issued"
        case .expiry: return "Expires"
        case .statementDay: return "Statement day"
        case .dueDay: return "Payment due day"
        }
    }

    /// Kept sealed behind Face ID, shown masked to the last 4, never sent to the model, spoken or
    /// put in the conversation summary.
    var isSensitive: Bool {
        switch self {
        case .number, .accountNumber, .cardNumber, .cvv, .policyNumber: return true
        default: return false
        }
    }

    /// Typed by him only, never read from a picture.
    var isTypedOnly: Bool {
        self == .cvv
    }
}

/// A field found in the text or his words, before it is saved.
struct FoundField: Equatable, Sendable {
    enum IDType: String, Equatable, Sendable {
        case aadhaar, pan, passport
    }

    var value: String
    /// False when code is not sure: the owner is asked one short question.
    var sure: Bool
    var idType: IDType?

    init(_ value: String, sure: Bool = true, idType: IDType? = nil) {
        self.value = value
        self.sure = sure
        self.idType = idType
    }
}
