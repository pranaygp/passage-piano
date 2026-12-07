import XCTest
@testable import Passage

@MainActor
final class PlayerPaceTests: XCTestCase {
    private func melody(_ beats: [Double], end: Double? = nil) -> PracticeScore {
        PracticeScore(title: "Pace exercise", subtitle: "", bpm: 60, steps: beats.enumerated().map { i, beat in
            ScoreStep(beat: beat, notes: [ScoreNote(pitch: 60 + i, hand: .right, duration: 0.4)], bar: 1 + Int(beat / 4))
        }, endBeat: end ?? beats.last! + 1)
    }

    func testWeightedPaceInCompoundMeterAcrossTempoChangeAndUnevenNotes() throws {
        let score = PracticeScore(title: "Waltz", subtitle: "", bpm: 120, steps: [],
                                  meters: [ScoreMeter(beat: 0, bar: 1, numerator: 6, denominator: 8),
                                           ScoreMeter(beat: 3, bar: 2, numerator: 3, denominator: 4)],
                                  tempos: [ScoreTempo(beat: 3, bpm: 60)])
        for rate in [0.5, 1.2] {
            var pace = PlayerPace()
            for beat in [0, 0.5, 1.5, 2.25, 3.0, 4.5, 6] {
                pace.observe(beat: beat, at: 10 + score.tempoMap.seconds(atBeat: beat) / rate,
                             score: score, tempo: score.tempoMap)
            }
            let report = pace.report(correct: 7, scored: 7)
            XCTAssertEqual(try XCTUnwrap(report.speedRatio), rate, accuracy: 0.000001)
            // Two dotted-quarter pulses in 6/8, then three quarter-note pulses in 3/4.
            XCTAssertEqual(try XCTUnwrap(report.averageBPM), 60 * 5 / (4.5 / rate), accuracy: 0.000001)
            XCTAssertEqual(try XCTUnwrap(report.steadyFraction), 1)
            XCTAssertEqual(try XCTUnwrap(report.endingChangeRatio), 0, accuracy: 0.000001)
            XCTAssertEqual(pace.guideRate, rate, accuracy: 0.000001)
        }
    }

    func testSteadyDriftAndThinkingPause() throws {
        let score = melody(Array(0...12).map(Double.init))
        let map = score.tempoMap
        for speeds in [[0.6, 0.7, 0.8, 0.9, 1, 1.1, 1.2], [1.2, 1.1, 1, 0.9, 0.8, 0.7, 0.6]] {
            var pace = PlayerPace()
            var time = 8.0
            pace.observe(beat: 0, at: time, score: score, tempo: map)
            for (i, speed) in speeds.enumerated() {
                time += 1 / speed
                pace.observe(beat: Double(i + 1), at: time, score: score, tempo: map)
            }
            let report = pace.report(correct: 1, scored: 1)
            XCTAssertEqual(try XCTUnwrap(report.speedRatio), 7 / (time - 8), accuracy: 0.0001)
            XCTAssertEqual(try XCTUnwrap(report.endingChangeRatio) > 0, speeds[0] < speeds[6])
            XCTAssertLessThan(try XCTUnwrap(report.steadyFraction), 0.65)
            XCTAssertLessThan(abs(pace.guideRate - speeds[6]), 0.22)
        }
        var pace = PlayerPace()
        for (i, time) in [0.0, 1.01, 2, 3.02, 24, 25.01, 26].enumerated() {
            pace.observe(beat: Double(i), at: time, score: score, tempo: map)
        }
        let report = pace.report(correct: 1, scored: 1)
        XCTAssertEqual(report.skippedPauses, 1)
        XCTAssertEqual(report.intervalCount, 5)
        XCTAssertEqual(Set(report.points.map(\.segment)).count, 2)
        XCTAssertEqual(try XCTUnwrap(report.speedRatio), 1, accuracy: 0.012)
        XCTAssertEqual(pace.guideRate, 1, accuracy: 0.02)
    }

    func testWaitUsesSourceOnsetsAndActuallyTimesOtherHandUsingLearnedRate() throws {
        let right = melody([0, 1, 2, 4]).steps
        let marker = ScoreStep(beat: 2.5, notes: [ScoreNote(pitch: 44, hand: .left, duration: 0.3)], bar: 1)
        let score = PracticeScore(title: "Rhythm", subtitle: "", bpm: 60,
                                  steps: (right + [marker]).sorted { $0.beat < $1.beat }, endBeat: 4.5)
        var clock = 10.0
        let session = PracticeSession(score: score, settings: PracticeSettings(hands: .right, speed: 1.25, playsOtherHand: true), now: { clock })
        var played: [Int] = []
        session.onPlaybackKey = { pitch, down in if down { played.append(pitch) } }
        for i in 0...2 {
            // Deliberately different delivery latencies for three equally spaced physical key-downs.
            let down = 10 + Double(i) * 2
            clock = down + [0.20, 0.01, 0.10][i]
            session.key(60 + i, down: true, fromTouch: false, performedAt: down)
            session.key(60 + i, down: false, fromTouch: false, performedAt: down + 0.005)
        }
        XCTAssertEqual(try XCTUnwrap(session.livePaceRatio), 0.5, accuracy: 0.000001)
        clock = 14.6; session.refreshClock()
        XCTAssertFalse(played.contains(44))
        clock = 15.11; session.refreshClock()
        XCTAssertEqual(played, [44])
        clock = 18.1; session.key(63, down: true, fromTouch: false, performedAt: 18)
        clock += 1.1; session.refreshClock()
        XCTAssertEqual(try XCTUnwrap(session.lastPaceReport?.speedRatio), 0.5, accuracy: 0.000001)
    }

    func testRolledChordAndWrongKeyDoNotCreateSpeedSamples() throws {
        let chord = [ScoreNote(pitch: 60, hand: .right, duration: 0.5), ScoreNote(pitch: 64, hand: .right, duration: 0.5)]
        let score = PracticeScore(title: "Chords", subtitle: "", bpm: 60, steps: (0...2).map {
            ScoreStep(beat: Double($0), notes: chord, bar: 1)
        }, endBeat: 3)
        var time = 0.0
        let session = PracticeSession(score: score, now: { time })
        for i in 0...2 {
            time = Double(i) * 2
            session.key(72, down: true, fromTouch: false); session.key(72, down: false, fromTouch: false)
            time += 0.1
            session.key(60, down: true, fromTouch: false)
            time += [0.18, 0.03, 0.14][i]
            session.key(64, down: true, fromTouch: false)
            session.key(64, down: false, fromTouch: false); session.key(60, down: false, fromTouch: false)
        }
        let report = try XCTUnwrap(session.lastPaceReport)
        XCTAssertEqual(report.intervalCount, 2)
        XCTAssertEqual(try XCTUnwrap(report.speedRatio), 0.5, accuracy: 0.000001)
        XCTAssertEqual(report.correctNotes, 6)
        XCTAssertEqual(report.scoredNotes, 9)
    }

    func testLenientMeasuresAttemptsAndResetPreservesPriorLoopResultWithoutCombiningPasses() throws {
        var time = 0.0
        let settings = PracticeSettings(repeats: true, allowIncorrectNotes: true)
        let session = PracticeSession(score: melody([0, 1, 2]), settings: settings, now: { time })
        for pass in 0...1 {
            let rate = pass == 0 ? 0.5 : 1.2
            for i in 0...2 {
                time = 30 * Double(pass) + Double(i) / rate
                let pitch = pass == 0 ? 75 : 60 + i
                session.key(pitch, down: true, fromTouch: true)
                time += 0.02
                session.key(pitch, down: false, fromTouch: true)
                if pass == 1 && i == 0 { XCTAssertEqual(session.lastPaceReport?.accuracy, 0) }
            }
            let result = try XCTUnwrap(session.lastPaceReport)
            XCTAssertEqual(result.accuracy, pass == 0 ? 0 : 100)
            XCTAssertEqual(result.scoredNotes, 3)
            XCTAssertEqual(result.targetNotes, 3)
            XCTAssertEqual(result.extraNotes, pass == 0 ? 3 : 0)
            XCTAssertEqual(result.intervalCount, 2)
            XCTAssertEqual(try XCTUnwrap(result.speedRatio), rate, accuracy: 0.000001)
        }
        session.restart()
        XCTAssertNil(session.lastPaceReport)
    }

    func testPauseAndRelaunchKeepMeasuredIntervalsWithoutTimingTheBreak() throws {
        let score = melody([0, 1, 2, 3, 4, 5])
        var time = 0.0
        let session = PracticeSession(score: score, now: { time })
        for i in 0...2 {
            time = Double(i)
            session.key(60 + i, down: true, fromTouch: true)
            session.key(60 + i, down: false, fromTouch: true)
        }
        session.pause()
        let mark = try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(session.bookmark))
        let restored = PracticeSession(now: { time })
        restored.load(score, settings: mark.settings, index: mark.index, learnScore: mark.learnScore,
                      paceState: mark.paceState)
        for i in 3...5 {
            time = 1000 + Double(i)
            restored.key(60 + i, down: true, fromTouch: true)
            restored.key(60 + i, down: false, fromTouch: true)
        }
        let report = try XCTUnwrap(restored.lastPaceReport)
        XCTAssertEqual(report.intervalCount, 4)
        XCTAssertEqual(try XCTUnwrap(report.speedRatio), 1, accuracy: 0.000001)
        XCTAssertEqual(Set(report.points.map(\.segment)).count, 2)
        XCTAssertEqual(report.accuracy, 100)
        let done = restored.bookmark
        restored.load(score, settings: done.settings, index: done.index, paceState: done.paceState)
        XCTAssertEqual(restored.lastPaceReport, report)
    }

    func testTimedPitchWindowsAllowNearbyDifferentPitchesWithoutMovingTheClock() {
        func step(_ beat: Double, _ pitch: Int) -> ScoreStep {
            ScoreStep(beat: beat, notes: [ScoreNote(pitch: pitch, hand: .right, duration: 0.06)], bar: 1)
        }
        let score = PracticeScore(title: "Crossing windows", subtitle: "", bpm: 60,
                                  steps: [step(0, 60), step(0.14, 62), step(0.31, 64), step(0.45, 62), step(0.7, 65)],
                                  endBeat: 1)
        var time = 0.0
        let session = PracticeSession(score: score, settings: PracticeSettings(mode: .inTime, speed: 1), now: { time })
        func play(_ pitch: Int, performedAt onset: Double, deliveredAt arrival: Double? = nil) {
            time = arrival ?? onset
            session.key(pitch, down: true, fromTouch: false, performedAt: onset)
            session.key(pitch, down: false, fromTouch: false, performedAt: onset + 0.002)
        }
        play(60, performedAt: 0)
        play(62, performedAt: 0.05)
        XCTAssertEqual(session.tempoScore.correct, 2, "An early D can match while C is still on the strike line.")
        XCTAssertEqual(session.index, 0, "The player never drives the timed roll.")
        play(62, performedAt: 0.16)
        XCTAssertEqual(session.tempoScore.extras, 1, "A reattack near the first D can't claim the second D.")
        play(62, performedAt: 0.40)
        time = 0.62
        session.refreshClock()
        play(64, performedAt: 0.49, deliveredAt: 0.63)
        XCTAssertEqual(session.tempoScore.correct, 4, "A late MIDI packet is matched to its original performance time.")
        play(65, performedAt: 0.71)
        time = 1; session.refreshClock()
        XCTAssertEqual(session.hits, 5)
        XCTAssertEqual(session.lastTempoScore?.correct, 5)
        XCTAssertEqual(session.lastTempoScore?.extras, 1)
        XCTAssertEqual(session.lastPaceReport?.scoredNotes, 6)
    }

    func testEarlyCreditForFutureStepSurvivesPauseAndRelaunch() throws {
        let score = melody([0, 0.16, 1])
        var time = 0.0
        let settings = PracticeSettings(mode: .inTime, speed: 1)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        session.key(60, down: true, fromTouch: false)
        time = 0.04
        session.key(61, down: true, fromTouch: false)
        session.pause()
        let mark = try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(session.bookmark))
        let restored = PracticeSession(now: { time })
        restored.load(score, settings: settings, index: mark.index, tempoScore: mark.tempoScore, paceState: mark.paceState)
        time = 7
        restored.key(60, down: true, fromTouch: false)
        time += 0.16
        restored.key(61, down: true, fromTouch: false)
        XCTAssertEqual(restored.tempoScore.correct, 2)
        XCTAssertEqual(restored.tempoScore.extras, 2)
        XCTAssertEqual(restored.matched, [61])
        restored.pause()
    }

    func testMissingTimedAttacksAndListenProvideNoFictitiousPerformance() throws {
        let score = melody([0, 1, 2, 3, 4], end: 5)
        var time = 0.0
        let session = PracticeSession(score: score, settings: PracticeSettings(mode: .inTime, speed: 1), now: { time })
        for i in [0, 1, 3, 4] {
            time = Double(i)
            session.key(60 + i, down: true, fromTouch: true)
            session.key(60 + i, down: false, fromTouch: true)
        }
        time = 5; session.refreshClock()
        let report = try XCTUnwrap(session.lastPaceReport)
        XCTAssertEqual(report.intervalCount, 2)
        XCTAssertEqual(report.accuracy, 80)
        XCTAssertEqual(Set(report.points.map(\.segment)).count, 2)
        XCTAssertEqual(try XCTUnwrap(report.speedRatio), 1, accuracy: 0.000001)
        session.restart()
        time += 8; session.refreshClock()
        XCTAssertNil(session.lastPaceReport?.speedRatio)
        XCTAssertEqual(session.lastPaceReport?.intervalCount, 0)
        session.configure(PracticeSettings(mode: .listen, speed: 1))
        session.start(); time += 8; session.refreshClock()
        XCTAssertNil(session.lastPaceReport)
        XCTAssertNil(session.livePaceRatio)
    }
}
