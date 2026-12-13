import FoundationModels
import XCTest
@testable import Aide

final class ModelStatusTests: XCTestCase {
    func testAvailableHasNoNotice() {
        XCTAssertEqual(ModelStatus(.available), .available)
        XCTAssertNil(ModelStatus.available.notice)
    }

    func testEachUnavailableReasonMapsToItsOwnStatus() {
        XCTAssertEqual(ModelStatus(.unavailable(.deviceNotEligible)), .deviceNotEligible)
        XCTAssertEqual(ModelStatus(.unavailable(.appleIntelligenceNotEnabled)), .appleIntelligenceNotEnabled)
        XCTAssertEqual(ModelStatus(.unavailable(.modelNotReady)), .modelNotReady)
    }

    func testAppleIntelligenceOffSaysWhereToTurnItOn() {
        let notice = ModelStatus.appleIntelligenceNotEnabled.notice ?? ""
        XCTAssertTrue(notice.contains("Apple Intelligence is off"), notice)
        XCTAssertTrue(notice.contains("Settings > Apple Intelligence & Siri"), notice)
    }

    func testModelNotReadySaysToWait() {
        let notice = ModelStatus.modelNotReady.notice ?? ""
        XCTAssertTrue(notice.contains("try again in a few minutes"), notice)
    }

    func testIneligibleDeviceSaysSo() {
        let notice = ModelStatus.deviceNotEligible.notice ?? ""
        XCTAssertTrue(notice.contains("can't run Apple Intelligence"), notice)
    }

    func testEveryUnavailableStatusHasOneLineNotice() {
        let statuses: [ModelStatus] = [.deviceNotEligible, .appleIntelligenceNotEnabled, .modelNotReady, .unavailableOther]
        for status in statuses {
            let notice = status.notice
            XCTAssertNotNil(notice)
            XCTAssertFalse(notice?.contains("\n") ?? true)
        }
    }
}
