import CryptoKit
import XCTest
@testable import Passage

final class RepertoireTests: XCTestCase {
    @MainActor
    func testMinuteWaltzOpensFromTheLibraryAndKeepsPerSongProgress() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "library.json")
        let library = SongLibrary(storageURL: file)
        XCTAssertEqual(library.current.id, SongLibrary.minuteWaltzID)
        XCTAssertEqual(library.songs.map(\.id), [SongLibrary.minuteWaltzID, SongLibrary.demoID])
        let waltz = library.current
        XCTAssertEqual(waltz.score.title, "Valse du petit chien (Minute Waltz)")
        XCTAssertEqual(waltz.credit, "Frédéric Chopin · Op. 64, No. 1")
        XCTAssertEqual(waltz.score.keySignature(atBeat: 0)?.name, "D♭ major")
        XCTAssertEqual(waltz.score.meters, [ScoreMeter(beat: 0, bar: 1, numerator: 3, denominator: 4)])
        XCTAssertEqual(waltz.score.steps.count, 734)
        let notes = waltz.score.steps.flatMap(\.notes)
        XCTAssertEqual(notes.filter { $0.hand == .left }.count, 634)
        XCTAssertEqual(notes.filter { $0.hand == .right }.count, 736)
        let session = PracticeSession(score: waltz.score)
        XCTAssertEqual(session.barCount, 140)
        session.start()
        let first = try XCTUnwrap(session.expected.first)
        session.key(first, down: true, fromTouch: true)
        library.remember(session.bookmark)
        let reopened = SongLibrary(storageURL: file)
        XCTAssertEqual(reopened.current.id, SongLibrary.minuteWaltzID)
        XCTAssertEqual(reopened.bookmark?.learnScore?.correct, 1)
        reopened.add(.demo)
        let imported = reopened.current.id
        let afterImport = SongLibrary(storageURL: file)
        XCTAssertEqual(afterImport.current.id, imported)
        XCTAssertNil(afterImport.bookmark)
        afterImport.select(SongLibrary.minuteWaltzID)
        XCTAssertEqual(afterImport.bookmark, session.bookmark)
    }

    func testMinuteWaltzHandsMatchTheEngravedVoicesAtEveryAttack() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Minute Waltz - Frederic Chopin", withExtension: "mid"))
        let score = try MIDIFile.read(data: Data(contentsOf: url), title: "Minute Waltz")

        // These LH chords are printed on the upper staff. The bar numbers follow the unfolded MIDI.
        let chordBars = [([32, 48, 120, 136], [65, 68], [80]), ([33, 49, 121], [61, 63, 70], [84])]
        for (bars, leftChord, melody) in chordBars {
            for bar in bars {
                let secondBeat = score.startBeat(ofBar: bar) + 1
                let step = try XCTUnwrap(score.steps.first { $0.beat == secondBeat })
                XCTAssertEqual(step.notes.filter { $0.hand == .left }.map(\.pitch), leftChord, "LH in bar \(bar)")
                XCTAssertEqual(step.notes.filter { $0.hand == .right }.map(\.pitch), melody, "RH in bar \(bar)")
            }
        }

        // Reference rendered from Mutopia #483 with only its two engraving-only staff switches
        // disabled. Each line is onset in 384 PPQ ticks, MIDI pitch, and duration in ticks.
        let signatures: [(Hand, String)] = [
            (.left, "b981f94990833f1ec35c7b4da36986bc68680a9e899135ab5a509ef244244fcb"),
            (.right, "160d37f3a60f63649b038f6109577f1899f4ca05a66c588985b364e32ee45088")
        ]
        for (hand, expectedHash) in signatures {
            var events = ""
            for step in score.steps {
                let onset = Int((step.beat * 384).rounded())
                for note in step.notes where note.hand == hand {
                    let duration = Int((note.duration * 384).rounded())
                    events += "\(onset),\(note.pitch),\(duration)\n"
                }
            }
            let digest = SHA256.hash(data: Data(events.utf8)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(digest, expectedHash, "\(hand) hand")
        }
    }
}
