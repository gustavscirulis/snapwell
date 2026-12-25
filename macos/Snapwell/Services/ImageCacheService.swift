import AppKit

enum ThumbnailLoadState: Sendable {
    case loaded(NSImage)
    case downloading
    case onlineOnly
    case unavailable
}

/// In-memory thumbnail cache to avoid repeated disk reads.
/// Uses NSCache which automatically evicts under memory pressure.
final class ImageCacheService: @unchecked Sendable {
    static let shared = ImageCacheService()

    private let cache = NSCache<NSString, NSImage>()
    private let storage: MediaStorageService
    private let downloadRequester: any DownloadRequesting

    init(
        storage: MediaStorageService = .shared,
        downloadRequester: any DownloadRequesting = DownloadRequester.shared
    ) {
        self.storage = storage
        self.downloadRequester = downloadRequester
        cache.countLimit = 1500
        cache.totalCostLimit = 200 * 1024 * 1024 // 200 MB
    }

    func image(forKey key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func setImage(_ image: NSImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString, cost: Self.memoryCost(of: image))
    }

    /// Bytes of the decoded bitmap, at four per pixel.
    static func memoryCost(of image: NSImage) -> Int {
        image.representations.map { $0.pixelsWide * $0.pixelsHigh * 4 }.max().flatMap { $0 > 0 ? $0 : nil } ?? 100_000
    }

    func removeImage(forKey key: String) {
        cache.removeObject(forKey: key as NSString)
    }

    func clearAll() {
        cache.removeAllObjects()
    }

    /// Speculative previews for adjacent items only use media already on disk.
    func loadLocalThumbnail(id: String, filename: String) async -> NSImage? {
        if case .loaded(let image) = await loadThumbnailState(id: id, filename: filename, requestCloudThumbnail: false) {
            return image
        }
        return nil
    }

    /// Grid waits use the visible queue. Only fullscreen requests jump the queue.
    func waitForThumbnail(
        id: String,
        filename: String,
        timeout: Duration = .seconds(120),
        pollInterval: Duration = .milliseconds(500),
        foreground: Bool = true
    ) async -> ThumbnailLoadState {
        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled {
            let state = await loadThumbnailState(id: id, filename: filename, allowOriginalFallback: false,
                                                 requestCloudThumbnail: foreground, foreground: foreground)
            let remaining = deadline - ContinuousClock.now
            guard case .downloading = state, remaining > .zero else { return state }
            do {
                try await Task.sleep(for: min(pollInterval, remaining))
            } catch {
                break
            }
        }
        return .unavailable
    }

    /// Fetches the shared thumbnail if needed. Previewing a grid or adjacent
    /// item only uses the original when it is already on disk.
    func loadThumbnailState(
        id: String,
        filename: String,
        allowOriginalFallback: Bool = true,
        requestCloudThumbnail: Bool = true,
        foreground: Bool = false
    ) async -> ThumbnailLoadState {
        if let cached = image(forKey: id) {
            return .loaded(cached)
        }

        let result: ThumbnailLoadState = await Task.detached(priority: .utility) { [storage, downloadRequester] in
            let thumbnailURL = storage.thumbnailURL(id: id)

            switch ICloudFile.downloadState(of: thumbnailURL, isUsingiCloud: storage.isUsingiCloud) {
            case .downloaded:
                if let thumbnail = NSImage(contentsOf: thumbnailURL) {
                    return .loaded(thumbnail.removingThumbnailFocusPadding())
                }
            case .downloading:
                if requestCloudThumbnail {
                    if foreground {
                        downloadRequester.requestDownload(for: thumbnailURL)
                    } else {
                        downloadRequester.enqueueDownloads([thumbnailURL], kind: .thumbnail)
                    }
                }
                return .downloading
            case .notPresent:
                break
            }

            guard allowOriginalFallback else { return .unavailable }
            let mediaURL = storage.mediaURL(filename: filename)
            switch storage.mediaDownloadState(filename: filename) {
            case .downloading:
                return .onlineOnly
            case .notPresent:
                return .unavailable
            case .downloaded:
                break
            }

            let original: NSImage?
            if SupportedMedia.isVideo(mediaURL.pathExtension) {
                original = try? await VideoFrameExtractor.extractPosterFrame(from: mediaURL)
            } else {
                original = NSImage(contentsOf: mediaURL)
            }
            guard let original else { return .unavailable }

            if let _ = try? ThumbnailService.generateThumbnail(from: original, id: id, storage: storage) {
                if let thumbnail = NSImage(contentsOf: thumbnailURL) {
                    return .loaded(thumbnail.removingThumbnailFocusPadding())
                }
            }

            if let thumbData = original.thumbnailData(maxWidth: 800, quality: 0.9) {
                if let thumbnail = NSImage(data: thumbData) {
                    return .loaded(thumbnail)
                }
            }
            return .unavailable
        }.value

        if case .loaded(let loaded) = result {
            setImage(loaded, forKey: id)
        }
        return result
    }
}
