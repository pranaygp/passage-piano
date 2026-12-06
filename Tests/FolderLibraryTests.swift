import XCTest
@testable import Passage

final class FolderLibraryTests: XCTestCase {
    private func midi(_ pitch: UInt8) -> Data {
        let track: [UInt8] = [0, 0xFF, 3, 5] + Array("Study".utf8) + [0, 0x90, pitch, 85, 96, 0x80, pitch, 0, 0, 0xFF, 0x2F, 0]
        return Data(Array("MThd".utf8) + [0, 0, 0, 6, 0, 0, 0, 1, 0, 96] + Array("MTrk".utf8) + [0, 0, 0, UInt8(track.count)] + track)
    }

    @MainActor
    func testForegroundWatcherPicksUpProviderChangesWithoutManualRefresh() async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let source = parent.appending(path: "MIDI")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let library = SongLibrary(storageURL: parent.appending(path: "app/library.json"))
        await library.connectFolder(source)
        library.setFolderActive(true)
        defer { library.setFolderActive(false) }
        let target = source.appending(path: "New piece.mid")
        for pitch: UInt8 in [71, 72] {
            let data = midi(pitch)
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var writeError: Error?
            coordinator.coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
                do { try data.write(to: url) } catch { writeError = error }
            }
            if let coordinationError { throw coordinationError }
            if let writeError { throw writeError }
            let deadline = ContinuousClock.now + .seconds(8)
            while library.folderSongs.first?.score.steps.first?.notes.first?.pitch != Int(pitch), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(library.folderSongs.first?.score.steps.first?.notes.first?.pitch, Int(pitch))
        }
    }

    @MainActor
    func testFolderAddUpdateRenameDeleteAndCachedUnavailableFile() async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let source = parent.appending(path: "MIDI")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let archive = parent.appending(path: "app/library.json")
        let a = source.appending(path: "A.mid"), b = source.appending(path: "B.midi")
        try midi(60).write(to: a)
        try midi(60).write(to: b)
        let library = SongLibrary(storageURL: archive)
        library.add(.demo)
        let manual = library.selected
        await library.connectFolder(source)
        XCTAssertEqual(library.selected, manual)
        XCTAssertEqual(library.folderSongs.map(\.sourcePath), ["A.mid", "B.midi"])
        XCTAssertEqual(library.folderSongs.map(\.score.title), ["Study", "Study"])
        XCTAssertEqual(Set(library.folderSongs.map(\.id)).count, 2)
        let chosen = try XCTUnwrap(library.folderSongs.first?.id)
        library.select(chosen)
        let mark = Bookmark(settings: PracticeSettings(speed: 0.7), index: 0)
        library.remember(mark)
        var changes = 0
        library.willChangeCurrentFolderSong = { changes += 1 }
        try midi(67).write(to: source.appending(path: "C.mid"))
        await library.refreshFolder()
        XCTAssertEqual(library.folderSongs.count, 3)
        XCTAssertEqual(changes, 0)
        try midi(64).write(to: a)
        await library.refreshFolder()
        XCTAssertEqual(library.current.id, chosen)
        XCTAssertEqual(library.current.score.steps.first?.notes.first?.pitch, 64)
        XCTAssertEqual(library.bookmark, mark)
        XCTAssertEqual(changes, 1)
        let renamed = source.appending(path: "Renamed.mid")
        try FileManager.default.moveItem(at: a, to: renamed)
        await library.refreshFolder()
        XCTAssertEqual(library.current.sourcePath, "Renamed.mid")
        XCTAssertEqual(library.current.id, chosen)
        XCTAssertEqual(changes, 1)
        try Data([0]).write(to: renamed)
        await library.refreshFolder()
        XCTAssertEqual(library.current.score.steps.first?.notes.first?.pitch, 64)
        XCTAssertTrue(library.folderStatus?.contains("Renamed.mid") == true)
        try FileManager.default.removeItem(at: renamed)
        await library.refreshFolder()
        XCTAssertEqual(library.current.id, SongLibrary.bundled[0].id)
        XCTAssertEqual(library.folderSongRevision, 2)
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(library.entries.map(\.id), [manual])
        library.disconnectFolder()
        XCTAssertTrue(library.folderSongs.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
        XCTAssertNil(SongLibrary(storageURL: archive).folderName)
    }

    @MainActor
    func testLegacyArchiveAndOfflineFolderCanReopenAndReconnect() async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let source = parent.appending(path: "Inbox")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let archive = parent.appending(path: "library.json")
        let manual = UUID()
        let json = #"{"entries":[{"id":"\#(manual)","score":{"title":"Legacy piece","subtitle":"Imported MIDI","bpm":80,"steps":[]}}],"selected":"\#(manual)","marks":[]}"#
        try Data(json.utf8).write(to: archive)
        let library = SongLibrary(storageURL: archive)
        XCTAssertEqual(library.selected, manual)
        try midi(62).write(to: source.appending(path: "One.mid"))
        await library.connectFolder(source)
        let id = try XCTUnwrap(library.folderSongs.first?.id)
        library.select(id)
        library.remember(Bookmark(settings: PracticeSettings(hands: .right), index: 0))
        let reopened = SongLibrary(storageURL: archive)
        XCTAssertEqual(reopened.current.id, id)
        await reopened.connectFolder(source)
        XCTAssertEqual(reopened.current.id, id)
        XCTAssertEqual(reopened.bookmark?.settings.hands, .right)
        try FileManager.default.removeItem(at: source)
        await reopened.refreshFolder()
        XCTAssertEqual(reopened.current.score.steps.first?.notes.first?.pitch, 62)
        XCTAssertTrue(reopened.folderStatus?.contains("saved") == true)
        XCTAssertEqual(SongLibrary(storageURL: archive).folderSongs.first?.id, id)
    }
}
