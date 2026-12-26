import Foundation
import AppKit

final class MediaStorageService: Sendable {
    enum OriginalAccess {
        case fullscreen
        case other
    }

    enum TrashError: LocalizedError, Equatable {
        case missingFiles

        var errorDescription: String? {
            switch self {
            case .missingFiles: "The item's files could not be found. Refresh and try again."
            }
        }
    }

    static let shared = MediaStorageService()

    let baseURL: URL
    let mediaDir: URL       // images/ (named mediaDir to minimize call-site churn)
    let metadataDir: URL
    let thumbnailDir: URL
    let trashMediaDir: URL
    let trashMetadataDir: URL
    let trashThumbnailDir: URL
    /// Media dropped here is imported by `ImportQueue`.
    let queueDir: URL
    let isUsingiCloud: Bool
    private let keepFilesLocal: @Sendable () -> Bool
    var keepsOriginalsDownloaded: Bool { keepFilesLocal() }

    /// Create a storage service pointing at a custom base directory.
    /// Used by tests to isolate file operations in temp directories.
    init(
        baseURL: URL,
        isUsingiCloud: Bool = false,
        keepFilesLocal: @escaping @Sendable () -> Bool = { ICloudDownloadPreferences.keepsOriginals }
    ) {
        self.baseURL = baseURL
        self.isUsingiCloud = isUsingiCloud
        self.keepFilesLocal = keepFilesLocal
        mediaDir = baseURL.appendingPathComponent("images", isDirectory: true)
        metadataDir = baseURL.appendingPathComponent("metadata", isDirectory: true)
        thumbnailDir = baseURL.appendingPathComponent("thumbnails", isDirectory: true)
        trashMediaDir = baseURL.appendingPathComponent(".trash/images", isDirectory: true)
        trashMetadataDir = baseURL.appendingPathComponent(".trash/metadata", isDirectory: true)
        trashThumbnailDir = baseURL.appendingPathComponent(".trash/thumbnails", isDirectory: true)
        queueDir = baseURL.appendingPathComponent("queue", isDirectory: true)

        let fm = FileManager.default
        for dir in [baseURL, mediaDir, metadataDir, thumbnailDir, trashMediaDir, trashMetadataDir, trashThumbnailDir, queueDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private convenience init() {
        if AutomationEnvironment.isEnabled {
            self.init(baseURL: AutomationEnvironment.rootURL)
            return
        }
        let location = LibraryLocation.current()
        self.init(baseURL: location.url, isUsingiCloud: location.isICloud)
    }

    func saveMedia(data: Data, filename: String) throws -> URL {
        let url = mediaDir.appendingPathComponent(filename)
        try data.write(to: url)
        return url
    }

    func copyMedia(from sourceURL: URL, filename: String) throws -> URL {
        let destURL = mediaDir.appendingPathComponent(filename)
        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: sourceURL, to: destURL)
        return destURL
    }

    func saveThumbnail(data: Data, id: String) throws -> URL {
        let url = thumbnailDir.appendingPathComponent("\(id).jpg")
        try data.write(to: url)
        return url
    }

    func mediaURL(filename: String) -> URL {
        mediaDir.appendingPathComponent(filename)
    }

    func mediaDownloadState(filename: String) -> DownloadState {
        ICloudFile.downloadState(of: mediaURL(filename: filename), isUsingiCloud: isUsingiCloud)
    }

    /// Fetch an original for an action that needs the file itself.
    func localMediaURL(
        filename: String,
        access: OriginalAccess = .other,
        timeout: Duration = .seconds(120),
        retry: Bool = false,
        downloadRequester: any DownloadRequesting = DownloadRequester.shared
    ) async -> URL? {
        guard !Task.isCancelled else { return nil }
        let url = mediaURL(filename: filename)
        switch mediaDownloadState(filename: filename) {
        case .downloaded: return url
        case .notPresent: return nil
        case .downloading:
            guard access == .fullscreen || keepsOriginalsDownloaded else { return nil }
            if access == .fullscreen {
                if retry, let requester = downloadRequester as? DownloadRequester {
                    requester.requestDownload(for: url, force: true)
                } else {
                    downloadRequester.requestDownload(for: url)
                }
            } else {
                downloadRequester.enqueueDownloads([url], kind: .original)
            }
        }

        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled {
            if mediaDownloadState(filename: filename) == .downloaded {
                NotificationCenter.default.post(
                    name: .originalDownloaded, object: self,
                    userInfo: ["itemId": url.deletingPathExtension().lastPathComponent]
                )
                return url
            }
            guard ContinuousClock.now < deadline else { return nil }
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return nil
            }
        }
        return nil
    }

    func thumbnailURL(id: String) -> URL {
        thumbnailDir.appendingPathComponent("\(id).jpg")
    }

    func deleteMedia(filename: String) throws {
        let url = mediaDir.appendingPathComponent(filename)
        try FileManager.default.removeItem(at: url)
    }

    func deleteThumbnail(id: String) throws {
        let url = thumbnailDir.appendingPathComponent("\(id).jpg")
        try FileManager.default.removeItem(at: url)
    }

    func mediaExists(filename: String) -> Bool {
        FileManager.default.fileExists(atPath: mediaDir.appendingPathComponent(filename).path)
    }

    func thumbnailExists(id: String) -> Bool {
        FileManager.default.fileExists(atPath: thumbnailDir.appendingPathComponent("\(id).jpg").path)
    }

    // MARK: - Trash

    /// Moves an item's files to `.trash/`, including files that are only in iCloud.
    func moveToTrash(filename: String, id: String) throws {
        let fm = FileManager.default
        guard ICloudFile.entryURL(for: mediaDir.appendingPathComponent(filename)) != nil else {
            throw TrashError.missingFiles
        }

        // Track which files we've moved so we can roll back on failure
        var movedPairs: [(src: URL, dst: URL)] = []

        func moveFile(from file: URL, to destination: URL) throws {
            guard let src = ICloudFile.entryURL(for: file) else { return }
            while let existing = ICloudFile.entryURL(for: destination) { try fm.removeItem(at: existing) }
            let dst = destination.deletingLastPathComponent().appendingPathComponent(src.lastPathComponent)
            try fm.moveItem(at: src, to: dst)
            movedPairs.append((src: src, dst: dst))
        }

        func rollback() {
            for pair in movedPairs.reversed() {
                try? fm.moveItem(at: pair.dst, to: pair.src)
            }
        }

        do {
            try moveFile(from: mediaDir.appendingPathComponent(filename),
                         to: trashMediaDir.appendingPathComponent(filename))
            try moveFile(from: metadataDir.appendingPathComponent("\(id).json"),
                         to: trashMetadataDir.appendingPathComponent("\(id).json"))
            try moveFile(from: thumbnailDir.appendingPathComponent("\(id).jpg"),
                         to: trashThumbnailDir.appendingPathComponent("\(id).jpg"))
        } catch {
            rollback()
            throw error
        }
    }

    func restoreFromTrash(filename: String, id: String) throws {
        let fm = FileManager.default
        let trashedMedia = trashMediaDir.appendingPathComponent(filename)
        guard ICloudFile.entryURL(for: trashedMedia) != nil else {
            throw CocoaError(.fileNoSuchFile)
        }

        var movedPairs: [(src: URL, dst: URL)] = []

        func moveFile(from file: URL, to destination: URL) throws {
            guard let src = ICloudFile.entryURL(for: file) else { return }
            let dst = destination.deletingLastPathComponent().appendingPathComponent(src.lastPathComponent)
            try fm.moveItem(at: src, to: dst)
            movedPairs.append((src: src, dst: dst))
        }

        func rollback() {
            for pair in movedPairs.reversed() {
                try? fm.moveItem(at: pair.dst, to: pair.src)
            }
        }

        do {
            try moveFile(from: trashedMedia,
                         to: mediaDir.appendingPathComponent(filename))
            try moveFile(from: trashMetadataDir.appendingPathComponent("\(id).json"),
                         to: metadataDir.appendingPathComponent("\(id).json"))
            try moveFile(from: trashThumbnailDir.appendingPathComponent("\(id).jpg"),
                         to: thumbnailDir.appendingPathComponent("\(id).jpg"))
        } catch {
            rollback()
            throw error
        }
    }

    func emptyTrash() {
        let fm = FileManager.default
        for dir in [trashMediaDir, trashMetadataDir, trashThumbnailDir] {
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                if dir == trashMediaDir, !removeComments(ofTrashed: files) { return }
                for file in files { try? fm.removeItem(at: file) }
            }
        }
    }

    /// Deletes files that were moved to trash longer ago than the interval. Moving a file keeps
    /// its modification date, so age comes from when it was added to the trash directory.
    func emptyOldTrash(olderThan interval: TimeInterval = 30 * 24 * 3600) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-interval)

        for dir in [trashMediaDir, trashMetadataDir, trashThumbnailDir] {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.addedToDirectoryDateKey]) else { continue }
            let expired = files.filter { file in
                guard let trashed = try? file.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
                else { return false }
                return trashed < cutoff
            }
            if dir == trashMediaDir, !removeComments(ofTrashed: expired) { return }
            for file in expired { try? fm.removeItem(at: file) }
        }
    }

    private func removeComments(ofTrashed files: [URL]) -> Bool {
        ImageCommentFiles(root: baseURL, isUsingiCloud: isUsingiCloud)
            .removeComments(ofItems: ImageCommentFiles.itemIds(ofTrashed: files))
    }
}

extension Notification.Name {
    static let originalDownloaded = Notification.Name("originalDownloaded")
    static let thumbnailsRegenerated = Notification.Name("thumbnailsRegenerated")
}
