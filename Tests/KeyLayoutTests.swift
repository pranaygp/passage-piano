import XCTest
@testable import Passage

final class KeyLayoutTests: XCTestCase {
    func testSplitUsesWhiteKeyWidths() throws {
        let keys = KeyLayout(low: 60, high: 72) // C4 through C5, eight white keys
        let afterE = try XCTUnwrap(keys.split(at: 0.60))
        XCTAssertEqual(afterE.lower.high, 64)
        XCTAssertEqual(afterE.upper.low, 65)
        let afterB = try XCTUnwrap(keys.split(at: 0.64))
        XCTAssertEqual(afterB.lower.high, 71)
        XCTAssertEqual(afterB.upper.low, 72)
    }

    func testSplitKeepsAllKeysIncludingBlackEndpoints() throws {
        let keys = KeyLayout(low: 49, high: 70)
        let halves = try XCTUnwrap(keys.split(at: 0.5))
        XCTAssertEqual(halves.lower.whites + halves.upper.whites, keys.whites)
        XCTAssertEqual(halves.lower.blacks + halves.upper.blacks, keys.blacks)
        XCTAssertEqual(halves.lower.high + 1, halves.upper.low)
        XCTAssertFalse(KeyLayout.isBlack(halves.lower.high))
        XCTAssertFalse(KeyLayout.isBlack(halves.upper.low))
    }

    func testRangeWithoutAnAdjacentWhitePairCannotSplit() {
        XCTAssertNil(KeyLayout(low: 60, high: 63).split(at: 0.5))
        XCTAssertNil(KeyLayout(low: 61, high: 61).split(at: 0.5))
    }
}
