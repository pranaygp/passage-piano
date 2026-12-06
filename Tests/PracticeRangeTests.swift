import XCTest
@testable import Passage

final class PracticeRangeTests: XCTestCase {
    func testEveryBarIsReachableIncludingPickupAndTheLastPrintedBar() {
        let score = PracticeScore(title: "Pickup", subtitle: "", bpm: 90, steps: [], pickup: true)
        for count in [1, 8, 120, 140] {
            let selection = BarSelection(first: 1, last: count, count: count)
            for bar in 1...count {
                let center = (CGFloat(bar) - 0.5) / CGFloat(count)
                XCTAssertEqual(selection.bar(at: center), bar)
            }
            XCTAssertEqual(selection.bar(at: -0.2), 1)
            XCTAssertEqual(selection.bar(at: 1), count)
            XCTAssertEqual(selection.bar(at: 1.3), count)
        }
        XCTAssertEqual(score.barLabel(1), "Pickup")
        XCTAssertEqual(score.rangeLabel(1, 120), "Pickup–119")
    }

    func testNarrowHandleAndMiddleHitZonesRemainReachable() {
        let oneBar = BarSelection(first: 70, last: 70, count: 140)
        let size = CGSize(width: 280, height: 100)
        let x: CGFloat = 139
        XCTAssertEqual(oneBar.dragPart(at: CGPoint(x: x, y: 8), size: size), .start)
        XCTAssertEqual(oneBar.dragPart(at: CGPoint(x: x, y: 92), size: size), .end)
        XCTAssertEqual(oneBar.dragPart(at: CGPoint(x: x, y: 50), size: size), .selection)
        XCTAssertEqual(oneBar.dragPart(at: CGPoint(x: 250, y: 50), size: size), .newSelection)
        XCTAssertEqual(oneBar.dragged(.start, from: x, to: x - 2, width: size.width),
                       BarSelection(first: 69, last: 70, count: 140))
        XCTAssertEqual(oneBar.dragged(.end, from: x, to: x + 2, width: size.width),
                       BarSelection(first: 70, last: 71, count: 140))
    }

    func testRangeDragAndTapKeepPhraseLengthAtBothEdges() {
        let range = BarSelection(first: 57, last: 60, count: 120)
        let atStart = BarSelection(first: 1, last: 4, count: 120)
        let atEnd = BarSelection(first: 117, last: 120, count: 120)
        XCTAssertEqual(range.dragged(.selection, from: 150, to: -200, width: 240), atStart)
        XCTAssertEqual(range.dragged(.selection, from: 150, to: 500, width: 240), atEnd)
        XCTAssertEqual(range.placed(at: 1), atStart)
        XCTAssertEqual(range.placed(at: 120), atEnd)
        XCTAssertEqual(range.dragged(.start, from: 100, to: 270, width: 240),
                       BarSelection(first: 60, last: 60, count: 120))
        XCTAssertEqual(range.dragged(.end, from: 180, to: 20, width: 240),
                       BarSelection(first: 57, last: 57, count: 120))
    }

    func testSelectingAfterWholeSongAndSweepingBackwards() {
        let wholeSong = BarSelection(first: 1, last: 8, count: 8)
        XCTAssertEqual(wholeSong.dragPart(at: CGPoint(x: 100, y: 50), size: CGSize(width: 240, height: 100)), .newSelection)
        XCTAssertEqual(wholeSong.placed(at: 5), BarSelection(first: 5, last: 5, count: 8))
        XCTAssertEqual(wholeSong.dragged(.newSelection, from: 195, to: 45, width: 240),
                       BarSelection(first: 2, last: 7, count: 8))
    }

    func testFineAdjustmentsNeverInvertAnInclusiveRange() {
        var range = BarSelection(first: -1, last: 4, count: 0)
        XCTAssertEqual(range, BarSelection(first: 1, last: 1, count: 1))
        range = BarSelection(first: 5, last: 8, count: 8)
        range.setFirst(8)
        range.setLast(7)
        XCTAssertEqual(range, BarSelection(first: 8, last: 8, count: 8))
        range.setFirst(7)
        range.setLast(99)
        XCTAssertEqual(range, BarSelection(first: 7, last: 8, count: 8))
    }
}
