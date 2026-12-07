import XCTest
@testable import Passage

@MainActor
final class OtherHandTests: XCTestCase {
    // The melody starts at beat one and rests at beat two. The bass has an intro,
    // an interjection during that rest, a unison with the melody and a short coda.
    private var duet: PracticeScore {
        func step(_ beat: Double, _ bass: Int, _ melody: Int? = nil) -> ScoreStep {
            var notes = [ScoreNote(pitch: bass, hand: .left, duration: 0.5, velocity: 54)]
            if let melody { notes.append(ScoreNote(pitch: melody, hand: .right, duration: 1, velocity: 96)) }
            return ScoreStep(beat: beat, notes: notes, bar: beat < 4 ? 1 : 2)
        }
        return PracticeScore(title: "Duet", subtitle: "", bpm: 60, steps: [
            step(0, 45), step(1, 48, 60), step(2, 50), step(3, 64, 64), step(4, 52)
        ], endBeat: 5, pedals: [ScorePedal(beat: 1, down: true), ScorePedal(beat: 2.5, down: false)])
    }

    func testLearnFollowsThePlayerWaitsAtEachTargetAndPlaysTheCoda() {
        var time = 0.0
        let settings = PracticeSettings(hands: .right, speed: 1, playsOtherHand: true)
        let session = PracticeSession(score: duet, settings: settings, now: { time })
        var keys: [Int] = [], pedal: [Bool] = []
        session.onPlaybackKey = { pitch, down in keys.append(down ? pitch : -pitch) }
        session.onPlaybackPedal = { pedal.append($0) }

        XCTAssertEqual(session.expected, [60])
        session.refreshClock()
        XCTAssertTrue(keys.isEmpty, "Loading behind a sheet should be silent.")
        session.armLearn()
        XCTAssertEqual(keys, [45])
        session.armLearn()
        time = 9
        session.refreshClock()
        XCTAssertEqual(keys, [45, -45])
        XCTAssertEqual(session.index, 0)
        session.key(59, down: true, fromTouch: true)
        XCTAssertEqual(keys, [45, -45])
        session.key(60, down: true, fromTouch: true)
        XCTAssertEqual(keys.last, 48)
        XCTAssertEqual(session.expected, [64])
        XCTAssertEqual(pedal, [true])
        time += 1
        session.refreshClock()
        XCTAssertEqual(keys.last, 50)
        time += 4
        session.refreshClock()
        XCTAssertEqual(session.beat, 3)
        XCTAssertFalse(session.isPlayingLearnGuide)
        XCTAssertFalse(keys.contains(64), "The co-onset waits for the next learner attack.")
        XCTAssertEqual(pedal, [true, false])
        session.key(64, down: true, fromTouch: true)
        XCTAssertEqual(keys.last, 64)
        time += 1
        session.refreshClock()
        XCTAssertEqual(keys.last, 52)
        time += 1
        session.refreshClock()
        XCTAssertEqual(session.transport, .finished)
        XCTAssertEqual(session.learnScore.correct, 2)
        XCTAssertEqual(session.learnScore.mistakes, 1)
        XCTAssertEqual(session.passes, 1)
        XCTAssertTrue(session.playbackPitches.isEmpty)
    }

    func testGuideVisibilityAndSoundAreIndependentAndSurviveLegacyBookmarks() throws {
        let data = Data(#"{"settings":{"mode":"Learn","hands":"Right","firstBar":1,"lastBar":2,"speed":1,"repeats":false},"index":0}"#.utf8)
        let old = try JSONDecoder().decode(Bookmark.self, from: data)
        XCTAssertFalse(old.settings.showsOtherHand)
        XCTAssertFalse(old.settings.playsOtherHand)
        let session = PracticeSession(score: duet, settings: old.settings, now: { 0 })
        var keys: [Int] = []
        session.onPlaybackKey = { pitch, down in if down { keys.append(pitch) } }
        let initialBounds = session.pitchBounds
        var settings = session.settings
        settings.showsOtherHand = true
        session.configure(settings)
        session.armLearn()
        XCTAssertEqual(session.visibleRollSteps(lookAhead: 5).count, 5)
        XCTAssertEqual(session.pitchBounds, [45, 64])
        session.key(60, down: true, fromTouch: true)
        XCTAssertTrue(keys.isEmpty)
        settings.showsOtherHand = false
        settings.playsOtherHand = true
        session.configure(settings)
        XCTAssertEqual(session.pitchBounds, initialBounds)
        XCTAssertTrue(session.visibleRollSteps(lookAhead: 5).flatMap(\.notes).allSatisfy { $0.hand == .right })
        XCTAssertEqual(session.index, 1)
        XCTAssertEqual(session.learnScore.correct, 1)
        XCTAssertEqual(session.expected, [64])
        let mark = try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(session.bookmark))
        XCTAssertTrue(mark.settings.playsOtherHand)
        XCTAssertFalse(mark.settings.showsOtherHand)
        session.pause()
        XCTAssertFalse(session.isPlayingLearnGuide)
    }

    func testLearnFastLenientAttacksSkipElapsedBackingNotesAndRestartCleanly() {
        var time = 0.0
        let settings = PracticeSettings(hands: .right, firstBar: 1, lastBar: 1, repeats: true, speed: 1,
                                        allowIncorrectNotes: true, startBeat: 1, endBeat: 3.5, playsOtherHand: true)
        let session = PracticeSession(score: duet, settings: settings, now: { time })
        var keys: [Int] = []
        session.onPlaybackKey = { pitch, down in if down { keys.append(pitch) } }
        session.key(56, down: true, fromTouch: false)
        session.key(56, down: false, fromTouch: false)
        time += 0.1
        session.key(57, down: true, fromTouch: false)
        session.key(57, down: false, fromTouch: false)
        XCTAssertEqual(keys, [48, 64])
        XCTAssertEqual(session.learnScore.mistakes, 2)
        time += 0.5
        session.refreshClock()
        XCTAssertEqual(session.index, 0)
        XCTAssertEqual(session.passes, 1)
        XCTAssertEqual(session.expected, [60])
        time += 10
        session.refreshClock()
        XCTAssertEqual(keys, [48, 64])
        session.restart()
        XCTAssertEqual(session.learnScore.attempts, 0)
    }

    func testTimedGuidePlaysThroughMissesAtWrittenTempoAndRespectsTheCutAndLoop() {
        var time = 0.0
        let settings = PracticeSettings(mode: .inTime, hands: .right, firstBar: 1, lastBar: 1, repeats: true,
                                        speed: 0.5, startBeat: 1, endBeat: 3.5, playsOtherHand: true)
        let session = PracticeSession(score: duet, settings: settings, now: { time })
        var strikes: [Int] = []
        session.onPlaybackKey = { pitch, down in if down { strikes.append(pitch) } }
        session.start()
        XCTAssertEqual(session.countIn, 2)
        XCTAssertTrue(strikes.isEmpty)
        for t in [4.0, 6, 8] { time = t; session.refreshClock() }
        XCTAssertEqual(strikes, [48, 50, 64])
        XCTAssertEqual(session.tempoScore.total, 2)
        XCTAssertEqual(session.tempoScore.correct, 0)
        XCTAssertTrue(session.pressed.isEmpty)
        time = 9
        session.refreshClock()
        XCTAssertEqual(session.lastTempoScore?.percent, 0)
        XCTAssertEqual(strikes, [48, 50, 64, 48])
        session.pause()
    }

    func testListenLayersBothHandsWithVelocityAndCanPlayAnEntirelySilentPracticeHand() {
        var time = 0.0
        var settings = PracticeSettings(mode: .listen, hands: .right, speed: 1, playsOtherHand: true)
        let session = PracticeSession(score: duet, settings: settings, now: { time })
        var strikes: [Int] = [], velocities: [Int] = []
        session.onPlaybackKey = { pitch, down in
            if down { strikes.append(pitch); velocities.append(session.playbackVelocity(for: pitch)) }
        }
        session.start()
        XCTAssertEqual(strikes, [45])
        XCTAssertTrue(session.playbackPitches.isEmpty)
        time = 1
        session.refreshClock()
        XCTAssertEqual(strikes, [45, 48, 60])
        XCTAssertEqual(velocities, [54, 54, 96])
        XCTAssertEqual(session.playbackPitches, [60])
        session.pause()
        settings.firstBar = 2
        session.configure(settings)
        XCTAssertTrue(session.expected.isEmpty)
        XCTAssertTrue(session.canPlayPhrase)
        session.start()
        XCTAssertEqual(strikes.last, 52)
        time += 1
        session.refreshClock()
        XCTAssertEqual(session.transport, .finished)
    }

    func testListenGuideRepeatingASharedPitchPreservesSelectedHandCue() {
        let score = PracticeScore(title: "Shared key", subtitle: "", bpm: 60, steps: [
            ScoreStep(beat: 0, notes: [ScoreNote(pitch: 60, hand: .right, duration: 2)], bar: 1),
            ScoreStep(beat: 1, notes: [ScoreNote(pitch: 60, hand: .left, duration: 2)], bar: 1)
        ], endBeat: 4)
        var time = 0.0
        let settings = PracticeSettings(mode: .listen, hands: .right, speed: 1, playsOtherHand: true)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        session.start()
        time = 1.5
        session.refreshClock()
        XCTAssertEqual(session.playbackPitches, [60])
        time = 2
        session.refreshClock()
        XCTAssertTrue(session.playbackPitches.isEmpty)
        session.pause()
    }
}
