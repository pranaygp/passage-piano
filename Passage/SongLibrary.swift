import Foundation
import Combine

struct LibraryEntry: Identifiable, Codable {
    let id: UUID
    let score: PracticeScore
    var sourcePath: String? = nil

    @MainActor var credit: String {
        switch id {
        case SongLibrary.minuteWaltzID: "Frédéric Chopin · Op. 64, No. 1"
        default: sourcePath ?? score.subtitle
        }
    }
}

@MainActor
final class SongLibrary: ObservableObject {
    static let demoID = UUID(uuidString: "F0702B62-0738-4AE3-91A7-079EC83DB39D")!
    static let minuteWaltzID = UUID(uuidString: "F891E8D6-241E-439D-AE76-8E9CA17536E3")!
    static let minuteWaltzURL = Bundle.main.url(forResource: "Minute Waltz - Frederic Chopin", withExtension: "mid")
    static let bundled: [LibraryEntry] = {
        let study = LibraryEntry(id: demoID, score: .demo)
        guard let url = minuteWaltzURL, let data = try? Data(contentsOf: url),
              let score = try? MIDIFile.read(data: data, title: "Valse du petit chien (Minute Waltz)") else {
            return [study]
        }
        return [LibraryEntry(id: minuteWaltzID, score: score), study]
    }()

    @Published private(set) var entries: [LibraryEntry] = []
    @Published private(set) var selected: UUID = demoID
    @Published var error: String?
    @Published private(set) var folderStatus: String?
    @Published private(set) var isFolderSyncing = false
    @Published private(set) var folderSongRevision = 0
    @Published private var folder: FolderCache?
    var willChangeCurrentFolderSong: (() -> Void)?

    private var folderRequest = UUID()
    private var folderActive = false
    private var folderObservation: MIDIFolder.Observation?
    private var scheduledRefresh: Task<Void, Never>?
    private var folderRead: Task<MIDIFolder.Scan, Error>?
    private var refreshRequested = false
    private var downloadRetryDelay = 2
    private let file: URL
    private var marks: [UUID: Bookmark] = [:]
    @Published private var savedSections: [UUID: [SavedPracticeSection]] = [:]
    private var practiceSaveFailed = false
    private static let repertoireVersion = 2

    private struct Archive: Codable {
        var entries: [LibraryEntry]
        var selected: UUID
        var marks: [UUID: Bookmark]
    }

    private var practiceFile: URL { file.deletingLastPathComponent().appending(path: "practice.json") }
    private var folderFile: URL { file.deletingLastPathComponent().appending(path: "midi-folder.json") }

    private struct PracticeState: Codable {
        let selected: UUID
        let marks: [UUID: Bookmark]
        var repertoireVersion: Int?
        var sections: [UUID: [SavedPracticeSection]]?
    }

    private static var defaultStorageURL: URL {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["PASSAGE_UI_TEST_LIBRARY"], let id = UUID(uuidString: value) {
            return FileManager.default.temporaryDirectory.appending(path: "PassageUITests/\(id.uuidString)/library.json")
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "Passage/library.json")
    }

    init(storageURL: URL? = nil) {
        file = storageURL ?? Self.defaultStorageURL
        selected = Self.bundled[0].id
        if FileManager.default.fileExists(atPath: folderFile.path) {
            do {
                folder = try JSONDecoder().decode(FolderCache.self, from: Data(contentsOf: folderFile))
                folderStatus = "Showing \(folderSongs.count) saved \(folderSongs.count == 1 ? "song" : "songs")."
            } catch { folderStatus = "Choose the folder again to reconnect. \(error.localizedDescription)" }
        }
        var savedVersion: Int?
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: file))
                entries = archive.entries
                selected = archive.selected
                marks = archive.marks
            }
            if FileManager.default.fileExists(atPath: practiceFile.path) {
                let state = try JSONDecoder().decode(PracticeState.self, from: Data(contentsOf: practiceFile))
                selected = state.selected
                marks = state.marks
                savedVersion = state.repertoireVersion
                savedSections = state.sections ?? [:]
            }
            #if DEBUG
            if ProcessInfo.processInfo.environment["PASSAGE_UI_TEST_DEMO"] == "1", savedVersion == nil {
                selected = Self.demoID
            }
            #endif
            let needsMigration = (savedVersion ?? 0) < Self.repertoireVersion
            if needsMigration { migrateMinuteWaltzBookmark() }
            let selectionMissing = !songs.contains { $0.id == selected }
            if selectionMissing { selected = Self.bundled[0].id }
            if needsMigration || selectionMissing { savePractice() }
        } catch { self.error = "Your saved library could not be opened. \(error.localizedDescription)" }
    }

    private func migrateMinuteWaltzBookmark() {
        guard let mark = marks[Self.minuteWaltzID], mark.settings.hands == .left,
              mark.index > 0 || mark.learnScore != nil || mark.tempoScore != nil || mark.listenBeat != nil,
              let score = Self.bundled.first(where: { $0.id == Self.minuteWaltzID })?.score else { return }
        // Repertoire version 2 restored seven left-hand attacks. Earlier cursors counted
        // only the old left-hand attacks inside the user's selected range.
        let added = Set([32, 33, 48, 49, 120, 121, 136].map { score.startBeat(ofBar: $0) + 1 })
        var settings = mark.settings
        let range = score.normalizeRange(&settings, barCount: score.measureCount, writtenEnd: score.writtenEndBeat)
        let steps = score.steps(in: range).filter { $0.notes.contains { $0.hand == .left } }
        let oldPositions = steps.indices.filter { !added.contains(steps[$0].beat) }
        guard oldPositions.indices.contains(mark.index) else { return }
        marks[Self.minuteWaltzID] = Bookmark(settings: mark.settings, index: oldPositions[mark.index],
                                             learnScore: mark.learnScore, tempoScore: mark.tempoScore,
                                             listenBeat: mark.listenBeat, paceState: mark.paceState)
    }

    var folderName: String? { folder?.name }
    var folderSongs: [LibraryEntry] { folder?.songs.map(\.entry) ?? [] }
    var songs: [LibraryEntry] { Self.bundled + entries + folderSongs }
    var current: LibraryEntry {
        Self.bundled.first { $0.id == selected } ?? entries.first { $0.id == selected }
            ?? folder?.songs.first { $0.id == selected }?.entry ?? Self.bundled[0]
    }
    var bookmark: Bookmark? { marks[selected] }

    func select(_ id: UUID) {
        guard songs.contains(where: { $0.id == id }) else { return }
        selected = id
        savePractice()
    }

    func add(_ score: PracticeScore) {
        let entry = LibraryEntry(id: UUID(), score: score)
        let updated = entries + [entry]
        let snapshot = Archive(entries: updated, selected: entry.id, marks: marks)
        guard write(snapshot, to: file) else { return }
        entries = updated
        select(entry.id)
    }

    func remember(_ mark: Bookmark) {
        guard mark != marks[selected] || practiceSaveFailed else { return }
        marks[selected] = mark
        savePractice()
    }

    func sections(for songID: UUID) -> [SavedPracticeSection] { savedSections[songID] ?? [] }

    @discardableResult
    func storeSection(_ section: SavedPracticeSection, for songID: UUID) -> Bool {
        guard selected == songID else { return false }
        var section = section
        section.name = section.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !section.name.isEmpty else { return false }
        var rows = sections(for: songID)
        if let index = rows.firstIndex(where: { $0.id == section.id }) { rows[index] = section }
        else { rows.append(section) }
        rows.sort { lhs, rhs in
            if lhs.bounds.firstBar != rhs.bounds.firstBar { return lhs.bounds.firstBar < rhs.bounds.firstBar }
            if lhs.bounds.startBeat != rhs.bounds.startBeat { return (lhs.bounds.startBeat ?? 0) < (rhs.bounds.startBeat ?? 0) }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return persistSections(rows, for: songID)
    }

    @discardableResult
    func deleteSection(_ id: UUID, for songID: UUID) -> Bool {
        guard selected == songID else { return false }
        return persistSections(sections(for: songID).filter { $0.id != id }, for: songID)
    }

    private func persistSections(_ rows: [SavedPracticeSection], for songID: UUID) -> Bool {
        var updated = savedSections
        updated[songID] = rows.isEmpty ? nil : rows
        guard savePractice(sections: updated) else { return false }
        savedSections = updated
        return true
    }

    @discardableResult
    private func savePractice(sections: [UUID: [SavedPracticeSection]]? = nil) -> Bool {
        let state = PracticeState(selected: selected, marks: marks, repertoireVersion: Self.repertoireVersion,
                                  sections: sections ?? savedSections)
        practiceSaveFailed = !write(state, to: practiceFile)
        return !practiceSaveFailed
    }

    private func write<T: Encodable>(_ value: T, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            return true
        } catch {
            self.error = "Your changes could not be saved. \(error.localizedDescription)"
            return false
        }
    }
}

extension SongLibrary {
    func setFolderActive(_ active: Bool) {
        guard active != folderActive else { return }
        folderActive = active
        if active {
            observeFolder()
            scheduleRefresh(after: 0)
        } else {
            scheduledRefresh?.cancel()
            scheduledRefresh = nil
            stopObservingFolder()
        }
    }

    func connectFolder(_ url: URL) async {
        do {
            let bookmark = try MIDIFolder.bookmark(for: url)
            await scanFolder(bookmark: bookmark, connecting: true)
        } catch {
            folderRequest = UUID()
            folderRead?.cancel()
            folderRead = nil
            refreshRequested = false
            isFolderSyncing = false
            folderStatus = "Couldn’t connect to the folder. \(error.localizedDescription)"
            scheduleRefresh(after: 45)
        }
    }

    func refreshFolder() async {
        guard let folder else { return }
        if isFolderSyncing { refreshRequested = true; return }
        await scanFolder(bookmark: folder.bookmark, connecting: false)
    }

    func disconnectFolder() {
        do {
            if FileManager.default.fileExists(atPath: folderFile.path) { try FileManager.default.removeItem(at: folderFile) }
        } catch {
            folderStatus = "Couldn’t disconnect the folder. \(error.localizedDescription)"
            return
        }
        folderRequest = UUID()
        folderRead?.cancel()
        folderRead = nil
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        refreshRequested = false
        isFolderSyncing = false
        stopObservingFolder()
        applyFolder(nil)
        folderStatus = nil
    }

    private func scanFolder(bookmark: Data, connecting: Bool) async {
        let request = UUID()
        folderRequest = request
        folderRead?.cancel()
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        isFolderSyncing = true
        let old = folder
        let digests = connecting ? [:] : old?.digests ?? [:]
        let read = Task { try await MIDIFolder.scan(bookmark: bookmark, knownDigests: digests) }
        folderRead = read
        var delay = 45
        defer {
            if request == folderRequest {
                folderRead = nil
                isFolderSyncing = false
                observeFolder()
                scheduleRefresh(after: refreshRequested ? 0 : delay)
                refreshRequested = false
            }
        }
        do {
            var scan = try await read.value
            var resolvedBookmark = bookmark
            guard request == folderRequest else { return }
            if !connecting, scan.identity != old?.identity, !digests.isEmpty {
                // A provider can redirect a bookmark. Never reuse another directory’s cached hashes.
                let renewed = scan.renewedBookmark ?? bookmark
                resolvedBookmark = renewed
                let reread = Task { try await MIDIFolder.scan(bookmark: renewed, knownDigests: [:]) }
                folderRead = reread
                scan = try await reread.value
                guard request == folderRequest else { return }
            }
            let updated = FolderCache(scan: scan, bookmark: resolvedBookmark, previous: old)
            if updated != old {
                let destination = folderFile
                let staged = try await Task.detached(priority: .utility) { try updated.stage(beside: destination) }.value
                defer { try? FileManager.default.removeItem(at: staged) }
                guard request == folderRequest else { return }
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
                } else { try FileManager.default.moveItem(at: staged, to: destination) }
                if old?.bookmark != updated.bookmark { stopObservingFolder() }
                applyFolder(updated)
            }
            let result = updated.status(for: scan)
            folderStatus = result.message
            if result.downloading {
                delay = downloadRetryDelay
                downloadRetryDelay = min(15, 2 * downloadRetryDelay)
            } else { downloadRetryDelay = 2 }
        } catch {
            guard request == folderRequest else { return }
            let cached = folder?.songs.count ?? 0
            let available = cached > 0 ? " Showing \(cached) saved \(cached == 1 ? "song" : "songs")." : ""
            folderStatus = "Couldn’t open the folder.\(available) \(error.localizedDescription) Choose the folder again to reconnect."
        }
    }

    private func applyFolder(_ updated: FolderCache?) {
        let currentSong = folder?.songs.first { $0.id == selected }
        let replacement = updated?.songs.first { $0.id == selected }
        let affectsCurrent = currentSong != nil && (replacement == nil ||
            (currentSong?.digest != replacement?.digest && currentSong?.score != replacement?.score))
        if affectsCurrent { willChangeCurrentFolderSong?() }
        let remaining = Set(updated?.songs.map(\.id) ?? [])
        let removed = (folder?.songs ?? []).map(\.id).filter { !remaining.contains($0) }
        folder = updated
        for id in removed {
            marks.removeValue(forKey: id)
            savedSections.removeValue(forKey: id)
        }
        if currentSong != nil, replacement == nil { selected = Self.bundled[0].id }
        if !removed.isEmpty { savePractice() }
        if affectsCurrent { folderSongRevision += 1 }
    }

    private func observeFolder() {
        guard folderActive, folderObservation == nil, let folder else { return }
        // The periodic foreground refresh also covers providers without file-presenter notifications.
        folderObservation = try? MIDIFolder.observe(bookmark: folder.bookmark) { [weak self] in
            Task { @MainActor in self?.scheduleRefresh(after: 1) }
        }
    }

    private func stopObservingFolder() {
        folderObservation?.stop()
        folderObservation = nil
    }

    private func scheduleRefresh(after seconds: Int) {
        guard folderActive, folder != nil else { return }
        scheduledRefresh?.cancel()
        scheduledRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.scheduledRefresh = nil
            await self.refreshFolder()
        }
    }
}
