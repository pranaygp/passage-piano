import XCTest
@testable import Passage

final class PracticeSessionTests: XCTestCase {
    private var phrase: PracticeScore {
        func note(_ pitch: Int, _ hand: Hand) -> ScoreNote {
            ScoreNote(pitch: pitch, hand: hand, duration: 1)
        }
        return PracticeScore(title: "Two measures", subtitle: "", bpm: 90, steps: [
            ScoreStep(beat: 0, notes: [note(48, .left), note(60, .right)], bar: 1),
            ScoreStep(beat: 1, notes: [note(60, .right), note(64, .right)], bar: 1),
            ScoreStep(beat: 4, notes: [note(55, .left)], bar: 2),
            ScoreStep(beat: 5, notes: [note(67, .right)], bar: 2)
        ])
    }

    @MainActor
    func testAdvanceOnAnyNoteScoresFastSinglesAndOneSubstitution() {
        let notes = [60, 62, 64].enumerated().map { offset, pitch in
            ScoreStep(beat: Double(offset), notes: [ScoreNote(pitch: pitch, hand: .right, duration: 1)], bar: 1)
        }
        let score = PracticeScore(title: "Singles", subtitle: "", bpm: 190, steps: notes)
        var time = 0.0
        let session = PracticeSession(score: score, settings: PracticeSettings(allowIncorrectNotes: true), now: { time })
        func tap(_ pitch: Int) {
            session.key(pitch, down: true, fromTouch: true)
            session.key(pitch, down: false, fromTouch: true)
        }
        tap(60)
        XCTAssertEqual(session.index, 1)
        tap(63)
        XCTAssertEqual(session.index, 2)
        time += 30
        session.refreshClock()
        XCTAssertEqual(session.transport, .playing)
        XCTAssertEqual(session.visualBeat, 2)
        tap(64)
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.learnScore.correct, 2)
        XCTAssertEqual(session.learnScore.targetNotes, 3)
        XCTAssertEqual(session.learnScore.missed, 1)
        XCTAssertEqual(session.learnScore.extras, 1)
        XCTAssertEqual(session.learnScore.mistakes, 1)
        XCTAssertEqual(session.learnScore.percent, 67)
    }

    @MainActor
    func testFastLegatoSinglesCanAdvanceWhileThePrecedingPitchesRemainHeld() {
        var time = 0.0
        let pitches = [60, 62, 64]
        let steps = pitches.enumerated().map { index, pitch in
            ScoreStep(beat: Double(index) / 4, notes: [ScoreNote(pitch: pitch, hand: .right, duration: 0.25)], bar: 1)
        }
        let score = PracticeScore(title: "Fast run", subtitle: "", bpm: 200, steps: steps)
        let session = PracticeSession(score: score, settings: PracticeSettings(allowIncorrectNotes: true), now: { time })
        for pitch in pitches {
            session.key(pitch, down: true, fromTouch: false)
            time += 0.055
        }
        session.key(64, down: false, fromTouch: false)
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.learnScore.correct, 3)
        XCTAssertEqual(session.learnScore.percent, 100)
    }

    @MainActor
    func testSimultaneousExtraOnSingleAndIncompleteMultiTouchChordEachAdvanceOneStep() {
        let notes = [[60], [64, 67, 71], [72]].enumerated().map { offset, pitches in
            ScoreStep(beat: Double(offset), notes: pitches.map { ScoreNote(pitch: $0, hand: .right, duration: 1) }, bar: 1)
        }
        let score = PracticeScore(title: "Chords", subtitle: "", bpm: 90, steps: notes)
        let session = PracticeSession(score: score, settings: PracticeSettings(allowIncorrectNotes: true), now: { 0 })
        session.key(60, down: true, fromTouch: false)
        session.key(65, down: true, fromTouch: false)
        session.key(60, down: false, fromTouch: false)
        XCTAssertEqual(session.index, 0)
        session.key(65, down: false, fromTouch: false)
        XCTAssertEqual(session.index, 1)
        XCTAssertEqual(session.learnScore.extras, 1)
        XCTAssertEqual(session.learnScore.percent, 50)
        session.key(64, down: true, fromTouch: true)
        session.key(72, down: true, fromTouch: true)
        session.key(64, down: false, fromTouch: true)
        session.key(72, down: false, fromTouch: true)
        XCTAssertEqual(session.index, 2)
        XCTAssertEqual(session.learnScore.targetNotes, 4)
        XCTAssertEqual(session.learnScore.correct, 2)
        XCTAssertEqual(session.learnScore.missed, 2)
        XCTAssertEqual(session.learnScore.extras, 2)
        XCTAssertEqual(session.learnScore.percent, 40)
    }

    @MainActor
    func testReattackDelimitsTheNextStepAndHeldNotesFinishOnceWithoutAClock() async throws {
        let session = PracticeSession(score: phrase, settings: PracticeSettings(allowIncorrectNotes: true))
        func midi(_ pitch: Int, _ down: Bool) { session.key(pitch, down: down, fromTouch: false) }
        midi(48, true); midi(60, true); midi(60, false); midi(60, true)
        XCTAssertEqual(session.index, 1, "Reattacking middle C starts the next step while bass is still held.")
        midi(64, true)
        let deadline = ContinuousClock.now + .seconds(2)
        while session.index < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(session.index, 2)
        XCTAssertEqual(session.learnScore.correct, 4)
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(session.index, 2, "The held notes cannot start another attempt.")
        XCTAssertEqual(session.learnScore.targetNotes, 4)
    }

    @MainActor
    func testAnyNoteBookmarkPauseRepeatAndRestart() async throws {
        let settings = PracticeSettings(firstBar: 2, lastBar: 2, repeats: true, allowIncorrectNotes: true)
        let session = PracticeSession(score: phrase, settings: settings)
        session.key(54, down: true, fromTouch: false)
        session.pause()
        XCTAssertEqual(session.index, 1)
        XCTAssertEqual(session.transport, .paused)
        let mark = try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(session.bookmark))
        let resumed = PracticeSession()
        resumed.load(phrase, settings: mark.settings, index: mark.index, learnScore: mark.learnScore)
        XCTAssertTrue(resumed.settings.allowIncorrectNotes)
        resumed.key(67, down: true, fromTouch: true)
        resumed.key(67, down: false, fromTouch: true)
        XCTAssertEqual(resumed.passes, 1)
        XCTAssertEqual(resumed.index, 0)
        XCTAssertEqual(resumed.learnScore.correct, 1)
        XCTAssertEqual(resumed.learnScore.percent, 50)
        resumed.key(54, down: true, fromTouch: true)
        resumed.restart()
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(resumed.transport, .playing)
        XCTAssertNil(resumed.learnScore.percent, "Restart cancels the preceding attack window.")
        var strict = resumed.settings
        strict.allowIncorrectNotes = false
        resumed.configure(strict)
        resumed.key(62, down: true, fromTouch: true)
        resumed.key(62, down: false, fromTouch: true)
        XCTAssertEqual(resumed.index, 0)
        XCTAssertEqual(resumed.learnScore.mistakes, 1)
    }

    @MainActor
    func testLearnScoreCountsEachChordPitchAndEachDistinctWrongAttack() async {
        let session = PracticeSession(score: phrase)
        func key(_ pitch: Int, _ down: Bool, touch: Bool = false) { session.key(pitch, down: down, fromTouch: touch) }
        XCTAssertEqual(session.transport, .playing)
        session.pause()
        key(49, true); key(49, false)
        XCTAssertNil(session.learnScore.percent)
        session.start()
        key(49, true); key(49, true); key(49, true, touch: true)
        key(49, false); key(49, false, touch: true)
        XCTAssertEqual(session.learnScore.mistakes, 1)
        XCTAssertEqual(session.learnScore.percent, 0)
        key(49, true); key(49, false)
        key(48, true); key(48, false); key(48, true)
        XCTAssertEqual(session.learnScore.correct, 1)
        XCTAssertEqual(session.learnScore.mistakes, 2)
        XCTAssertEqual(session.learnScore.percent, 33)
        key(60, true)
        XCTAssertEqual(session.index, 1)
        XCTAssertEqual(session.learnScore.correct, 2)
        // A parallel touch on the held C cannot earn credit against the new chord.
        key(60, true, touch: true); key(60, false, touch: true)
        XCTAssertEqual(session.learnScore.attempts, 4)
        key(60, false); key(60, true)
        XCTAssertEqual(session.learnScore.correct, 3)
        XCTAssertEqual(session.learnScore.percent, 60)
    }

    @MainActor
    func testPartialChordScoreSurvivesPauseAndBookmarkWithoutCreditingTheSamePitchTwice() async throws {
        let session = PracticeSession(score: phrase)
        session.start()
        session.key(48, down: true, fromTouch: true)
        session.key(48, down: false, fromTouch: true)
        session.pause()
        session.clearKeys()
        session.key(49, down: true, fromTouch: false)
        session.key(49, down: false, fromTouch: false)
        session.configure(session.settings) // Confirming the same range in its sheet.
        XCTAssertEqual(session.learnScore.percent, 100)
        XCTAssertEqual(session.transport, .paused)
        let saved = try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(session.bookmark))
        let restored = PracticeSession()
        restored.load(phrase, settings: saved.settings, index: saved.index, learnScore: saved.learnScore)
        XCTAssertEqual(restored.transport, .playing)
        XCTAssertEqual(restored.learnScore, session.learnScore)
        restored.start()
        restored.key(48, down: true, fromTouch: false)
        XCTAssertEqual(restored.learnScore.correct, 1)
        restored.key(60, down: true, fromTouch: false)
        XCTAssertEqual(restored.learnScore.correct, 2)
        XCTAssertEqual(restored.index, 1)
        let data = Data(#"{"settings":{"mode":"Learn","hands":"Both","firstBar":1,"lastBar":2,"repeats":false,"speed":0.5},"index":1}"#.utf8)
        let old = try JSONDecoder().decode(Bookmark.self, from: data)
        XCTAssertFalse(old.settings.allowIncorrectNotes)
        restored.load(phrase, settings: old.settings, index: old.index, learnScore: old.learnScore)
        XCTAssertEqual(restored.index, 1)
        XCTAssertNil(restored.learnScore.percent)
    }

    @MainActor
    func testShorterReplacementScoreClampsTheSavedPositionAndPreservesLearnAttempts() {
        let session = PracticeSession(score: phrase)
        for pitch in [48, 60, 60, 64] {
            session.key(pitch, down: true, fromTouch: true)
            session.key(pitch, down: false, fromTouch: true)
        }
        let mark = session.bookmark
        XCTAssertEqual(mark.index, 2)
        let shortened = PracticeScore(title: "Revised", subtitle: "", bpm: 90, steps: Array(phrase.steps.prefix(2)))
        session.load(shortened, settings: mark.settings, index: mark.index, learnScore: mark.learnScore)
        XCTAssertEqual(session.index, 1)
        XCTAssertEqual(session.learnScore.correct, 4)
        XCTAssertEqual(session.transport, .playing)
    }

    @MainActor
    func testLearnScoreAccumulatesAcrossRepeatsAndClearsForNewPhrases() async {
        let settings = PracticeSettings(hands: .left, firstBar: 2, lastBar: 2, repeats: true)
        let session = PracticeSession(score: phrase, settings: settings)
        func tap(_ pitch: Int) {
            session.key(pitch, down: true, fromTouch: true)
            session.key(pitch, down: false, fromTouch: true)
        }
        session.start()
        tap(44); tap(55); tap(55)
        XCTAssertEqual(session.passes, 2)
        XCTAssertEqual(session.learnScore.correct, 2)
        XCTAssertEqual(session.learnScore.mistakes, 1)
        session.setRepeat(false)
        tap(55)
        XCTAssertEqual(session.learnScore.percent, 75)
        XCTAssertEqual(session.transport, .finished)
        tap(44)
        XCTAssertEqual(session.learnScore.attempts, 4)
        XCTAssertEqual(session.bookmark.index, 0)
        XCTAssertNil(session.bookmark.learnScore)
        session.start()
        session.armLearn()
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.learnScore.percent, 75)
        session.restart()
        XCTAssertNil(session.learnScore.percent)
        tap(44)
        session.restart()
        XCTAssertNil(session.learnScore.percent)
        session.start(); tap(44)
        session.configure(PracticeSettings(hands: .right))
        XCTAssertNil(session.learnScore.percent)
        session.start(); tap(44)
        session.load(.demo, settings: session.settings)
        XCTAssertNil(session.learnScore.percent)
    }

    @MainActor
    func testHardwareWaitsForCompleteChordAndFreshAttack() async {
        let session = PracticeSession(score: phrase)
        session.start()
        func key(_ pitch: Int, _ down: Bool) { session.key(pitch, down: down, fromTouch: false) }
        key(63, true)
        XCTAssertEqual(session.wrongPitch, 63)
        XCTAssertEqual(session.hits, 0)
        key(63, false)
        key(48, true)
        key(48, false)
        key(60, true)
        XCTAssertEqual(session.index, 0, "The released bass should no longer count towards the physical chord.")
        key(48, true)
        XCTAssertEqual(session.index, 1)
        XCTAssertTrue(session.matched.isEmpty)

        key(64, true)
        XCTAssertEqual(session.index, 1, "Holding middle C through the chord change should not count twice.")
        key(60, false)
        key(60, true)
        XCTAssertEqual(session.index, 2)
        XCTAssertEqual(session.hits, 2)
    }

    @MainActor
    func testTouchCanBuildAChordUsingSuccessiveTaps() async {
        let session = PracticeSession(score: phrase)
        session.start()
        session.key(48, down: true, fromTouch: true)
        session.key(48, down: false, fromTouch: true)
        XCTAssertEqual(session.matched, [48])
        session.key(60, down: true, fromTouch: true)
        XCTAssertEqual(session.index, 1)
        XCTAssertEqual(session.hits, 1)
    }

    @MainActor
    func testRangeAndHandFilteringSkipSilentStepsAndFinish() async {
        var settings = PracticeSettings()
        settings.firstBar = 2
        settings.lastBar = 2
        settings.hands = .right
        let session = PracticeSession(score: phrase, settings: settings)
        XCTAssertEqual(session.steps.map(\.beat), [5])
        XCTAssertEqual(session.expected, [67])
        session.start()
        session.key(55, down: true, fromTouch: false)
        XCTAssertEqual(session.hits, 0)
        session.key(67, down: true, fromTouch: false)
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.hits, 1)
        XCTAssertEqual(session.passes, 1)

        settings.hands = .left
        session.configure(settings)
        XCTAssertEqual(session.expected, [55])
        XCTAssertEqual(session.transport, .playing)
        XCTAssertEqual(session.hits, 0)
    }

    @MainActor
    func testRepeatStartsItsNextPassAtTheChosenMeasure() async {
        var settings = PracticeSettings()
        settings.firstBar = 2
        settings.lastBar = 2
        settings.repeats = true
        let session = PracticeSession(score: phrase, settings: settings)
        session.start()
        session.key(55, down: true, fromTouch: false)
        session.key(55, down: false, fromTouch: false)
        session.key(67, down: true, fromTouch: false)
        XCTAssertEqual(session.index, 0)
        XCTAssertEqual(session.beat, 4)
        XCTAssertEqual(session.expected, [55])
        XCTAssertEqual(session.transport, .playing)
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.hits, 0)
    }

    @MainActor
    func testEntirelySilentHandHasNoPlayableSteps() async {
        let solo = PracticeScore(title: "Solo", subtitle: "", bpm: 90, steps: [
            ScoreStep(beat: 0, notes: [ScoreNote(pitch: 64, hand: .right, duration: 1)], bar: 1)
        ])
        var settings = PracticeSettings()
        settings.hands = .left
        let session = PracticeSession(score: solo, settings: settings)
        session.start()
        XCTAssertEqual(session.transport, .ready)
        XCTAssertNil(session.target)
        XCTAssertEqual(session.passes, 0)
    }

    @MainActor
    func testKeepTempoGradesIndividualNotesAndUnnecessaryReattacks() async throws {
        var time = 10.0
        func note(_ pitch: Int) -> ScoreNote { ScoreNote(pitch: pitch, hand: .right, duration: 0.7) }
        let score = PracticeScore(title: "Chord and repeated note", subtitle: "", bpm: 60, steps: [
            ScoreStep(beat: 0, notes: [note(60), note(64)], bar: 1),
            ScoreStep(beat: 1, notes: [note(62)], bar: 1),
            ScoreStep(beat: 2, notes: [note(62)], bar: 1)
        ], endBeat: 3)
        let session = PracticeSession(score: score, settings: PracticeSettings(mode: .inTime, speed: 1), now: { time })
        func key(_ pitch: Int, _ down: Bool, touch: Bool = false) { session.key(pitch, down: down, fromTouch: touch) }
        XCTAssertEqual(session.tempoScore.total, 4)
        key(60, true) // The first key starts at the written attack, with one chord pitch still missing.
        key(60, true); key(60, true, touch: true); key(60, false, touch: true)
        XCTAssertEqual(session.tempoScore.correct, 1)
        XCTAssertEqual(session.tempoScore.extras, 0)
        key(60, false); key(60, true); key(60, false)
        XCTAssertEqual(session.tempoScore.extras, 1)
        time += 1
        key(62, true)
        XCTAssertEqual(session.tempoScore.percent, 50) // The one extra substitutes for a miss.
        key(63, true); key(63, false)
        time += 1
        key(62, true)
        XCTAssertEqual(session.tempoScore.correct, 2, "A held key cannot earn another target.")
        key(62, false); key(62, true)
        XCTAssertEqual(session.tempoScore.correct, 3)
        session.pause()
        let mark = try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(session.bookmark))
        let reopened = PracticeSession()
        reopened.load(score, settings: mark.settings, index: mark.index, tempoScore: mark.tempoScore)
        XCTAssertEqual(reopened.tempoScore, session.tempoScore)
        session.clearKeys()
        key(61, true) // First fresh key after pause resumes on the selected attack.
        XCTAssertEqual(session.transport, .playing)
        XCTAssertEqual(session.countIn, 0)
        time += 1
        session.refreshClock()
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.tempoScore.correct, 3)
        XCTAssertEqual(session.tempoScore.extras, 3)
        XCTAssertEqual(session.tempoScore.percent, 50)
        XCTAssertEqual(session.lastTempoScore, session.tempoScore)
        session.restart()
        XCTAssertEqual(session.countIn, 2)
        XCTAssertEqual(session.tempoScore.correct, 0)
        XCTAssertNil(session.lastTempoScore)
    }

    @MainActor
    func testKeepTempoKeepsLastPassDuringRepeatAndCapsExtraNotes() async {
        var time = 0.0
        let score = PracticeScore(title: "One note", subtitle: "", bpm: 60, steps: [
            ScoreStep(beat: 0, notes: [ScoreNote(pitch: 60, hand: .right, duration: 1)], bar: 1)
        ], endBeat: 1)
        let session = PracticeSession(score: score, settings: PracticeSettings(mode: .inTime, repeats: true, speed: 1), now: { time })
        session.key(60, down: true, fromTouch: false)
        for pitch in [61, 62, 63] { session.key(pitch, down: true, fromTouch: false) }
        time = 1
        session.refreshClock()
        XCTAssertEqual(session.lastTempoScore?.percent, 25)
        XCTAssertEqual(session.tempoScore.total, 1)
        XCTAssertEqual(session.tempoScore.correct, 0)
        time = 2
        session.refreshClock()
        XCTAssertEqual(session.lastTempoScore?.percent, 0)
        session.restart()
        XCTAssertEqual(session.countIn, 2)
        XCTAssertNil(session.lastTempoScore)
    }

    @MainActor
    func testTimedGradingAtHalfSpeedRejectsEarlyAndWrongNotesAndAdvancesPastAMiss() async {
        var time: TimeInterval = 0
        func note(_ pitch: Int) -> ScoreNote { ScoreNote(pitch: pitch, hand: .right, duration: 1) }
        let score = PracticeScore(title: "Three attacks", subtitle: "", bpm: 120, steps: [
            ScoreStep(beat: 0, notes: [note(60), note(64)], bar: 1),
            ScoreStep(beat: 1, notes: [note(65)], bar: 1),
            ScoreStep(beat: 2, notes: [note(67)], bar: 1)
        ], endBeat: 3)
        let session = PracticeSession(score: score, settings: PracticeSettings(mode: .inTime, speed: 0.5), now: { time })
        session.start()
        XCTAssertEqual(session.secondsPerBeat, 1)
        XCTAssertEqual(session.countIn, 2)
        XCTAssertEqual(session.beat, -2)
        time = 1
        session.refreshClock()
        XCTAssertEqual(session.countIn, 1)

        time = 1.6
        session.key(60, down: true, fromTouch: false)
        XCTAssertTrue(session.matched.isEmpty)
        session.key(60, down: false, fromTouch: false)
        time = 2
        session.key(61, down: true, fromTouch: false)
        XCTAssertEqual(session.countIn, 0)
        XCTAssertEqual(session.wrongPitch, 61)
        XCTAssertEqual(session.hits, 0)
        session.key(61, down: false, fromTouch: false)
        session.key(60, down: true, fromTouch: false)
        XCTAssertEqual(session.hits, 0)
        session.key(64, down: true, fromTouch: false)
        XCTAssertEqual(session.hits, 1)

        time = 3.3  // The second target passed at t = 3 without a key press.
        session.refreshClock()
        XCTAssertEqual(session.expected, [67])
        XCTAssertEqual(session.hits, 1)
        time = 4
        session.key(67, down: true, fromTouch: false)
        time = 5
        session.refreshClock()
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.hits, 2)
        XCTAssertEqual(session.passes, 1)
        XCTAssertNil(session.learnScore.percent)
    }

    @MainActor
    func testTwelveEightCountInAndMetronomeFollowDottedQuarterPulses() async {
        let note = ScoreNote(pitch: 62, hand: .right, duration: 1)
        let score = PracticeScore(title: "Four pulses", subtitle: "", bpm: 90, steps: [
            ScoreStep(beat: 0, notes: [note], bar: 1),
            ScoreStep(beat: 6, notes: [note], bar: 2)
        ], meters: [ScoreMeter(beat: 0, bar: 1, numerator: 12, denominator: 8)], endBeat: 12)
        var time: TimeInterval = 0
        let session = PracticeSession(score: score, settings: PracticeSettings(mode: .inTime, speed: 1), now: { time })
        var downbeats = [Bool]()
        session.onPulse = { downbeats.append($0) }
        session.start()
        XCTAssertEqual(session.beat, -3)
        XCTAssertEqual(session.countIn, 2)
        XCTAssertEqual(session.pulseBPM, 60)
        time = 1
        session.refreshClock()
        XCTAssertEqual(session.beat, -1.5)
        XCTAssertEqual(session.countIn, 1)
        time = 2
        session.refreshClock()
        XCTAssertEqual(session.countIn, 0)
        XCTAssertEqual(downbeats, [false, false, true])
        time = 2.75 // One quarter note has passed, but the dotted-quarter pulse hasn't.
        session.refreshClock()
        XCTAssertEqual(downbeats.count, 3)
        for tick in 3...6 {
            time = Double(tick)
            session.refreshClock()
        }
        XCTAssertEqual(downbeats, [false, false, true, false, false, false, true])
        session.pause()
    }

    @MainActor
    func testTimedRepeatPreservesLeadingAndTrailingRestsOfTheSelectedHand() async {
        let bass = ScoreNote(pitch: 48, hand: .left, duration: 1)
        let melody = ScoreNote(pitch: 67, hand: .right, duration: 1)
        let score = PracticeScore(title: "Rest, then play", subtitle: "", bpm: 60, steps: [
            ScoreStep(beat: 0, notes: [bass], bar: 1),
            ScoreStep(beat: 4, notes: [bass], bar: 2),
            ScoreStep(beat: 5, notes: [melody], bar: 2)
        ], endBeat: 8)
        var time: TimeInterval = 0
        let settings = PracticeSettings(mode: .inTime, hands: .right, firstBar: 2, lastBar: 2, repeats: true, speed: 1)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        session.start()
        XCTAssertEqual(session.target?.beat, 5)
        XCTAssertEqual(session.beat, 2, "The count-in leads to the barline at beat 4.")
        time = 2
        session.key(67, down: true, fromTouch: false)
        XCTAssertEqual(session.hits, 0, "The selected hand rests on the downbeat.")
        session.key(67, down: false, fromTouch: false)
        time = 3
        session.key(67, down: true, fromTouch: false)
        XCTAssertEqual(session.hits, 1)
        session.key(67, down: false, fromTouch: false)
        time = 5.99
        session.refreshClock()
        XCTAssertEqual(session.passes, 0, "The trailing rest should last until the next bar.")
        time = 6.04
        session.refreshClock()
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.beat, 4.04, accuracy: 0.0001)
        XCTAssertEqual(session.hits, 0)
        XCTAssertEqual(session.countIn, 0)
        time = 7
        session.key(67, down: true, fromTouch: false)
        XCTAssertEqual(session.hits, 1)
        session.pause()
    }

    @MainActor
    func testShortFinalNoteLoopsOnTheBarlineEvenInsideItsLateWindow() async {
        let note = ScoreNote(pitch: 69, hand: .right, duration: 0.125)
        let score = PracticeScore(title: "Final thirty-second", subtitle: "", bpm: 60, steps: [
            ScoreStep(beat: 3.875, notes: [note], bar: 1)
        ], endBeat: 4)
        var time: TimeInterval = 0
        let settings = PracticeSettings(mode: .inTime, repeats: true, speed: 1)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        session.start()
        time = 5.875
        session.key(69, down: true, fromTouch: false)
        XCTAssertEqual(session.hits, 1)
        time = 5.99
        session.refreshClock()
        XCTAssertEqual(session.passes, 0)
        time = 6
        session.refreshClock()
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.beat, 0)
        session.pause()
    }

    @MainActor
    func testWholeSilentMeasuresAfterTheFinalAttackAreIncludedInTheLoop() async {
        let note = ScoreNote(pitch: 62, hand: .right, duration: 1)
        let meters = [
            ScoreMeter(beat: 0, bar: 1, numerator: 12, denominator: 8),
            ScoreMeter(beat: 6, bar: 2, numerator: 3, denominator: 4)
        ]
        let score = PracticeScore(title: "Three measures", subtitle: "", bpm: 60, steps: [
            ScoreStep(beat: 0, notes: [note], bar: 1)
        ], meters: meters, endBeat: 12)
        var time: TimeInterval = 0
        let settings = PracticeSettings(mode: .inTime, firstBar: 1, lastBar: 3, repeats: true, speed: 1)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        XCTAssertEqual(session.barCount, 3)
        XCTAssertEqual(session.settings.lastBar, 3)
        session.start()
        time = 12   // Beat 9 starts the third, silent measure.
        session.refreshClock()
        XCTAssertEqual(session.passes, 0)
        XCTAssertEqual(session.beat, 9)
        time = 15
        session.refreshClock()
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.beat, 0)
        session.pause()
    }

    @MainActor
    func testCountInUsesTheSelectedBarsTempoWhenTempoChangesAtTheBarline() async {
        let note = ScoreNote(pitch: 62, hand: .right, duration: 1)
        let score = PracticeScore(title: "New tempo", subtitle: "", bpm: 120, steps: [
            ScoreStep(beat: 0, notes: [note], bar: 1),
            ScoreStep(beat: 4, notes: [note], bar: 2)
        ], tempos: [ScoreTempo(beat: 4, bpm: 60)])
        var time: TimeInterval = 0
        let settings = PracticeSettings(mode: .inTime, firstBar: 2, lastBar: 2, speed: 1)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        session.start()
        XCTAssertEqual(session.pulseBPM, 60)
        time = 1
        session.refreshClock()
        XCTAssertEqual(session.countIn, 1)
        XCTAssertEqual(session.beat, 3)
        time = 2
        session.key(62, down: true, fromTouch: false)
        XCTAssertEqual(session.hits, 1)
        session.pause()
    }

    @MainActor
    func testListenSchedulesOnlySelectedHandAndRestoresVelocityAndPedalAfterPause() async {
        let score = PracticeScore(title: "Audition", subtitle: "", bpm: 120, steps: [
            ScoreStep(beat: 0, notes: [ScoreNote(pitch: 48, hand: .left, duration: 1),
                                       ScoreNote(pitch: 60, hand: .right, duration: 0.5, velocity: 101)], bar: 1),
            ScoreStep(beat: 1, notes: [ScoreNote(pitch: 64, hand: .right, duration: 1.5, velocity: 76)], bar: 1),
            ScoreStep(beat: 2, notes: [ScoreNote(pitch: 64, hand: .right, duration: 1, velocity: 88)], bar: 1)
        ], endBeat: 3, tempos: [ScoreTempo(beat: 1, bpm: 60)],
           pedals: [ScorePedal(beat: 0, down: true), ScorePedal(beat: 2.5, down: false)])
        var time: TimeInterval = 0
        let settings = PracticeSettings(mode: .listen, hands: .right, speed: 1)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        var strikes = [String]()
        var pedal = [Bool]()
        session.onPlaybackKey = { [unowned session] pitch, down in
            strikes.append(down ? "+\(pitch):\(session.playbackVelocity(for: pitch))" : "-\(pitch)")
        }
        session.onPlaybackPedal = { pedal.append($0) }
        session.start()
        session.key(60, down: true, fromTouch: false)
        session.key(61, down: true, fromTouch: true)
        XCTAssertNil(session.learnScore.percent)
        XCTAssertEqual(session.countIn, 0)
        XCTAssertEqual(session.playbackPitches, [60])
        XCTAssertEqual(strikes, ["+60:101"])
        time = 0.25
        session.refreshClock()
        XCTAssertTrue(session.playbackPitches.isEmpty)
        time = 0.5
        session.refreshClock()
        XCTAssertEqual(session.playbackPitches, [64])
        time = 0.75
        session.pause()
        XCTAssertEqual(strikes, ["+60:101", "-60", "+64:76", "-64"])
        XCTAssertEqual(pedal, [true, false])
        XCTAssertEqual(session.beat, 1.25)

        time = 2
        session.start()
        session.setSpeed(0.5)
        time = 3.5
        session.refreshClock()
        XCTAssertEqual(session.beat, 2)
        XCTAssertEqual(Array(strikes.suffix(3)), ["+64:76", "-64", "+64:88"])
        time = 5.5
        session.refreshClock()
        XCTAssertEqual(session.transport, .finished)
        XCTAssertTrue(session.playbackPitches.isEmpty)
        XCTAssertEqual(strikes.last, "-64")
        XCTAssertEqual(pedal, [true, false, true, false])
        XCTAssertEqual(session.hits, 0)
    }

    @MainActor
    func testListenRepeatsAtWrittenTimeThenWaitsThroughTheOpeningRest() async {
        let note = ScoreNote(pitch: 67, hand: .right, duration: 1)
        let score = PracticeScore(title: "Delayed entry", subtitle: "", bpm: 60, steps: [
            ScoreStep(beat: 0.5, notes: [note], bar: 1)
        ], endBeat: 2, tempos: [ScoreTempo(beat: 1, bpm: 120)])
        var time: TimeInterval = 0
        let session = PracticeSession(score: score, settings: PracticeSettings(mode: .listen, repeats: true, speed: 1),
                                      now: { time })
        session.start()
        XCTAssertTrue(session.playbackPitches.isEmpty)
        time = 0.5
        session.refreshClock()
        XCTAssertEqual(session.playbackPitches, [67])
        time = 1.625 // 1.5 seconds per loop, followed by 0.125 seconds at its opening tempo.
        session.refreshClock()
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.beat, 0.125)
        XCTAssertTrue(session.playbackPitches.isEmpty)
        time = 2
        session.refreshClock()
        XCTAssertEqual(session.playbackPitches, [67])
        session.restart()
        XCTAssertTrue(session.playbackPitches.isEmpty)
    }

    @MainActor
    func testRollKeepsSustainedBassAcrossShortMelodyNotesAndDropsItAtRelease() async {
        let melody = ScoreNote(pitch: 64, hand: .right, duration: 0.25)
        let steps = [ScoreStep(beat: 0, notes: [ScoreNote(pitch: 48, hand: .left, duration: 2.5)], bar: 1)]
            + [0.5, 1, 2, 3].map { ScoreStep(beat: $0, notes: [melody], bar: 1) }
        let score = PracticeScore(title: "Sustained bass", subtitle: "", bpm: 60, steps: steps, endBeat: 4)
        var time: TimeInterval = 0
        var settings = PracticeSettings(mode: .listen, repeats: true, speed: 1)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        session.start()
        time = 1.75
        session.refreshClock()
        XCTAssertEqual(session.visibleRollSteps(lookAhead: 0.25).map(\.beat), [0, 0.5, 1, 2])
        time = 2.5
        session.refreshClock()
        XCTAssertTrue(session.visibleRollSteps(lookAhead: 0.49).isEmpty)
        XCTAssertEqual(session.visibleRollSteps(lookAhead: 0.5).map(\.beat), [3])
        time = 3.75
        session.refreshClock()
        XCTAssertTrue(session.visibleRollSteps(lookAhead: 8).isEmpty)
        time = 4
        session.refreshClock()
        XCTAssertEqual(session.visibleRollSteps(lookAhead: 0).map(\.beat), [0])

        settings.hands = .right
        settings.mode = .inTime
        session.configure(settings)
        session.start()
        XCTAssertTrue(session.visibleRollSteps(lookAhead: 2).isEmpty)
        XCTAssertEqual(session.visibleRollSteps(lookAhead: 2.5).map(\.beat), [0.5])
        session.pause()
    }
}
