import Foundation

/// Scans for iCloud-evicted files and triggers downloads.
/// Uses URLResourceValues (the official iCloud API) to detect download status
/// rather than scanning for .icloud placeholder files, which isn't reliable.
@Observable
@MainActor
final class iCloudDownloadManager {
    static let shared = iCloudDownloadManager()

    private(set) var totalFiles = 0
    private(set) var downloadedFiles = 0
    private(set) var isDownloading = false

    private var pollTask: Task<Void, Never>?

    private init() {}

    /// Scan directories for not-downloaded files and trigger downloads for all of them.
    func downloadAll() {
        guard !isDownloading else { return }
        guard MediaStorageService.shared.isUsingiCloud else { return }

        isDownloading = true
        downloadedFiles = 0

        let storage = MediaStorageService.shared
        let dirs = [storage.thumbnailDir, storage.metadataDir, storage.mediaDir]
        let files = [storage.baseURL.appendingPathComponent("spaces.json")]

        let evictedURLs = findEvictedFiles(in: dirs, including: files)
        totalFiles = evictedURLs.count

        if evictedURLs.isEmpty {
            isDownloading = false
            return
        }

        let requester = DownloadRequester.shared
        let thumbnails = evictedURLs.filter { $0.deletingLastPathComponent().path == storage.thumbnailDir.path }
        let originals = evictedURLs.filter { $0.deletingLastPathComponent().path == storage.mediaDir.path }
        let index = Set(evictedURLs).subtracting(thumbnails).subtracting(originals)
        for url in index { requester.requestDownload(for: url) }
        requester.enqueueDownloads(thumbnails, kind: .thumbnail)
        requester.enqueueDownloads(originals, kind: .original)

        // Poll until all downloads complete
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }

                let remaining = findEvictedFiles(in: dirs, including: files)
                downloadedFiles = totalFiles - remaining.count

                if remaining.isEmpty {
                    break
                }
            }
            isDownloading = false
        }
    }

    /// Stop any in-progress download polling.
    func stop() {
        pollTask?.cancel()
        pollTask = nil
        isDownloading = false
    }

    /// Check how many files are currently evicted (for display without triggering downloads).
    func countEvicted() -> Int {
        guard MediaStorageService.shared.isUsingiCloud else { return 0 }
        let storage = MediaStorageService.shared
        return findEvictedFiles(
            in: [storage.mediaDir, storage.thumbnailDir, storage.metadataDir],
            including: [storage.baseURL.appendingPathComponent("spaces.json")]
        ).count
    }

    /// Metadata and spaces form the sync index and must always be local, even
    /// when the user has not opted to retain full-resolution media.
    func ensureIndexDownloaded(
        storage: MediaStorageService = .shared,
        downloadRequester: any DownloadRequesting = DownloadRequester.shared
    ) {
        guard storage.isUsingiCloud else { return }

        let metadata = ContainerScanner.scanMetadata(
            storage.metadataDir,
            isUsingiCloud: true
        ) ?? [:]
        for file in metadata.values where file.state != .downloaded {
            downloadRequester.requestDownload(for: file.url)
        }

        let spacesURL = storage.baseURL.appendingPathComponent("spaces.json")
        if ICloudFile.downloadState(of: spacesURL, isUsingiCloud: true) == .downloading {
            downloadRequester.requestDownload(for: spacesURL)
        }
    }

    /// Submit library thumbnails without waiting for transfers or decoding images.
    nonisolated func prefetchThumbnails(
        storage: MediaStorageService,
        downloadRequester: any DownloadRequesting
    ) async -> (availableIDs: Set<String>, hasPending: Bool)? {
        guard storage.isUsingiCloud else { return nil }
        return await Task.detached(priority: .utility) { () -> (availableIDs: Set<String>, hasPending: Bool)? in
            guard let thumbnails = ContainerScanner.scanThumbnails(storage.thumbnailDir) else { return nil }
            var availableIDs = Set<String>()
            var pending: [URL] = []
            for thumbnail in thumbnails.values {
                switch thumbnail.state {
                case .downloaded:
                    availableIDs.insert(thumbnail.id)
                case .downloading:
                    pending.append(thumbnail.url)
                case .notPresent:
                    break
                }
            }
            downloadRequester.enqueueDownloads(pending, kind: .thumbnail)
            return (availableIDs, !pending.isEmpty)
        }.value
    }

    // MARK: - Private

    /// Find files that are not downloaded locally using URLResourceValues.
    /// Checks both real files (ubiquitousItemDownloadingStatus) and .icloud placeholders.
    private nonisolated func findEvictedFiles(in directories: [URL], including files: [URL]) -> [URL] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey]
        var evicted: [URL] = []

        for dir in directories {
            // Check real files that exist but aren't fully downloaded
            if let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: Array(keys),
                options: .skipsHiddenFiles
            ) {
                for file in files {
                    guard let values = try? file.resourceValues(forKeys: keys) else { continue }
                    if values.isUbiquitousItem == true,
                       values.ubiquitousItemDownloadingStatus != URLUbiquitousItemDownloadingStatus.current {
                        evicted.append(file)
                    }
                }
            }

            // Also check .icloud placeholder files (hidden, start with ".")
            if let allFiles = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: []
            ) {
                for file in allFiles {
                    let name = file.lastPathComponent
                    if name.hasPrefix(".") && name.hasSuffix(".icloud") {
                        // Parse real filename from placeholder: ".originalName.icloud" → "originalName"
                        let realName = String(name.dropFirst().dropLast(".icloud".count))
                        let realURL = dir.appendingPathComponent(realName)
                        if !evicted.contains(realURL) {
                            evicted.append(realURL)
                        }
                    }
                }
            }
        }

        for file in files where ICloudFile.downloadState(of: file, isUsingiCloud: true) == .downloading {
            if !evicted.contains(file) {
                evicted.append(file)
            }
        }

        return evicted
    }
}
