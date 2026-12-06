import Foundation
import XCTest
@testable import Passage

final class MIDIFileTests: XCTestCase {
    func testCompoundMeterAndMidFileMeterChange() throws {
        var track: [UInt8] = [0, 0xFF, 0x58, 4, 12, 3, 36, 8]  // 12/8
        track += [0, 0xFF, 0x51, 3, 0x09, 0x27, 0xC0]          // Quarter = 100 BPM
        track += [0, 0x90, 62, 88, 24, 0x80, 62, 0]
        track += delta(528) + [0x90, 65, 88, 24, 0x80, 65, 0]  // beat 5.75
        track += [0, 0x90, 69, 88, 24, 0x80, 69, 0]          // beat 6
        track += delta(552) + [0xFF, 0x58, 4, 3, 2, 24, 8]    // 3/4 at beat 12
        track += [0, 0x90, 70, 88, 24, 0x80, 70, 0]
        track += delta(264) + [0x90, 72, 88, 24, 0x80, 72, 0]
        let score = try MIDIFile.read(data: file([track]), title: "Study.mid")
        XCTAssertEqual(score.title, "Study")
        XCTAssertEqual(score.bpm, 100)
        XCTAssertEqual(score.steps.map(\.beat), [0, 5.75, 6, 12, 15])
        XCTAssertEqual(score.steps.map(\.bar), [1, 1, 2, 3, 4])
        XCTAssertEqual((1...5).map { score.startBeat(ofBar: $0) }, [0, 6, 12, 15, 18])
        XCTAssertEqual([-1, 0, 11.5, 12, 15].map { score.pulseLength(atBeat: $0) }, [1.5, 1.5, 1.5, 1, 1])
        XCTAssertEqual(score.endBeat, 15.25)
    }

    func testPartialMeasureAndRestsAfterTheFinalAttack() throws {
        var track: [UInt8] = [0, 0x90, 62, 80, 96, 0x80, 62, 0]
        track += delta(384) + [0xFF, 0x58, 4, 6, 3, 36, 8] // Beat 5 shortens bar 2 to one quarter.
        track += delta(288) + [0x90, 64, 80, 48, 0x80, 64, 0]
        track += delta(240) + [0xFF, 0x2F, 0]               // A trailing rest ends at beat 11.
        let score = try MIDIFile.read(data: file([track]), title: "Mixed meter")
        XCTAssertEqual(score.steps.map(\.bar), [1, 4])
        XCTAssertEqual((1...5).map { score.startBeat(ofBar: $0) }, [0, 4, 5, 8, 11])
        XCTAssertEqual(score.pulseLength(atBeat: 4.5), 1)
        XCTAssertEqual(score.pulseLength(atBeat: 5), 1.5)
        XCTAssertEqual(score.endBeat, 11)
        XCTAssertEqual(try JSONDecoder().decode(PracticeScore.self, from: JSONEncoder().encode(score)), score)
    }

    func testOlderSavedScoresStillOpen() throws {
        let data = Data(#"{"title":"Legacy","subtitle":"Imported MIDI","bpm":90,"steps":[]}"#.utf8)
        let score = try JSONDecoder().decode(PracticeScore.self, from: data)
        XCTAssertNil(score.meters)
        XCTAssertNil(score.endBeat)
        XCTAssertNil(score.keySignatures)
        XCTAssertNil(score.keySignature(atBeat: 0))
        XCTAssertEqual(score.startBeat(ofBar: 3), 8)
        XCTAssertEqual(score.pulseLength(atBeat: 4), 1)
    }

    func testKeySignatureNamesAndPitchMembershipAcrossOctaves() {
        let majors = ["C♭", "G♭", "D♭", "A♭", "E♭", "B♭", "F", "C", "G", "D", "A", "E", "B", "F♯", "C♯"]
        let minors = ["A♭", "E♭", "B♭", "F", "C", "G", "D", "A", "E", "B", "F♯", "C♯", "G♯", "D♯", "A♯"]
        let majorTonicPitches = [11, 6, 1, 8, 3, 10, 5, 0, 7, 2, 9, 4, 11, 6, 1]
        for fifths in -7...7 {
            let index = fifths + 7
            let major = ScoreKeySignature(beat: 0, fifths: fifths, isMinor: false)
            let minor = ScoreKeySignature(beat: 0, fifths: fifths, isMinor: true)
            XCTAssertEqual(major.name, majors[index] + " major")
            XCTAssertEqual(minor.name, minors[index] + " minor")
            let expected = Set([0, 2, 4, 5, 7, 9, 11].map { (majorTonicPitches[index] + $0) % 12 })
            for pitch in 0...127 {
                XCTAssertEqual(major.contains(pitch: pitch), expected.contains(pitch % 12), "\(major.name), MIDI \(pitch)")
                XCTAssertEqual(minor.contains(pitch: pitch), expected.contains(pitch % 12), "\(minor.name), MIDI \(pitch)")
            }
        }
    }

    func testKeySignatureChangesPreserveUnknownOpeningAndCoalesceDuplicates() throws {
        var track: [UInt8] = [0, 0x90, 62, 88, 24, 0x80, 62, 0]
        track += [24, 0xFF, 0x59, 2, 0, 0, 0, 0xFF, 0x59, 2, 0xFF, 1]  // Same tick, D minor wins.
        track += [48, 0xFF, 0x59, 2, 0xFF, 1]                           // Duplicate D minor.
        track += [96, 0xFF, 0x59, 2, 1, 1, 96, 0xFF, 0x59, 2, 1, 0]     // E minor, then G major.
        let score = try MIDIFile.read(data: file([track]), title: "Modulation")
        XCTAssertEqual(score.keySignatures?.map(\.beat), [0.5, 2, 3])
        XCTAssertEqual(score.keySignatures?.map(\.name), ["D minor", "E minor", "G major"])
        XCTAssertNil(score.keySignature(atBeat: -4))
        XCTAssertNil(score.keySignature(atBeat: 0.49))
        XCTAssertEqual(score.keySignature(atBeat: 0.5)?.name, "D minor")
        XCTAssertEqual(score.keySignature(atBeat: 1.99)?.name, "D minor")
        XCTAssertEqual(score.keySignature(atBeat: 2)?.name, "E minor")
        XCTAssertEqual(score.keySignature(atBeat: 30)?.name, "G major")
        XCTAssertEqual(try JSONDecoder().decode(PracticeScore.self, from: JSONEncoder().encode(score)), score)
    }

    func testAbsentAndInvalidKeyMetadataLeavePitchedNotesPlayable() throws {
        let notes: [UInt8] = [0, 0x90, 62, 88, 24, 0x80, 62, 0]
        let invalidKeys: [UInt8] = [0, 0xFF, 0x59, 1, 0, 0, 0xFF, 0x59, 2, 0xF8, 1, 0, 0xFF, 0x59, 2, 1, 2]
        for track in [notes, invalidKeys + notes] {
            let score = try MIDIFile.read(data: file([track]), title: "Unknown key")
            XCTAssertNil(score.keySignatures)
            XCTAssertNil(score.keySignature(atBeat: 20))
            XCTAssertEqual(score.steps.first?.notes.map(\.pitch), [62])
        }
    }

    func testTempoPickupVelocitiesAndPedalSurviveImport() throws {
        var track: [UInt8] = [0, 0xFF, 6, 6] + Array("Pickup".utf8)
        track += [0, 0xFF, 0x58, 4, 3, 3, 36, 8]
        track += [0, 0xB0, 64, 127, 0, 0xB1, 64, 127]
        track += [0, 0x90, 60, 106, 96, 0x80, 60, 0]
        track += [48, 0xFF, 0x58, 4, 12, 3, 36, 8]
        track += [0, 0xFF, 0x51, 3, 0x0F, 0x42, 0x40] // 60 BPM at beat 1.5
        track += [0, 0xB0, 64, 0, 0, 0xB1, 64, 0, 0, 0x90, 62, 58, 96, 0x80, 62, 0]
        let score = try MIDIFile.read(data: file([track]), title: "Pickup study")
        XCTAssertEqual(score.pickup, true)
        XCTAssertEqual(score.pulseLength(atBeat: -1), 1.5)
        XCTAssertEqual(score.pulseLength(atBeat: 1.5), 1.5)
        XCTAssertEqual(score.bpm(atBeat: 0), 120)
        XCTAssertEqual(score.bpm(atBeat: 1.5), 60)
        XCTAssertEqual(score.steps.flatMap(\.notes).compactMap(\.velocity), [106, 58])
        XCTAssertEqual(score.pedals, [ScorePedal(beat: 0, down: true), ScorePedal(beat: 1.5, down: false)])
        let timing = score.tempoMap
        XCTAssertEqual(timing.seconds(atBeat: 2.5, speed: 0.5), 3.5)
        for beat in [-2, -0.5, 0, 1, 1.5, 2.5, 80] {
            let seconds = timing.seconds(atBeat: beat, speed: 0.5)
            XCTAssertEqual(timing.beat(atSeconds: seconds, speed: 0.5), beat, accuracy: 0.000001)
        }
    }

    func testLilyPondControlTrackUsesTheFilenameAsSongTitle() throws {
        let notes: [UInt8] = [0, 0x90, 60, 88, 96, 0x80, 60, 0]
        let data = file([trackName("control track"), notes])
        let score = try MIDIFile.read(data: data, title: "Gymnopédie No. 1.mid")
        XCTAssertEqual(score.title, "Gymnopédie No. 1")
    }

    func testConductorTitleNamedHandsAndReleaseDurations() throws {
        let conductor = trackName("Evening Study")
        var left = trackName("L.H.")
        left += [0, 0x90, 74, 80, 24, 74, 0]                  // Above middle C, running status off
        var right = trackName("Right Hand")
        right += [0, 0x90, 54, 80, 0, 57, 80, 48, 54, 0, 0, 57, 0]
        let score = try MIDIFile.read(data: file([conductor, left, right]), title: "Piano.mid")
        XCTAssertEqual(score.title, "Evening Study")
        XCTAssertEqual(score.steps.count, 1)
        XCTAssertEqual(score.steps[0].notes.map(\.pitch), [54, 57, 74])
        XCTAssertEqual(score.steps[0].notes.map(\.hand), [.right, .right, .left])
        XCTAssertEqual(score.steps[0].notes.map(\.duration), [0.5, 0.5, 0.25])
    }

    func testRetriggersKeepIndependentReleasesAndDrumsAreIgnored() throws {
        var track = trackName("Piano")
        track += [0, 0x99, 37, 110, 0, 0x90, 60, 100, 24, 60, 90]
        track += [24, 60, 0, 48, 60, 0, 0, 0x89, 37, 0]
        let score = try MIDIFile.read(data: file([track]), title: "Etude.MIDI")
        XCTAssertEqual(score.title, "Etude")
        XCTAssertEqual(score.steps.map(\.beat), [0, 0.25])
        XCTAssertEqual(score.steps.flatMap(\.notes).map(\.pitch), [60, 60])
        XCTAssertEqual(score.steps.flatMap(\.notes).map(\.duration), [0.5, 0.75])
    }

    func testMalformedAndUnsupportedFilesThrow() {
        let invalidFiles: [Data] = [
            Data("not a midi".utf8),
            file([[0, 0x90, 62, 0xEE]]),                     // Invalid data byte
            file([[0x81, 0x80, 0x80, 0x80, 0, 0x90, 62, 10]]), // Oversized delta
            file([[0, 0x90, 62, 10, 0, 0xFF, 1, 0, 0, 64, 10]]), // Meta clears running status
            file([[0, 0xFF, 1, 28, 1], [0, 0x90, 60, 90]]), // Meta read must stay inside the chunk
            file([[0, 0x99, 37, 100]]),                     // Percussion only
            file([[0, 0x90, 60, 90]], division: 0xE728),
            file([[0, 0x90, 60, 90]], format: 2)
        ]
        for data in invalidFiles {
            XCTAssertThrowsError(try MIDIFile.read(data: data, title: "Test"))
        }
    }

    func testOriginalStudyHasEightOrderedMeasuresForBothHands() {
        let demo = PracticeScore.demo
        XCTAssertEqual(demo.title, "Harbor Lights")
        XCTAssertEqual(demo.keySignature(atBeat: -3)?.name, "D minor")
        XCTAssertEqual(Set(demo.steps.map(\.bar)), Set(1...8))
        XCTAssertEqual(demo.steps.map(\.beat), Array(Set(demo.steps.map(\.beat))).sorted())
        for bar in 1...8 {
            let notes = demo.steps.filter { $0.bar == bar }.flatMap(\.notes)
            XCTAssertEqual(Set(notes.map(\.hand)), [.left, .right])
            XCTAssertTrue(notes.allSatisfy { (21...108).contains($0.pitch) && $0.duration > 0 })
        }
    }

    private func file(_ tracks: [[UInt8]], division: Int = 96, format: Int? = nil) -> Data {
        var bytes = Array("MThd".utf8) + [0, 0, 0, 6, 0, UInt8(format ?? (tracks.count == 1 ? 0 : 1))]
        bytes += [0, UInt8(tracks.count), UInt8(division >> 8), UInt8(division & 255)]
        for events in tracks {
            let track = events + [0, 0xFF, 0x2F, 0]
            bytes += Array("MTrk".utf8) + [0, 0, UInt8(track.count >> 8), UInt8(track.count & 255)] + track
        }
        return Data(bytes)
    }

    private func delta(_ ticks: Int) -> [UInt8] {
        var value = ticks
        var bytes = [UInt8(value & 127)]
        value >>= 7
        while value > 0 {
            bytes.insert(UInt8(value & 127) | 128, at: 0)
            value >>= 7
        }
        return bytes
    }

    private func trackName(_ name: String) -> [UInt8] {
        [0, 0xFF, 3, UInt8(name.utf8.count)] + Array(name.utf8)
    }
}
