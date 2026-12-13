import XCTest
@testable import Aide

final class ChatLayoutTests: XCTestCase {
    func testEmptyChatCentresTheBox() {
        XCTAssertEqual(ChatLayout(messageCount: 0), .empty)
    }

    func testFirstMessageMovesTheBoxToTheBottom() {
        XCTAssertEqual(ChatLayout(messageCount: 1), .conversation)
        XCTAssertEqual(ChatLayout(messageCount: 12), .conversation)
    }
}
