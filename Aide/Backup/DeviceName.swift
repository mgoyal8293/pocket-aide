import Foundation
import UIKit

/// The name this install gives itself in the backup's device list: the kind of device and the day
/// Friday was set up on it ("iPhone, set up 15 Dec 2026"), since iOS gives apps only the generic
/// device name.
enum DeviceName {
    @MainActor
    static func current(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return "\(UIDevice.current.model), set up \(formatter.string(from: now))"
    }
}
