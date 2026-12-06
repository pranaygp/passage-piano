import CryptoKit
import Foundation

/// Reads the immediate contents of the directory granted by the Files picker.
enum MIDIFolder {
    struct Scan: Sendable {
        let name: String
        let identity: String
        let renewedBookmark: Data?
        let files: [File]
    }

    struct File: Sendable {
        let path: String
        let state: FileState
    }

    enum FileState: Sendable {
        case loaded(score: PracticeScore, digest: String)
        case unchanged
        case downloading
        case unavailable(String)
    }

    static func bookmark(for url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try makeBookmark(url)
    }

    private static func makeBookmark(_ url: URL) throws -> Data {
        // iOS includes the document picker's grant. The explicit .withSecurityScope option is macOS-only.
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func resolve(_ bookmark: Data) throws -> (url: URL, stale: Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutImplicitStartAccessing],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        return (url, stale)
    }

    /// A scan is authoritative only when directory enumeration succeeds. Each visible song has a result,
    /// including files whose contents are temporarily unavailable or invalid.
    static func scan(bookmark: Data, knownDigests: [String: String]) async throws -> Scan {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let (folder, stale) = try resolve(bookmark)
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

            let (identity, children) = try read(folder, using: coordinator) { directory in
                let items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                return (folderIdentity(directory), items)
            }
            let renewed = stale ? try makeBookmark(folder) : nil
            // Older iCloud versions expose .Title.mid.icloud until the file arrives. During a transition
            // both names may be listed. Prefer the materialized file under its original name.
            var candidates = [String: URL]()
            for url in children {
                guard let name = midiName(url) else { continue }
                if candidates[name] == nil || name == url.lastPathComponent { candidates[name] = url }
            }
            var files = [File]()
            for path in candidates.keys.sorted() {
                try Task.checkCancellation()
                guard let url = candidates[path] else { continue }
                do {
                    if let state = try fileState(url, path: path, knownDigest: knownDigests[path], using: coordinator) {
                        files.append(File(path: path, state: state))
                    }
                } catch {
                    try Task.checkCancellation()
                    files.append(File(path: path, state: .unavailable(error.localizedDescription)))
                }
            }
            try Task.checkCancellation()
            return Scan(name: folder.lastPathComponent, identity: identity, renewedBookmark: renewed, files: files)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
            coordinator.cancel()
        }
    }

    private static func folderIdentity(_ url: URL) -> String {
        // File resource identifiers are explicitly not persistent across reboot.
        if let volume = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
           let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let inode = attributes[.systemFileNumber] as? NSNumber {
            return "volume:\(volume)/file:\(inode)"
        }
        return "path:\(url.standardizedFileURL.path)"
    }

    private static func midiName(_ url: URL) -> String? {
        var name = url.lastPathComponent
        if name.hasPrefix("."), name.lowercased().hasSuffix(".icloud") {
            name = String(name.dropFirst().dropLast(".icloud".count))
        }
        guard !name.hasPrefix("."), ["mid", "midi"].contains((name as NSString).pathExtension.lowercased()) else { return nil }
        return name
    }

    private static let metadataKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey,
        .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey
    ]
    private static let sizeLimit = 16 * 1024 * 1024

    private static func fileState(_ url: URL, path: String, knownDigest: String?,
                                  using coordinator: NSFileCoordinator) throws -> FileState? {
        if url.lastPathComponent != path {
            let target = url.deletingLastPathComponent().appendingPathComponent(path)
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: target)
            } catch {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            return .downloading
        }
        let info = try read(url, using: coordinator, options: [.withoutChanges, .immediatelyAvailableMetadataOnly]) {
            try $0.resourceValues(forKeys: metadataKeys)
        }
        guard info.isDirectory != true, info.isSymbolicLink != true else { return nil }
        if let status = info.ubiquitousItemDownloadingStatus, status != .current {
            if info.ubiquitousItemIsDownloading != true {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            return .downloading
        }
        guard info.isRegularFile != false else { return nil }
        guard (info.fileSize ?? 0) <= sizeLimit else { throw MIDIFile.ImportError.tooLarge }
        let data = try read(url, using: coordinator) { coordinatedURL in
            // The item may have been replaced between the metadata and the content reads.
            let current = try coordinatedURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard current.isRegularFile != false, current.isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
            guard (current.fileSize ?? 0) <= sizeLimit else { throw MIDIFile.ImportError.tooLarge }
            let handle = try FileHandle(forReadingFrom: coordinatedURL)
            defer { try? handle.close() }
            var bytes = Data()
            while bytes.count <= sizeLimit {
                try Task.checkCancellation()
                let count = min(64 * 1024, sizeLimit + 1 - bytes.count)
                guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { return bytes }
                bytes.append(chunk)
            }
            throw MIDIFile.ImportError.tooLarge
        }
        try Task.checkCancellation()
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if digest == knownDigest { return .unchanged }
        return .loaded(score: try MIDIFile.read(data: data, title: path), digest: digest)
    }

    private static func read<Value>(_ url: URL, using coordinator: NSFileCoordinator,
                                    options: NSFileCoordinator.ReadingOptions = .withoutChanges,
                                    _ body: (URL) throws -> Value) throws -> Value {
        var result: Result<Value, Error>?
        var error: NSError?
        coordinator.coordinate(readingItemAt: url, options: options, error: &error) { safeURL in
            result = Result { try body(safeURL) }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    /// Keep this token only while the app is foregrounded. The callback runs on the presenter's queue.
    static func observe(bookmark: Data, onChange: @escaping @Sendable () -> Void) throws -> Observation {
        let (folder, _) = try resolve(bookmark)
        return Observation(folder: folder, onChange: onChange)
    }

    final class Observation: @unchecked Sendable {
        private let lock = NSLock()
        private var registration: (presenter: FolderPresenter, scopedURL: URL?)?

        fileprivate init(folder: URL, onChange: @escaping @Sendable () -> Void) {
            let scoped = folder.startAccessingSecurityScopedResource()
            let presenter = FolderPresenter(folder: folder, onChange: onChange)
            registration = (presenter, scoped ? folder : nil)
            NSFileCoordinator.addFilePresenter(presenter)
        }

        func stop() {
            let active = lock.withLock {
                defer { registration = nil }
                return registration
            }
            if let active {
                NSFileCoordinator.removeFilePresenter(active.presenter)
                active.scopedURL?.stopAccessingSecurityScopedResource()
            }
        }

        deinit { stop() }
    }

    private final class FolderPresenter: NSObject, NSFilePresenter {
        private let lock = NSLock()
        private var folder: URL
        private let onChange: @Sendable () -> Void
        let presentedItemOperationQueue: OperationQueue = {
            let queue = OperationQueue()
            queue.name = "Passage MIDI folder"
            queue.maxConcurrentOperationCount = 1
            return queue
        }()

        init(folder: URL, onChange: @escaping @Sendable () -> Void) {
            self.folder = folder
            self.onChange = onChange
        }

        var presentedItemURL: URL? { lock.withLock { folder } }
        func presentedItemDidMove(to newURL: URL) {
            lock.withLock { folder = newURL }
            onChange()
        }
        func presentedItemDidChange() { onChange() }
        func presentedSubitemDidAppear(at url: URL) { onChange() }
        func presentedSubitemDidChange(at url: URL) { onChange() }
        func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onChange() }
        func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping @Sendable (Error?) -> Void) {
            completionHandler(nil)
            onChange()
        }
        func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable (Error?) -> Void) {
            completionHandler(nil)
            onChange()
        }
    }
}
