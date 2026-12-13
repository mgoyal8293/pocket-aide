import Foundation
import UserNotifications

/// Whether Friday may show notifications.
enum NotificationPermission: Equatable, Sendable {
    case notDetermined
    case allowed
    case denied
}

/// One medicine's refill notice: when it comes and what it says.
struct RefillNotice: Equatable, Sendable {
    let medicineID: UUID
    let fireDate: Date
    let title: String
    let body: String

    /// The notification's identifier: one per medicine, so scheduling again replaces it.
    var identifier: String {
        Self.identifier(for: medicineID)
    }

    static func identifier(for medicineID: UUID) -> String {
        "medicine-refill-" + medicineID.uuidString
    }
}

/// Schedules local notifications on the phone. No push: a free Apple ID cannot have it.
protocol MedicineNotifier: Sendable {
    func permission() async -> NotificationPermission
    /// Shows iOS's own question; true when the owner allowed it.
    func requestPermission() async -> Bool
    /// Schedules the notice, replacing any earlier one for that medicine.
    func schedule(_ notice: RefillNotice) async
    func cancel(medicineID: UUID) async
}

/// Local notifications through UserNotifications.
final class LocalMedicineNotifier: NSObject, MedicineNotifier, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let center: UNUserNotificationCenter
    private let calendar: Calendar

    init(center: UNUserNotificationCenter = .current(), calendar: Calendar = .autoupdatingCurrent) {
        self.center = center
        self.calendar = calendar
        super.init()
        // A notice that comes while Friday is open is still shown.
        center.delegate = self
    }

    func permission() async -> NotificationPermission {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        default:
            return .allowed
        }
    }

    func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func schedule(_ notice: RefillNotice) async {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: notice.fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        center.removePendingNotificationRequests(withIdentifiers: [notice.identifier])
        let request = UNNotificationRequest(identifier: notice.identifier, content: content, trigger: trigger)
        try? await center.add(request)
    }

    func cancel(medicineID: UUID) async {
        let identifier = RefillNotice.identifier(for: medicineID)
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

/// Schedules nothing: the default where no notifier is given.
struct SilentMedicineNotifier: MedicineNotifier {
    func permission() async -> NotificationPermission { .denied }
    func requestPermission() async -> Bool { false }
    func schedule(_ notice: RefillNotice) async {}
    func cancel(medicineID: UUID) async {}
}
