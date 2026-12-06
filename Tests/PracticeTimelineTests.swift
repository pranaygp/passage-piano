import XCTest
@testable import Passage

final class PracticeTimelineTests: XCTestCase {
    private func step(_ beat: Double, bar: Int = 1, hand: Hand = .right, pitches: [Int] = [60]) -> ScoreStep {
        ScoreStep(beat: beat, notes: pitches.map { ScoreNote(pitch: $0, hand: hand, duration: 0.25) }, bar: bar)
    }

    func testZoomKeepsTheFocalBeatFixedAndPanClampsAtSongEdges() {
        let score = PracticeScore(title: "", subtitle: "", bpm: 120, steps: [], endBeat: 40)
        let timeline = PracticeTimeline(score: score, barCount: 10)
        let original = TimelineViewport(lower: 0.15, span: 0.6)
        let focal = 0.25
        let zoom = original.zoomed(by: 3, around: focal, minimumSpan: timeline.minimumViewportSpan)
        XCTAssertEqual(zoom.span, 0.2, accuracy: 1e-12)
        XCTAssertEqual(timeline.beat(atFraction: original.global(at: focal)),
                       timeline.beat(atFraction: zoom.global(at: focal)), accuracy: 1e-10)
        XCTAssertEqual(zoom.local(at: original.global(at: focal)), focal, accuracy: 1e-12)
        XCTAssertEqual(zoom.panned(by: 0.5).lower, zoom.lower + 0.1, accuracy: 1e-12)
        XCTAssertEqual(zoom.panned(by: -100).lower, 0)
        XCTAssertEqual(zoom.panned(by: 100).upper, 1)
        XCTAssertEqual(zoom.zoomed(by: 0.001, around: focal, minimumSpan: timeline.minimumViewportSpan), TimelineViewport())
        XCTAssertEqual(zoom.zoomed(by: 1_000, around: focal, minimumSpan: timeline.minimumViewportSpan).span,
                       timeline.minimumViewportSpan)
    }

    func testPartialFinalBarAndMidMeasureSignatureChangeRoundTrip() {
        let score = PracticeScore(title: "", subtitle: "", bpm: 100, steps: [],
                                  meters: [.commonTime, ScoreMeter(beat: 6, bar: 3, numerator: 3, denominator: 4)],
                                  endBeat: 10)
        let timeline = PracticeTimeline(score: score, barCount: 4)
        // Bar two was shortened when the meter changed. The final bar has just one quarter note.
        for (fraction, beat) in [(0, 0), (0.25, 4), (0.375, 5), (0.5, 6), (0.625, 7.5),
                                 (0.75, 9), (0.875, 9.5), (1, 10)] {
            XCTAssertEqual(timeline.beat(atFraction: fraction), beat, accuracy: 1e-10)
            XCTAssertEqual(timeline.fraction(atBeat: beat), fraction, accuracy: 1e-10)
        }
        XCTAssertEqual(timeline.bars(for: 4..<6), 2...2)
        XCTAssertEqual(timeline.beats(for: 3...4), 6..<10)
    }

    func testNoteEdgesGroupChordsKeepAnAttackAndRespectHands() {
        let score = PracticeScore(title: "", subtitle: "", bpm: 120,
            steps: [step(0.5), step(1.5, pitches: [60, 64, 67]), step(1.5, hand: .left),
                    step(2), step(3, hand: .left), step(3.5)], endBeat: 4)
        let timeline = PracticeTimeline(score: score, barCount: 1)
        XCTAssertEqual(timeline.onsets, [0.5, 1.5, 2, 3, 3.5])
        XCTAssertEqual(PracticeTimeline(score: score, barCount: 1, hands: .left).onsets, [1.5, 3])
        XCTAssertEqual(timeline.onset(before: 1.5), 0.5)
        XCTAssertEqual(timeline.onset(after: 1.5), 2)
        XCTAssertEqual(timeline.onset(atOrAfter: 1.5), 1.5)
        XCTAssertNil(timeline.onset(after: 3.5))
        let one = timeline.adjusting(.end, of: 1.5..<4, to: 1.5)
        XCTAssertEqual(one, 1.5..<2)
        XCTAssertEqual(timeline.adjusting(.start, of: one, to: 3.99), one)
        XCTAssertEqual(timeline.nudging(.end, of: one, by: 1), 1.5..<3)
        XCTAssertEqual(timeline.nudging(.end, of: 3.5..<4, by: -1), 3.5..<4)
        XCTAssertEqual(timeline.nudging(.start, of: 0.5..<2, by: -1), 0..<2)
        XCTAssertEqual(timeline.moving(0.5..<2, toStartBeat: 3.9), 3..<4)
        XCTAssertEqual(timeline.moving(3..<4, toStartBeat: 0), 0..<2)
    }
}
