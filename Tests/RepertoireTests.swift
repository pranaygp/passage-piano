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
        XCTAssertEqual(notes.filter { $0.hand == .left }.count, 617)
        XCTAssertEqual(notes.filter { $0.hand == .right }.count, 753)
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
}
