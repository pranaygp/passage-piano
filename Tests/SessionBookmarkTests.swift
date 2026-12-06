import XCTest
@testable import Passage

@MainActor
final class SessionBookmarkTests: XCTestCase {
    private var score: PracticeScore {
        PracticeScore(title: "Rests and sustains", subtitle: "", bpm: 60, steps: [
            ScoreStep(beat: 1, notes: [ScoreNote(pitch: 60, hand: .right, duration: 2, velocity: 104)], bar: 1),
            ScoreStep(beat: 4, notes: [ScoreNote(pitch: 67, hand: .right, duration: 0.5, velocity: 68)], bar: 2)
        ], endBeat: 6, pedals: [ScorePedal(beat: 0.5, down: true), ScorePedal(beat: 3, down: false)])
    }

    func testListeningRestoresExactBeatDuringRestsFirstAttackAndSustain() throws {
        let settings = PracticeSettings(mode: .listen, speed: 1)
        for beat in [0, 0.25, 1, 1.75, 3.25, 4.25, 5.75] {
            var time = 0.0
            let playing = PracticeSession(score: score, settings: settings, now: { time })
            playing.start()
            time = beat // Saving between audio ticks still captures the current playback beat.
            let mark = try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(playing.bookmark))
            XCTAssertEqual(mark.listenBeat, beat)
            XCTAssertEqual(mark.index, beat < 4 ? 0 : 1)
            playing.pause()
            XCTAssertEqual(playing.bookmark, mark)
            let restored = PracticeSession(now: { time })
            restored.load(score, settings: mark.settings, index: mark.index, listenBeat: mark.listenBeat)
            XCTAssertEqual(restored.transport, .paused)
            XCTAssertEqual(restored.beat, beat)
            var sounding: [Int] = [], velocities: [Int] = [], pedal: [Bool] = []
            restored.onPlaybackKey = { [unowned restored] pitch, down in
                if down { sounding.append(pitch); velocities.append(restored.playbackVelocity(for: pitch)) }
            }
            restored.onPlaybackPedal = { pedal.append($0) }
            restored.start()
            if (1..<3).contains(beat) {
                XCTAssertEqual(sounding, [60]); XCTAssertEqual(velocities, [104]); XCTAssertEqual(pedal, [true])
            } else if (4..<4.5).contains(beat) {
                XCTAssertEqual(sounding, [67]); XCTAssertEqual(velocities, [68])
            } else { XCTAssertTrue(sounding.isEmpty) }
        }
    }

    func testListeningBookmarkWrapsAtTheExactCutAndLegacyBookmarksUseTheirStep() throws {
        var time = 0.0
        var settings = PracticeSettings(mode: .listen, repeats: true, speed: 1, startBeat: 0.5, endBeat: 5.5)
        let session = PracticeSession(score: score, settings: settings, now: { time })
        session.start(); time = 5.25
        XCTAssertEqual(session.bookmark.listenBeat, 0.75)
        session.pause()
        XCTAssertEqual(session.bookmark.listenBeat, 0.75)
        settings.repeats = false
        session.load(score, settings: settings)
        session.start(); time += 5.25
        XCTAssertNil(session.bookmark.listenBeat)
        XCTAssertEqual(session.bookmark.index, 0)
        let json = #"{"settings":{"mode":"Listen","hands":"Right","firstBar":1,"lastBar":2,"repeats":false,"speed":1},"index":1}"#
        let old = try JSONDecoder().decode(Bookmark.self, from: Data(json.utf8))
        XCTAssertNil(old.listenBeat)
        session.load(score, settings: old.settings, index: old.index, listenBeat: old.listenBeat)
        XCTAssertEqual(session.beat, 4)
        XCTAssertEqual(session.transport, .paused)
    }

    func testLearnProgressCoalescesAndPauseFlushesThePendingCheckpoint() async throws {
        let chord = PracticeScore(title: "Two chords", subtitle: "", bpm: 90, steps: [
            ScoreStep(beat: 0, notes: [ScoreNote(pitch: 60, hand: .right, duration: 1),
                                       ScoreNote(pitch: 64, hand: .right, duration: 1)], bar: 1),
            ScoreStep(beat: 1, notes: [ScoreNote(pitch: 65, hand: .right, duration: 1)], bar: 1)
        ])
        let session = PracticeSession(score: chord, checkpointInterval: .milliseconds(40))
        var marks: [Bookmark] = []
        session.didChange = { [unowned session] in marks.append(session.bookmark) }
        session.key(60, down: true, fromTouch: true)
        for _ in 0..<4 {
            session.key(61, down: true, fromTouch: true)
            session.key(61, down: false, fromTouch: true)
        }
        XCTAssertTrue(marks.isEmpty)
        let deadline = ContinuousClock.now + .seconds(2)
        while marks.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual(marks.first?.learnScore?.correct, 1)
        XCTAssertEqual(marks.first?.learnScore?.mistakes, 4)
        session.key(64, down: true, fromTouch: true)
        XCTAssertEqual(marks.count, 1)
        session.pause()
        XCTAssertEqual(marks.last?.index, 1)
        XCTAssertEqual(marks.last?.learnScore?.correct, 2)
        XCTAssertEqual(marks.count, 2)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(marks.count, 2)
    }
}
