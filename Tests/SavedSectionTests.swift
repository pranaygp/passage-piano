import XCTest
@testable import Passage

final class SavedSectionTests: XCTestCase {
    @MainActor
    func testNamedSectionsSurviveRelaunchAndOnlyReplaceTheRecalledRange() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "library.json")
        let library = SongLibrary(storageURL: file)
        let firstSong = library.selected
        var settings = PracticeSettings(hands: .right, firstBar: 1, lastBar: 2, endBeat: 6.5)
        var opening = SavedPracticeSection(id: UUID(), name: "  Opening  ", bounds: PracticeRangeBounds(settings))
        XCTAssertTrue(library.storeSection(opening, for: firstSong))
        settings.firstBar = 2
        settings.lastBar = 3
        settings.startBeat = 6.5
        settings.endBeat = 12.5
        let next = SavedPracticeSection(id: UUID(), name: "Lead-in", bounds: PracticeRangeBounds(settings))
        XCTAssertTrue(library.storeSection(next, for: firstSong))
        let otherSong = SongLibrary.demoID
        library.select(otherSong)
        XCTAssertTrue(library.sections(for: otherSong).isEmpty)
        XCTAssertFalse(library.deleteSection(opening.id, for: firstSong))
        let reopened = SongLibrary(storageURL: file)
        XCTAssertEqual(reopened.selected, otherSong)
        reopened.select(firstSong)
        let sections = reopened.sections(for: firstSong)
        XCTAssertEqual(sections.map(\.name), ["Opening", "Lead-in"])
        let current = PracticeSettings(mode: .inTime, hands: .left, repeats: true, speed: 0.65, allowIncorrectNotes: true)
        var expected = current
        expected.endBeat = 6.5
        XCTAssertEqual(sections[0].bounds.applying(to: current), expected)

        opening.name = "Opening phrase"
        opening.bounds = next.bounds
        XCTAssertTrue(reopened.storeSection(opening, for: firstSong))
        XCTAssertTrue(reopened.deleteSection(next.id, for: firstSong))
        let afterEditing = SongLibrary(storageURL: file)
        XCTAssertEqual(afterEditing.sections(for: firstSong), [opening])
        XCTAssertTrue(afterEditing.deleteSection(opening.id, for: firstSong))
        XCTAssertTrue(SongLibrary(storageURL: file).sections(for: firstSong).isEmpty)
    }
}
