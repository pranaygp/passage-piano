import XCTest
@testable import Passage

@MainActor
final class ScoreFollowingTests: XCTestCase {
    private var time = 0.0

    private func passage(_ notes: [[Int]], lenient: Bool, repeats: Bool = false) -> PracticeSession {
        time = 0
        let steps = notes.enumerated().map { position, pitches in
            ScoreStep(beat: Double(position), notes: pitches.map {
                ScoreNote(pitch: $0, hand: .right, duration: 0.5)
            }, bar: position / 4 + 1)
        }
        let score = PracticeScore(title: "Score following", subtitle: "", bpm: 60, steps: steps)
        return PracticeSession(score: score, settings: .init(lastBar: 4, repeats: repeats, allowIncorrectNotes: lenient),
                               now: { [unowned self] in self.time })
    }

    private func play(_ pitches: [Int], in session: PracticeSession, at onset: Double) {
        time = onset
        for pitch in pitches { session.key(pitch, down: true, fromTouch: false) }
        time += 0.06
        for pitch in pitches { session.key(pitch, down: false, fromTouch: false) }
    }

    func testSingleOmissionIsOneMissAndKeepsRealTempoInBothWaitModes() {
        for lenient in [false, true] {
            let session = passage([[60], [62], [64], [65], [67]], lenient: lenient)
            for (beat, pitch) in [(0, 60), (2, 64), (3, 65), (4, 67)] {
                play([pitch], in: session, at: Double(beat))
            }
            XCTAssertEqual(session.transport, .finished)
            XCTAssertEqual(session.learnScore.correct, 4)
            XCTAssertEqual(session.learnScore.mistakes, 1)
            XCTAssertEqual(session.lastPaceReport?.accuracy, 80)
            XCTAssertEqual(session.lastPaceReport?.speedRatio ?? -1, 1, accuracy: 0.001)
        }
    }

    func testInsertedPitchDoesNotShiftEveryFollowingNote() {
        for lenient in [false, true] {
            let session = passage([[60], [62], [64], [65], [67]], lenient: lenient)
            for (time, pitch) in [(0.0, 60), (0.5, 61), (1, 62), (2, 64), (3, 65), (4, 67)] {
                play([pitch], in: session, at: time)
            }
            XCTAssertEqual(session.learnScore.correct, 5)
            XCTAssertEqual(session.learnScore.mistakes, 1)
            XCTAssertEqual(session.lastPaceReport?.accuracy, 83)
            XCTAssertEqual(session.lastPaceReport?.averageBPM ?? -1, 60, accuracy: 0.001)
        }
    }

    func testOneSubstitutionDoesNotBecomeAnExtraAndAMiss() {
        for lenient in [false, true] {
            let session = passage([[60], [62], [64], [65], [67]], lenient: lenient)
            for (beat, pitch) in [60, 63, 64, 65, 67].enumerated() {
                play([pitch], in: session, at: Double(beat))
            }
            XCTAssertEqual(session.lastPaceReport?.accuracy, 80)
            XCTAssertEqual(session.learnScore.correct, 4)
            XCTAssertEqual(session.learnScore.mistakes, 1)
        }
    }

    func testStrictWaitHoldsForAnIsolatedWrongKeyEvenWhenItOccursLater() {
        let session = passage([[60], [62], [64], [65]], lenient: false)
        play([64], in: session, at: 0)
        XCTAssertEqual(session.index, 0)
        play([60], in: session, at: 1)
        XCTAssertEqual(session.index, 1)
        for (i, pitch) in [62, 64, 65].enumerated() { play([pitch], in: session, at: Double(i + 2)) }
        XCTAssertEqual(session.lastPaceReport?.accuracy, 80)
        XCTAssertEqual(session.learnScore.mistakes, 1)
    }

    func testLaterOccurrenceOfTheExpectedPitchDoesNotPullThePlayerBack() {
        let session = passage([[60], [62], [64], [62], [65], [67]], lenient: false)
        for (beat, pitch) in [(0, 60), (2, 64), (3, 62), (4, 65), (5, 67)] {
            play([pitch], in: session, at: Double(beat))
        }
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.learnScore.correct, 5)
        XCTAssertEqual(session.learnScore.mistakes, 1)
        XCTAssertEqual(session.lastPaceReport?.speedRatio ?? 0, 1, accuracy: 0.001)
    }

    func testMistakenLaterPitchThenRetryInRepeatedMotifKeepsTheOriginalPlace() {
        let session = passage([[60], [62], [64], [62], [65], [67]], lenient: false)
        for (time, pitch) in [(0.0, 60), (0.6, 64), (1, 62), (2, 64), (3, 62), (4, 65), (5, 67)] {
            play([pitch], in: session, at: time)
        }
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.learnScore.correct, 6)
        XCTAssertEqual(session.learnScore.mistakes, 1)
        XCTAssertEqual(session.lastPaceReport?.speedRatio ?? 0, 1, accuracy: 0.001)
    }

    func testReleasedPartialChordIsCreditedOnceWhenPlayerContinuesWithLaterChords() {
        for lenient in [false, true] {
            let session = passage([[60, 64], [62, 65], [64, 67], [69]], lenient: lenient)
            for (i, notes) in [[60], [62, 65], [64, 67], [69]].enumerated() {
                play(notes, in: session, at: Double(i))
            }
            XCTAssertEqual(session.transport, .finished)
            XCTAssertEqual(session.learnScore.correct, 6)
            XCTAssertEqual(session.learnScore.mistakes, 1)
            XCTAssertEqual(session.lastPaceReport?.accuracy, 86)
        }
    }

    func testAnOmittedWaltzChordCostsThreeNotesWithoutLosingTheFollowingBass() {
        let chord = [56, 61, 65]
        let left = [[49], chord, chord, [53], chord, chord, [49], chord, chord, [53], chord, chord]
        for lenient in [false, true] {
            let session = passage(left, lenient: lenient)
            for (beat, notes) in left.enumerated() where beat != 2 {
                play(notes, in: session, at: Double(beat))
            }
            XCTAssertEqual(session.transport, .finished)
            XCTAssertEqual(session.learnScore.correct, 25)
            XCTAssertEqual(session.learnScore.mistakes, 3)
        }
    }

    func testRepeatedEndingCanConfirmAnOmittedNoteAtTheLearnedRhythm() {
        let part = [72, 73, 75, 77, 78, 82, 80, 78, 77, 77, 75, 75]
        for lenient in [false, true] {
            let session = passage(part.map { [$0] }, lenient: lenient)
            for (beat, pitch) in part.enumerated() where beat != 8 {
                play([pitch], in: session, at: Double(beat))
            }
            XCTAssertEqual(session.transport, .finished)
            XCTAssertEqual(session.learnScore.correct, 11)
            XCTAssertEqual(session.learnScore.mistakes, 1)
        }
    }

    func testTheFirstKeysOfALargerChordDoNotReturnStrictWaitToAnEarlierChord() {
        let part = [[44], [54, 56, 60], [54, 56, 60], [54, 56, 60], [54, 56, 60],
                    [54, 56, 60], [49], [56, 61], [56, 61], [44], [56, 61, 65], [56, 61, 65]]
        let session = passage(part, lenient: false)
        for (beat, pitches) in part.enumerated() where beat != 8 {
            play(pitches, in: session, at: Double(beat))
        }
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.learnScore.correct, 26)
        XCTAssertEqual(session.learnScore.mistakes, 2)
    }

    func testAmbiguousRepeatedWrongNoteDoesNotJumpStrictWaitAndRestartClearsEvidence() {
        let session = passage([[60], [62], [62], [65]], lenient: false)
        play([62], in: session, at: 0)
        play([62], in: session, at: 1)
        XCTAssertEqual(session.index, 0)
        session.restart()
        play([65], in: session, at: 2)
        XCTAssertEqual(session.index, 0)
        XCTAssertEqual(session.learnScore.mistakes, 1)
    }

    func testFollowingUsesOnlyTheSelectedHandInsideThePhraseOnEachLoop() {
        let session = passage([[60], [62], [64], [65], [67], [69]], lenient: false, repeats: true)
        let steps = session.score.steps.map { step in
            let bass = ScoreNote(pitch: 48, hand: .left, duration: 0.5)
            return ScoreStep(beat: step.beat, notes: step.notes + [bass], bar: step.bar)
        }
        let score = PracticeScore(title: "Duet", subtitle: "", bpm: 60, steps: steps)
        var settings = session.settings
        settings.hands = .right
        settings.lastBar = 1
        session.load(score, settings: settings)
        play([60], in: session, at: 0)
        play([64], in: session, at: 2)
        play([65], in: session, at: 3)
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.index, 0)
        XCTAssertEqual(session.lastPaceReport?.accuracy, 75)
        play([67], in: session, at: 4)
        play([69], in: session, at: 5)
        XCTAssertEqual(session.index, 0)
        XCTAssertEqual(session.passes, 1)
    }
}
