import XCTest
@testable import Passage

@MainActor
final class TerminalCorrectionTests: XCTestCase {
    private var time = 0.0

    private func session(_ notes: [[Int]], repeats: Bool = false, guide: Bool = false) -> PracticeSession {
        time = 0
        var steps = notes.enumerated().map { position, chord in
            ScoreStep(beat: Double(position), notes: chord.map {
                ScoreNote(pitch: $0, hand: .right, duration: 0.5)
            }, bar: position / 4 + 1)
        }
        if guide {
            let last = steps.last!
            steps.append(ScoreStep(beat: last.beat + 0.5,
                                   notes: [ScoreNote(pitch: 45, hand: .left, duration: 1)], bar: last.bar))
        }
        let score = PracticeScore(title: "Last attack", subtitle: "", bpm: 60, steps: steps)
        let settings = PracticeSettings(hands: .right, lastBar: 4, repeats: repeats,
                                        allowIncorrectNotes: true, playsOtherHand: guide)
        return PracticeSession(score: score, settings: settings, now: { [unowned self] in self.time })
    }

    private func play(_ pitches: [Int], in session: PracticeSession, at onset: Double) {
        time = onset
        for pitch in pitches { session.key(pitch, down: true, fromTouch: false) }
        time += 0.06
        for pitch in pitches { session.key(pitch, down: false, fromTouch: false) }
    }

    func testCorrectLastNoteReclassifiesAnExtraAndUpdatesImmediateReportAndBookmark() {
        let session = session([[60], [62], [64], [65], [67]])
        for (i, pitch) in [60, 62, 64, 65].enumerated() { play([pitch], in: session, at: Double(i)) }
        play([66], in: session, at: 3.5)
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.lastPaceReport?.accuracy, 80)
        var checkpoint: Bookmark?
        session.didChange = { [weak session] in checkpoint = session?.bookmark }
        play([67], in: session, at: 4)
        XCTAssertEqual(session.learnScore.correct, 5)
        XCTAssertEqual(session.learnScore.mistakes, 1)
        XCTAssertEqual(session.learnScore.missed, 0)
        XCTAssertEqual(session.learnScore.extras, 1)
        XCTAssertEqual(session.hits, 5)
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.lastPaceReport?.accuracy, 83)
        XCTAssertEqual(session.lastPaceReport?.averageBPM ?? 0, 60, accuracy: 0.001)
        XCTAssertEqual(checkpoint?.paceState?.previous, session.lastPaceReport)
        play([67], in: session, at: 4.2)
        XCTAssertEqual(session.hits, 5)
    }

    func testDownstrokeThatClosesTheWrongAttackIsStillCollectedUsingMIDISourceTime() {
        let session = session([[60], [62]])
        play([60], in: session, at: 0)
        time = 5 // The run loop receives both events late, in the same delivery.
        session.key(61, down: true, fromTouch: false, performedAt: 0.7)
        session.key(62, down: true, fromTouch: false, performedAt: 1)
        session.key(62, down: false, fromTouch: false, performedAt: 1.1)
        XCTAssertEqual(session.lastPaceReport?.accuracy, 67)
    }

    func testExactChordRequiredWithinOneAttack() {
        for candidate in [[67], [67, 71, 72], [67, 71]] {
            let session = session([[60], [67, 71]])
            play([60], in: session, at: 0)
            play([66], in: session, at: 0.7)
            play(candidate, in: session, at: 1.0)
            play([71], in: session, at: 1.2)
            XCTAssertEqual(session.learnScore.correct, candidate == [67, 71] ? 3 : 1)
            XCTAssertEqual(session.passes, 1)
        }
    }

    func testCorrectAndPartiallyCorrectFinalChordsKeepTheirImmediateCredit() {
        for finalAttack in [[67, 71], [67]] {
            let session = session([[60], [67, 71]])
            play([60], in: session, at: 0)
            play(finalAttack, in: session, at: 1)
            let result = session.lastPaceReport
            XCTAssertEqual(result?.correctNotes, 1 + finalAttack.count)
            play([67, 71], in: session, at: 1.3)
            XCTAssertEqual(session.lastPaceReport, result)
        }
    }

    func testHeldPitchNeedsAReattackForRepeatedFinalNote() {
        let session = session([[60], [60]])
        session.key(60, down: true, fromTouch: false, performedAt: 0)
        session.key(61, down: true, fromTouch: false, performedAt: 0.7)
        session.key(61, down: false, fromTouch: false, performedAt: 0.8)
        session.key(60, down: true, fromTouch: false, performedAt: 1.0)
        XCTAssertEqual(session.learnScore.correct, 1)
        session.key(60, down: false, fromTouch: false, performedAt: 1.05)
        play([60], in: session, at: 1.1)
        XCTAssertEqual(session.lastPaceReport?.accuracy, 67)
    }

    func testSeveralEarlierWrongNotesKeepTheirOwnMeasuredIntervalsAndScores() {
        let session = session([[60], [62], [64], [65]])
        for (i, pitch) in [60, 61, 63].enumerated() { play([pitch], in: session, at: Double(i)) }
        play([66], in: session, at: 2.75)
        play([65], in: session, at: 3)
        XCTAssertEqual(session.learnScore.correct, 2)
        XCTAssertEqual(session.learnScore.mistakes, 3)
        XCTAssertEqual(session.lastPaceReport?.intervalCount, 3)
        XCTAssertEqual(session.lastPaceReport?.averageBPM ?? 0, 60, accuracy: 0.001)
    }

    func testSlowCorrectionIsBoundedAndLateOrLaterUnrelatedPlayingCannotRegrade() {
        for (correction, accepted) in [(7.0, true), (8.5, false)] {
            let session = session([[60], [62], [64], [65]])
            for (i, pitch) in [60, 62, 64].enumerated() { play([pitch], in: session, at: Double(i) * 2.5) }
            play([66], in: session, at: 6)
            play([65], in: session, at: correction)
            XCTAssertEqual(session.learnScore.correct, accepted ? 4 : 3)
        }
        let session = session([[60], [62]])
        play([60], in: session, at: 0)
        play([61], in: session, at: 0.5)
        play([63], in: session, at: 0.7)
        play([62], in: session, at: 1.0)
        XCTAssertEqual(session.learnScore.correct, 1)
    }

    func testRepeatsPauseRestartAndDisconnectSeparateAttempts() {
        let looping = session([[60], [62]], repeats: true)
        play([60], in: looping, at: 0)
        play([61], in: looping, at: 0.7)
        play([62], in: looping, at: 1)
        XCTAssertEqual(looping.index, 1)
        XCTAssertEqual(looping.lastPaceReport?.accuracy, 50)
        XCTAssertEqual(looping.learnScore.mistakes, 2)
        for action: (PracticeSession) -> Void in [{ $0.pause() }, { $0.clearKeys() }] {
            let session = session([[60], [62]])
            play([60], in: session, at: 0)
            play([61], in: session, at: 0.7)
            action(session)
            play([62], in: session, at: 1.0)
            XCTAssertEqual(session.learnScore.correct, 1)
        }
        let restarted = session([[60], [62]])
        play([60], in: restarted, at: 0)
        play([61], in: restarted, at: 0.7)
        restarted.restart()
        play([62], in: restarted, at: 1)
        XCTAssertEqual(restarted.passes, 0)
        XCTAssertEqual(restarted.learnScore.correct, 0)
    }

    func testCorrectionDuringCodaKeepsSingleBackingAttackAndSingleFinish() {
        let session = session([[60], [62]], guide: true)
        var sounded: [Int] = []
        session.onPlaybackKey = { if $1 { sounded.append($0) } }
        play([60], in: session, at: 0)
        play([61], in: session, at: 0.7)
        play([62], in: session, at: 1)
        XCTAssertEqual(session.transport, .playing)
        time = 1.45
        session.refreshClock()
        time = 4
        session.refreshClock()
        XCTAssertEqual(sounded, [45])
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.lastPaceReport?.accuracy, 67)
    }
}
