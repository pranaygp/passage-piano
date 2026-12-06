import XCTest
@testable import Passage

@MainActor
final class PreciseRangeTests: XCTestCase {
    private var score: PracticeScore {
        func note(_ pitch: Int, _ hand: Hand = .right, duration: Double = 0.25) -> ScoreNote {
            ScoreNote(pitch: pitch, hand: hand, duration: duration, velocity: 82)
        }
        return PracticeScore(title: "Pickup into the next phrase", subtitle: "", bpm: 60, steps: [
            ScoreStep(beat: 0.5, notes: [note(48, .left)], bar: 1),
            ScoreStep(beat: 1.5, notes: [note(57)], bar: 2),
            ScoreStep(beat: 1.75, notes: [note(50, .left), note(60), note(64)], bar: 2),
            ScoreStep(beat: 2.5, notes: [note(65, duration: 3)], bar: 2),
            ScoreStep(beat: 3.25, notes: [note(67)], bar: 2), // An early pickup for the next phrase.
            ScoreStep(beat: 5.5, notes: [note(69)], bar: 3)
        ], meters: [ScoreMeter(beat: 0, bar: 1, numerator: 3, denominator: 8),
                    ScoreMeter(beat: 1.5, bar: 2, numerator: 4, denominator: 4)],
           endBeat: 7, tempos: [ScoreTempo(beat: 2.5, bpm: 120)], pickup: true,
           pedals: [ScorePedal(beat: 1.5, down: true), ScorePedal(beat: 3.25, down: false)])
    }

    func testEveryModeIncludesTheOpeningChordAndExcludesThePickupAttackAtTheCut() throws {
        for mode in PracticeMode.allCases {
            let settings = PracticeSettings(mode: mode, hands: .right, firstBar: 2, lastBar: 2,
                                            speed: 1, startBeat: 1.75, endBeat: 3.25)
            let session = PracticeSession(score: score, settings: settings)
            XCTAssertEqual(session.steps.map(\.beat), [1.75, 2.5])
            XCTAssertEqual(session.steps.first?.notes.map(\.pitch), [60, 64])
            XCTAssertEqual(session.steps.last?.notes.first?.duration, 0.75)
            XCTAssertEqual(session.steps.last?.notes.first?.velocity, 82)
            XCTAssertEqual(session.rangeStart, 1.75)
            XCTAssertEqual(session.rangeEnd, 3.25)
            let saved = try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(session.bookmark))
            XCTAssertEqual(saved.settings, settings)
            if mode == .inTime { XCTAssertEqual(session.tempoScore.total, 3) }
        }
    }

    func testMovingTheCutWithinOneMeasureRebuildsThePhraseAndClearingItRestoresRests() {
        var settings = PracticeSettings(firstBar: 2, lastBar: 2, startBeat: 1.75, endBeat: 3.25)
        let session = PracticeSession(score: score, settings: settings)
        settings.startBeat = 2.5
        session.configure(settings)
        XCTAssertEqual(session.steps.map(\.beat), [2.5])
        settings.startBeat = nil
        settings.endBeat = nil
        session.configure(settings)
        XCTAssertEqual(session.rangeStart, 1.5)
        XCTAssertEqual(session.rangeEnd, 5.5)
        XCTAssertEqual(session.steps.map(\.beat), [1.5, 1.75, 2.5, 3.25])
        settings.firstBar = 1; settings.lastBar = 1
        session.configure(settings)
        XCTAssertEqual(session.rangeStart, 0)
        XCTAssertEqual(session.rangeEnd, 1.5)
        XCTAssertEqual(session.steps.first?.beat, 0.5)
    }

    func testInvalidOrInheritedCutsFallBackToTheSelectedBarEdges() throws {
        let oldJSON = #"{"mode":"Learn","hands":"Both","firstBar":3,"lastBar":3,"repeats":false,"speed":0.5}"#
        var settings = try JSONDecoder().decode(PracticeSettings.self, from: Data(oldJSON.utf8))
        XCTAssertNil(settings.startBeat)
        XCTAssertNil(settings.endBeat)
        let session = PracticeSession(score: score, settings: settings)
        XCTAssertEqual(session.rangeEnd, 7, "The final written measure is partial.")
        for (start, end) in [(Double.nan, Double.infinity), (6, 5.75), (6, 6), (1.75, 3.25), (5.5, 7)] {
            settings.startBeat = start; settings.endBeat = end
            session.configure(settings)
            XCTAssertNil(session.settings.startBeat)
            XCTAssertNil(session.settings.endBeat)
            XCTAssertEqual(session.rangeStart, 5.5)
            XCTAssertEqual(session.rangeEnd, 7)
        }
    }

    func testListenRepeatsAtTheExclusiveCutAndReleasesTheHeldNoteAndPedal() {
        var time = 0.0
        let settings = PracticeSettings(mode: .listen, hands: .right, firstBar: 2, lastBar: 2,
                                       repeats: true, speed: 1, startBeat: 1.75, endBeat: 3.25)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        var attacks: [Int] = [], releases: [Int] = [], pedal: [Bool] = []
        session.onPlaybackKey = { pitch, down in if down { attacks.append(pitch) } else { releases.append(pitch) } }
        session.onPlaybackPedal = { pedal.append($0) }
        session.start()
        XCTAssertEqual(attacks, [60, 64])
        XCTAssertEqual(pedal, [true])
        time = 0.75; session.refreshClock() // Beat 2.5 changes tempo to quarter = 120.
        XCTAssertEqual(attacks, [60, 64, 65])
        time = 1.124; session.refreshClock()
        XCTAssertEqual(session.passes, 0)
        time = 1.125; session.refreshClock()
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.beat, 1.75, accuracy: 0.00001)
        XCTAssertEqual(attacks, [60, 64, 65, 60, 64])
        XCTAssertTrue(releases.contains(65))
        XCTAssertEqual(pedal, [true, false, true])
    }

    func testTimedLoopGradesOnlyIncludedAttacksAndKeepsWrittenPulseAfterOffbeatWrap() {
        var time = 0.0
        let settings = PracticeSettings(mode: .inTime, hands: .right, firstBar: 2, lastBar: 2,
                                       repeats: true, speed: 1, startBeat: 1.75, endBeat: 3.25)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        var pulses: [Double] = []
        session.onPulse = { _ in pulses.append(time) }
        session.start()
        XCTAssertEqual(session.countIn, 2)
        time = 2; session.refreshClock()
        for pitch in [60, 64] { session.key(pitch, down: true, fromTouch: true) }
        time = 2.75; session.key(65, down: true, fromTouch: true)
        time = 3.124; session.refreshClock()
        XCTAssertEqual(session.passes, 0)
        pulses.removeAll()
        time = 3.125; session.refreshClock()
        XCTAssertEqual(session.lastTempoScore?.correct, 3)
        XCTAssertEqual(session.lastTempoScore?.total, 3)
        XCTAssertTrue(pulses.isEmpty, "An offbeat loop start should not create a new metrical click.")
        time = 3.875; session.refreshClock()
        XCTAssertEqual(pulses, [3.875])
    }
}
