import XCTest
@testable import Passage

@MainActor
final class MinuteWaltzBookmarkMigrationTests: XCTestCase {
    private struct PreviousState: Encodable {
        let selected: UUID
        let marks: [UUID: Bookmark]
        let repertoireVersion: Int?
        let sections: [UUID: [SavedPracticeSection]]
    }

    private func write(_ state: PreviousState, to folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: folder.appending(path: "practice.json"))
        return folder.appending(path: "library.json")
    }

    func testLeftHandResumesOnSameNoteWithinACutAfterUpgradeAndReopen() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let song = SongLibrary.minuteWaltzID, other = SongLibrary.demoID
        let settings = PracticeSettings(hands: .left, firstBar: 32, lastBar: 34, repeats: true, speed: 0.75,
                                        startBeat: 95, endBeat: 100, playsOtherHand: true)
        let section = SavedPracticeSection(id: UUID(), name: "Left-hand turnaround", bounds: PracticeRangeBounds(settings))
        let score = try JSONDecoder().decode(LearnScore.self, from: Data(#"{"correct":2,"mistakes":1}"#.utf8))
        let original = Bookmark(settings: settings, index: 1, learnScore: score)
        let otherMark = Bookmark(settings: PracticeSettings(), index: 1)
        let state = PreviousState(selected: other, marks: [song: original, other: otherMark],
                                  repertoireVersion: 1, sections: [song: [section]])
        let url = try write(state, to: folder)
        let library = SongLibrary(storageURL: url)
        XCTAssertEqual(library.selected, other)
        XCTAssertEqual(library.bookmark, otherMark)
        library.select(song)
        // Before the correction this cut had attacks at 96 and 99; the new attack is at 97.
        let expected = Bookmark(settings: settings, index: 2, learnScore: score)
        XCTAssertEqual(library.bookmark, expected)
        XCTAssertEqual(library.sections(for: song), [section])
        let session = PracticeSession(score: library.current.score, settings: settings)
        session.load(library.current.score, settings: settings, index: expected.index, learnScore: score)
        XCTAssertEqual(session.target?.beat, 99)
        let reopened = SongLibrary(storageURL: url)
        XCTAssertEqual(reopened.bookmark, expected)
        XCTAssertEqual(reopened.sections(for: song), [section])
    }

    func testUntouchedFirstAttackAndOtherHandsKeepTheirIndexes() throws {
        let song = SongLibrary.minuteWaltzID
        for (hand, index) in [(Hands.left, 0), (.right, 3), (.both, 4)] {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let settings = PracticeSettings(hands: hand, firstBar: 32, lastBar: 34, startBeat: 94)
            let mark = Bookmark(settings: settings, index: index)
            let url = try write(PreviousState(selected: song, marks: [song: mark], repertoireVersion: nil, sections: [:]),
                                to: folder)
            let library = SongLibrary(storageURL: url)
            XCTAssertEqual(library.bookmark, mark)
            if hand == .left {
                let session = PracticeSession(score: library.current.score, settings: settings)
                XCTAssertEqual(session.target?.beat, 94)
            }
        }
    }
}
