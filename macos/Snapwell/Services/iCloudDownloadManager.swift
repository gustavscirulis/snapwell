import Foundation

/// Tracks progress for the selected download categories and always retains the sync index.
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
        totalFiles = 0
        downloadedFiles = 0

        let storage = MediaStorageService.shared
        let dirs = retainedDirectories(storage)
        let files = [storage.baseURL.appendingPathComponent("spaces.json")]

        pollTask = Task {
            let evictedURLs = await Self.evictedFiles(in: dirs, including: files)
            guard !Task.isCancelled else { return }
            totalFiles = evictedURLs.count
            let requester = DownloadRequester.shared
            let thumbnails = evictedURLs.filter { $0.deletingLastPathComponent().path == storage.thumbnailDir.path }
            let originals = evictedURLs.filter { $0.deletingLastPathComponent().path == storage.mediaDir.path }
            let index = Set(evictedURLs).subtracting(thumbnails).subtracting(originals)
            for url in index { requester.requestDownload(for: url) }
            requester.enqueueDownloads(thumbnails, kind: .thumbnail)
            requester.enqueueDownloads(originals, kind: .original)

            while downloadedFiles < totalFiles {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                let remaining = await Self.evictedFiles(in: dirs, including: files)
                guard !Task.isCancelled else { return }
                downloadedFiles = max(0, totalFiles - remaining.count)
            }
            isDownloading = false
        }
    }

    private nonisolated static func evictedFiles(in directories: [URL], including files: [URL]) async -> [URL] {
        await Task.detached(priority: .utility) {
            findEvictedFiles(in: directories, including: files)
        }.value
    }

    /// Stop any in-progress download polling.
    func stop() {
        pollTask?.cancel()
        pollTask = nil
        isDownloading = false
    }

    private func retainedDirectories(_ storage: MediaStorageService) -> [URL] {
        var directories = [storage.metadataDir]
        if ICloudDownloadPreferences.keepsThumbnails { directories.append(storage.thumbnailDir) }
        if storage.keepsOriginalsDownloaded { directories.append(storage.mediaDir) }
        return directories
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
            let keepPreviews = ICloudDownloadPreferences.keepsThumbnails
            var pending: [URL] = []
            for thumbnail in thumbnails.values {
                switch thumbnail.state {
                case .downloaded:
                    availableIDs.insert(thumbnail.id)
                case .downloading:
                    if keepPreviews {
                        pending.append(thumbnail.url)
                    } else {
                        // A new remote preview can now be requested by an already visible card.
                        availableIDs.insert(thumbnail.id)
                    }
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
    private nonisolated static func findEvictedFiles(in directories: [URL], including files: [URL]) -> [URL] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey]
        var evicted = Set<URL>()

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
                        evicted.insert(file)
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
                            evicted.insert(realURL)
                        }
                    }
                }
            }
        }

        for file in files where ICloudFile.downloadState(of: file, isUsingiCloud: true) == .downloading {
            if !evicted.contains(file) {
                evicted.insert(file)
            }
        }

        return Array(evicted)
    }
}
