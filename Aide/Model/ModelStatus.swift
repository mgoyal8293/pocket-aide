import FoundationModels

/// Whether the on-device model can answer, and the one line the owner sees when it cannot.
enum ModelStatus: Equatable {
    case available
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case unavailableOther

    init(_ availability: SystemLanguageModel.Availability) {
        switch availability {
        case .available:
            self = .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                self = .deviceNotEligible
            case .appleIntelligenceNotEnabled:
                self = .appleIntelligenceNotEnabled
            case .modelNotReady:
                self = .modelNotReady
            @unknown default:
                self = .unavailableOther
            }
        }
    }

    /// The notice shown above the chat, or nil when the model is ready.
    var notice: String? {
        switch self {
        case .available:
            return nil
        case .deviceNotEligible:
            return "This iPhone can't run Apple Intelligence, so Friday can't answer here. It needs an iPhone 15 Pro or newer."
        case .appleIntelligenceNotEnabled:
            return "Apple Intelligence is off. Turn it on in Settings > Apple Intelligence & Siri, then come back to Friday."
        case .modelNotReady:
            return "Apple Intelligence is still getting its model ready. Keep the iPhone on Wi-Fi and charging, and try again in a few minutes."
        case .unavailableOther:
            return "The on-device model isn't available right now. Check Settings > Apple Intelligence & Siri, then try again."
        }
    }
}
