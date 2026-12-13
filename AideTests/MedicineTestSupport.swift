import Foundation
@testable import Aide

/// Records what the planner asks of notifications instead of touching UserNotifications.
final class FakeMedicineNotifier: MedicineNotifier, @unchecked Sendable {
    private let lock = NSLock()
    private var _permission: NotificationPermission
    private let grants: Bool
    private var _scheduled: [UUID: RefillNotice] = [:]
    private var _scheduleCount = 0
    private var _cancelled: [UUID] = []
    private var _requests = 0

    init(permission: NotificationPermission = .allowed, grants: Bool = true) {
        _permission = permission
        self.grants = grants
    }

    /// The notice waiting for each medicine, as the phone would hold it (one per medicine).
    var scheduled: [UUID: RefillNotice] {
        lock.lock(); defer { lock.unlock() }
        return _scheduled
    }

    var scheduleCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _scheduleCount
    }

    var cancelled: [UUID] {
        lock.lock(); defer { lock.unlock() }
        return _cancelled
    }

    var permissionRequests: Int {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    func permission() async -> NotificationPermission {
        lock.lock(); defer { lock.unlock() }
        return _permission
    }

    func requestPermission() async -> Bool {
        lock.lock(); defer { lock.unlock() }
        _requests += 1
        _permission = grants ? .allowed : .denied
        return grants
    }

    func schedule(_ notice: RefillNotice) async {
        lock.lock(); defer { lock.unlock() }
        _scheduleCount += 1
        _scheduled[notice.medicineID] = notice
    }

    func cancel(medicineID: UUID) async {
        lock.lock(); defer { lock.unlock() }
        _cancelled.append(medicineID)
        _scheduled[medicineID] = nil
    }
}

enum MedicineFixture {
    /// A medicine whose quantity was set at the start of the given local day.
    static func medicine(_ name: String, _ quantity: Double, _ doses: DoseSlots,
                         setOn: Date = TestClock.now) -> Medicine {
        Medicine(name: name, quantity: quantity, doses: doses,
                 quantitySetOn: TestClock.calendar.startOfDay(for: setOn))
    }

    /// One tablet at morning and one at dinner: 2 a day.
    static let twiceADay = DoseSlots(morning: 1, dinner: 1)
}
