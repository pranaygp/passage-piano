import Combine
import XCTest
@testable import Passage

@MainActor
final class RangeAuditionTests: XCTestCase {
    private final class Output {
        var notes: [Int] = []
        var velocities: [Int] = []
        var releases: [Int] = []
        var pedals: [Bool] = []

        func on(_ pitch: Int, _ velocity: Int) { notes.append(pitch); velocities.append(velocity) }
        func off(_ pitch: Int) { releases.append(pitch) }
        func pedal(_ down: Bool) { pedals.append(down) }
    }

    private var score: PracticeScore {
        let pitches = [60, 62, 64, 65, 67]
        let steps = pitches.enumerated().map { offset, pitch in
            var notes = [ScoreNote(pitch: pitch - 12, hand: .left, duration: 0.75, velocity: 56)]
            if offset != 3 { notes.append(ScoreNote(pitch: pitch, hand: .right, duration: 0.75, velocity: 90 + offset)) }
            return ScoreStep(beat: Double(offset), notes: notes, bar: offset + 1)
        }
        return PracticeScore(title: "Five measures", subtitle: "", bpm: 60, steps: steps,
                             meters: [ScoreMeter(beat: 0, bar: 1, numerator: 1, denominator: 4)], endBeat: 5,
                             tempos: [ScoreTempo(beat: 2, bpm: 120)],
                             pedals: [ScorePedal(beat: 0, down: true), ScorePedal(beat: 0.5, down: false),
                                      ScorePedal(beat: 1.5, down: true), ScorePedal(beat: 2.5, down: false)])
    }

    func testEndingPreviewUsesTempoVelocityAndPedalThenLoopsTheWholeDraft() {
        var time = 0.0
        let settings = PracticeSettings(hands: .right, firstBar: 1, lastBar: 2, speed: 0.5)
        let practice = PracticeSession(score: score, settings: settings, now: { time })
        practice.key(60, down: true, fromTouch: true)
        let progress = practice.bookmark
        let output = Output()
        let audition = RangeAudition(score: practice.score, settings: practice.settings, noteOn: output.on,
                                     noteOff: output.off, pedal: output.pedal, now: { time })
        var bars: [Int?] = []
        let observation = audition.$currentBar.sink { bars.append($0) }
        defer { observation.cancel() }
        audition.replay()
        XCTAssertEqual(output.notes, [60])
        XCTAssertEqual(output.velocities, [90])
        XCTAssertEqual(output.pedals, [true])
        time = 1.99; audition.refreshClock()
        XCTAssertEqual(output.notes, [60])
        time = 2; audition.refreshClock()
        XCTAssertEqual(output.notes, [60, 62])
        audition.update(firstBar: 1, lastBar: 3)
        XCTAssertEqual(audition.currentBar, 3)
        XCTAssertEqual(output.notes, [60, 62, 64])
        XCTAssertEqual(output.velocities.last, 92)
        XCTAssertEqual(output.pedals.last, true, "Seeking past a pedal-down must restore the pedal.")
        time = 2.6; audition.refreshClock()
        XCTAssertEqual(output.pedals.last, false)
        time = 3; audition.refreshClock()
        XCTAssertEqual(output.notes, [60, 62, 64, 60])
        XCTAssertEqual(bars, [nil, 1, 2, 3, 1])
        XCTAssertEqual(practice.bookmark, progress)
        XCTAssertEqual(practice.pressed, [60])
        XCTAssertEqual(practice.transport, .playing)
    }

    func testPauseResumeReplayAndRepeatedTeardownReleaseTheSoundingNotes() {
        var time = 0.0
        let output = Output()
        let audition = RangeAudition(score: score, settings: PracticeSettings(hands: .right, speed: 1),
                                     noteOn: output.on, noteOff: output.off, pedal: output.pedal, now: { time })
        audition.replay()
        time = 0.3; audition.pause()
        XCTAssertEqual(output.releases, [60])
        XCTAssertEqual(output.pedals, [true, false])
        XCTAssertFalse(audition.isPlaying)
        XCTAssertNil(audition.currentBar)
        time = 10; audition.play()
        XCTAssertEqual(output.notes, [60, 60], "Resume restores a note that was still held.")
        time = 10.71; audition.refreshClock()
        XCTAssertEqual(output.notes.last, 62)
        audition.replay()
        XCTAssertEqual(audition.currentBar, 1)
        XCTAssertEqual(output.notes.last, 60)
        audition.stop()
        let released = output.releases
        let pedals = output.pedals
        audition.stop()
        audition.pause()
        XCTAssertEqual(output.releases, released)
        XCTAssertEqual(output.pedals, pedals)
        XCTAssertEqual(released.last, 60)
        XCTAssertEqual(pedals.last, false)
    }

    func testSilentHandMeasureKeepsThePreviewRunningAndIdenticalBoundsDoNotRetrigger() {
        var time = 0.0
        let output = Output()
        let audition = RangeAudition(score: score, settings: PracticeSettings(hands: .right, speed: 1),
                                     noteOn: output.on, noteOff: output.off, pedal: output.pedal, now: { time })
        audition.replay()
        time = 0.2; audition.update(firstBar: 4, lastBar: 4)
        XCTAssertTrue(audition.isPlaying)
        XCTAssertEqual(audition.currentBar, 4)
        XCTAssertEqual(output.notes, [60])
        time = 2.25; audition.refreshClock()
        XCTAssertEqual(audition.currentBar, 4)
        XCTAssertEqual(output.notes, [60])
        audition.update(firstBar: 2, lastBar: 5)
        XCTAssertEqual(audition.currentBar, 2)
        XCTAssertEqual(output.notes, [60, 62])
        time += 0.25; audition.update(firstBar: 2, lastBar: 5)
        XCTAssertEqual(output.notes, [60, 62])
        audition.pause()
        audition.update(firstBar: 3, lastBar: 5)
        XCTAssertEqual(output.notes, [60, 62])
        audition.play()
        XCTAssertEqual(output.notes.last, 64)
    }

    func testPausingBetweenTicksDoesNotStrikeAnotherNoteAsAudioStops() {
        var time = 0.0
        let output = Output()
        let audition = RangeAudition(score: score, settings: PracticeSettings(hands: .right, speed: 1),
                                     noteOn: output.on, noteOff: output.off, pedal: output.pedal, now: { time })
        audition.replay()
        time = 1.01
        audition.pause()
        XCTAssertEqual(output.notes, [60])
        XCTAssertEqual(output.releases, [60])
        XCTAssertEqual(output.pedals.last, false)
        audition.play()
        XCTAssertEqual(output.notes, [60, 62], "Resume restores the attack sounding at the saved time.")
    }

    func testDragCuesDuringMovementAndAfterTheLastEditButNeverAfterStop() async throws {
        var time = 0.0
        let output = Output()
        let settings = PracticeSettings(hands: .left, firstBar: 1, lastBar: 1, speed: 1)
        let audition = RangeAudition(score: score, settings: settings, noteOn: output.on, noteOff: output.off,
                                     pedal: output.pedal, now: { time })
        audition.replay()
        time = 0.2; audition.update(firstBar: 1, lastBar: 2)
        time = 0.22; audition.update(firstBar: 1, lastBar: 3)
        time = 0.24; audition.update(firstBar: 1, lastBar: 4)
        XCTAssertEqual(output.notes, [48, 50])
        time = 0.37; audition.update(firstBar: 1, lastBar: 5)
        XCTAssertEqual(output.notes, [48, 50, 55], "Continuous dragging must still play intermediate previews.")
        time = 0.38; audition.update(firstBar: 1, lastBar: 3)
        time = 0.39; audition.update(firstBar: 1, lastBar: 4)
        let deadline = ContinuousClock.now + .seconds(2)
        while audition.currentBar != 4, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(output.notes, [48, 50, 55, 53])
        time = 0.4; audition.update(firstBar: 2, lastBar: 4)
        audition.stop()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(output.notes, [48, 50, 55, 53])
        XCTAssertFalse(audition.isPlaying)
        XCTAssertNil(audition.currentBar)
    }

    func testFineEndHandleAuditionsTheTailAtTheChosenSpeedAndLoopsBeforeThePickup() {
        let positions = [(0.5, 60), (2.25, 64), (3.5, 66), (3.75, 67)]
        let steps = positions.map { beat, pitch in
            ScoreStep(beat: beat, notes: [ScoreNote(pitch: pitch, hand: .right, duration: 1)], bar: 1)
        }
        let score = PracticeScore(title: "Offbeat cuts", subtitle: "", bpm: 60, steps: steps,
                                  endBeat: 4, tempos: [ScoreTempo(beat: 2.5, bpm: 120)])
        let settings = PracticeSettings(firstBar: 1, lastBar: 1, speed: 0.5, startBeat: 0.5, endBeat: 3.75)
        var time = 0.0
        let output = Output()
        let audition = RangeAudition(score: score, settings: settings, noteOn: output.on,
                                     noteOff: output.off, pedal: output.pedal, now: { time })
        audition.replay()
        XCTAssertEqual(audition.visualBeat, 0.5)
        XCTAssertEqual(output.notes, [60])
        time = 0.2
        audition.update(firstBar: 1, lastBar: 1, startBeat: 0.5, endBeat: 3.5)
        XCTAssertEqual(audition.visualBeat ?? -1, 2.4, accuracy: 0.00001)
        XCTAssertEqual(output.notes, [60, 64])
        time = 1.399; audition.refreshClock()
        XCTAssertEqual(output.notes, [60, 64])
        time = 1.4001; audition.refreshClock()
        XCTAssertEqual(output.notes, [60, 64, 60])
        XCTAssertEqual(audition.visualBeat ?? -1, 0.5, accuracy: 0.001)
        time = 1.41
        audition.update(firstBar: 1, lastBar: 1, startBeat: 2.25, endBeat: 3.5)
        XCTAssertEqual(audition.visualBeat, 2.25)
        XCTAssertEqual(output.notes.last, 64)
        audition.update(firstBar: 1, lastBar: 1, startBeat: 2.25, endBeat: 3.5)
        XCTAssertEqual(output.notes, [60, 64, 60, 64])
    }

    func testBarIndicatorImmediatelyReturnsToAnOffbeatStartWhenTheLoopWraps() {
        var time = 0.0
        let output = Output()
        let settings = PracticeSettings(firstBar: 1, lastBar: 2, speed: 1, startBeat: 0.25, endBeat: 1.5)
        let audition = RangeAudition(score: score, settings: settings, noteOn: output.on,
                                     noteOff: output.off, pedal: output.pedal, now: { time })
        audition.replay()
        time = 0.75; audition.refreshClock()
        XCTAssertEqual(audition.currentBar, 2)
        time = 1.25; audition.refreshClock()
        XCTAssertEqual(audition.currentBar, 1)
        XCTAssertEqual(audition.visualBeat, 0.25)
    }
}
