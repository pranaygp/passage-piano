import Foundation

struct FolderSong: Codable, Equatable, Sendable {
    let id: UUID
    let path: String
    let digest: String
    let score: PracticeScore

    var entry: LibraryEntry { LibraryEntry(id: id, score: score, sourcePath: path) }
}

struct FolderCache: Codable, Equatable, Sendable {
    let identity: String
    let name: String
    let bookmark: Data
    let songs: [FolderSong]

    init(scan: MIDIFolder.Scan, bookmark: Data, previous: FolderCache?) {
        identity = scan.identity
        name = scan.name
        self.bookmark = scan.renewedBookmark ?? bookmark
        let oldSongs = previous?.identity == scan.identity ? previous?.songs ?? [] : []
        let oldByPath = Dictionary(oldSongs.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let present = Set(scan.files.map(\.path))
        let removedByDigest = Dictionary(grouping: oldSongs.filter { !present.contains($0.path) }, by: \.digest)
        let addedDigests = scan.files.compactMap { file -> String? in
            guard oldByPath[file.path] == nil, case let .loaded(_, digest) = file.state else { return nil }
            return digest
        }
        let addedByDigest = Dictionary(grouping: addedDigests, by: { $0 })
        songs = scan.files.compactMap { file -> FolderSong? in
            let old = oldByPath[file.path]
            switch file.state {
            case let .loaded(score, digest):
                var id = old?.id
                // A lone disappeared file with identical bytes is a rename. Copies keep distinct IDs.
                if id == nil, removedByDigest[digest]?.count == 1, addedByDigest[digest]?.count == 1 {
                    id = removedByDigest[digest]?.first?.id
                }
                return FolderSong(id: id ?? UUID(), path: file.path, digest: digest, score: score)
            case .unchanged, .downloading, .unavailable:
                return old
            }
        }.sorted { first, second in
            let order = first.path.localizedStandardCompare(second.path)
            return order == .orderedSame ? first.path < second.path : order == .orderedAscending
        }
    }

    var digests: [String: String] { Dictionary(songs.map { ($0.path, $0.digest) }, uniquingKeysWith: { first, _ in first }) }

    func status(for scan: MIDIFolder.Scan) -> (message: String, downloading: Bool) {
        var downloading = 0
        var issues = [String]()
        for file in scan.files {
            switch file.state {
            case .downloading: downloading += 1
            case let .unavailable(reason): issues.append("\(file.path) — \(reason)")
            default: break
            }
        }
        var parts = [songs.count == 1 ? "1 song available." : "\(songs.count) songs available."]
        if scan.files.isEmpty { parts = ["No MIDI files in this folder."] }
        if downloading > 0 { parts.append("Downloading \(downloading) \(downloading == 1 ? "file" : "files").") }
        if !issues.isEmpty {
            parts.append("Couldn’t update \(issues.count) \(issues.count == 1 ? "file" : "files").")
            parts.append(contentsOf: issues.prefix(2))
        }
        return (parts.joined(separator: " "), downloading > 0)
    }

    /// Serialize larger scores off the main actor. The library only installs this file if the request is still current.
    func stage(beside destination: URL) throws -> URL {
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appending(path: ".\(UUID().uuidString).tmp")
        do {
            try JSONEncoder().encode(self).write(to: staged, options: .atomic)
            return staged
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }
}
