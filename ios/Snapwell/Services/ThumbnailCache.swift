import UIKit
import ImageIO
import CryptoKit
import AVFoundation

extension Notification.Name {
    static let libraryThumbnailsAvailable = Notification.Name("libraryThumbnailsAvailable")
}

/// Actor-based concurrency limiter to replace DispatchSemaphore in async contexts.
private actor ConcurrencyLimiter {
    private let maxConcurrent: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrent: Int) { self.maxConcurrent = maxConcurrent }

    func acquire() async {
        if running < maxConcurrent {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        running -= 1
        if !waiters.isEmpty {
            running += 1
            waiters.removeFirst().resume()
        }
    }
}

class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let cache = NSCache<NSString, UIImage>()
    private let limiter = ConcurrencyLimiter(maxConcurrent: 4)
    private let diskWriteQueue = DispatchQueue(label: "co.snapwell.thumbnailcache.diskwrite", qos: .utility)
    private let diskCacheDir: URL
    private var memoryWarningObserver: NSObjectProtocol?

    private convenience init() {
        let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.init(diskCacheDir: cachesDir.appendingPathComponent("thumbnails-v3", isDirectory: true))
        let obsoleteCache = cachesDir.appendingPathComponent("thumbnails-v2", isDirectory: true)
        diskWriteQueue.async { try? FileManager.default.removeItem(at: obsoleteCache) }
    }

    init(diskCacheDir: URL) {
        cache.countLimit = 800
        cache.totalCostLimit = 150 * 1024 * 1024 // 150 MB

        self.diskCacheDir = diskCacheDir
        try? FileManager.default.createDirectory(at: diskCacheDir, withIntermediateDirectories: true)

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url.absoluteString as NSString)
    }

    /// A preview that is already in memory at this width.
    func cachedImage(for url: URL, targetPixelWidth: CGFloat) -> UIImage? {
        cache.object(forKey: cacheKey(for: url, targetPixelWidth: targetPixelWidth))
    }

    /// Try to load image immediately, downsampled to targetPixelWidth.
    /// Returns nil image if file needs iCloud download.
    /// `wasCached` is true if the image came from memory or disk cache (no generation needed).
    func loadImage(
        for url: URL, targetPixelWidth: CGFloat = 0, keepsOnDisk: Bool = true
    ) async -> (image: UIImage?, wasCached: Bool) {
        let key = cacheKey(for: url, targetPixelWidth: targetPixelWidth)

        if let cached = cache.object(forKey: key) {
            return (cached, true)
        }

        // Check disk cache
        let diskURL = targetPixelWidth > 0 && keepsOnDisk ? diskCacheURL(for: key) : nil
        if let diskURL, let diskImage = UIImage(contentsOfFile: diskURL.path) {
            let cost = Int(diskImage.size.width * diskImage.size.height * 4)
            cache.setObject(diskImage, forKey: key, cost: cost)
            return (diskImage, true)
        }

        let monitor = iCloudDownloadMonitor.shared
        guard monitor.isDownloaded(url) else { return (nil, false) }

        // A cell scrolled off-screen has already had its task cancelled; decoding anyway would
        // occupy one of the four slots for work nobody will display.
        if Task.isCancelled { return (nil, false) }

        // Throttle concurrent loads using structured concurrency
        await limiter.acquire()
        defer { Task { await limiter.release() } }

        if Task.isCancelled { return (nil, false) }

        if ["mp4", "mov", "m4v", "webm", "avi"].contains(url.pathExtension.lowercased()) {
            guard let thumbnail = generateVideoThumbnail(for: url) else {
                return (nil, false)
            }
            let cost = Int(thumbnail.size.width * thumbnail.size.height * 4)
            cache.setObject(thumbnail, forKey: key, cost: cost)
            if let diskURL { saveToDisk(image: thumbnail, at: diskURL) }
            return (thumbnail, false)
        }

        let image = downsampledImage(at: url, targetPixelWidth: targetPixelWidth)

        guard let image else {
            return (nil, false)
        }

        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key, cost: cost)
        if let diskURL { saveToDisk(image: image, at: diskURL) }
        return (image, false)
    }

    /// Fetch synced JPEGs when requested. An original can only supply a preview if already local.
    func loadPreview(
        thumbnail: URL?, localOriginal: URL?, targetPixelWidth: CGFloat,
        wait: Duration? = nil, foreground: Bool = false
    ) async -> UIImage? {
        if let thumbnail {
            if let cached = await loadImage(for: thumbnail, targetPixelWidth: targetPixelWidth).image { return cached }
        }
        if let localOriginal,
           let local = await loadImage(for: localOriginal, targetPixelWidth: targetPixelWidth).image {
            return local
        }
        if let thumbnail, let wait, !Task.isCancelled,
           iCloudDownloadMonitor.shared.state(of: thumbnail) == .downloading {
                await iCloudDownloadMonitor.shared.waitForDownload(
                    of: thumbnail, timeout: wait, kind: .thumbnail, foreground: foreground
                )
                if Task.isCancelled { return nil }
                if let downloaded = await loadImage(for: thumbnail, targetPixelWidth: targetPixelWidth).image { return downloaded }
        }
        return nil
    }

    func clear() {
        cache.removeAllObjects()
    }

    // MARK: - Disk Cache

    private func diskCacheURL(for key: NSString) -> URL {
        let hash = SHA256.hash(data: Data((key as String).utf8))
        let filename = hash.map { String(format: "%02x", $0) }.joined()
        return diskCacheDir.appendingPathComponent(filename + ".jpg")
    }

    private func saveToDisk(image: UIImage, at fileURL: URL) {
        diskWriteQueue.async {
            guard let data = image.jpegData(compressionQuality: 0.85) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    // MARK: - Private

    private func cacheKey(for url: URL, targetPixelWidth: CGFloat) -> NSString {
        if targetPixelWidth > 0 {
            return "\(url.absoluteString)@\(Int(targetPixelWidth))w" as NSString
        }
        return url.absoluteString as NSString
    }

    /// Decode an image downsampled to the target pixel width using ImageIO.
    /// Pass 0 for full resolution.
    private func downsampledImage(at url: URL, targetPixelWidth: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }

        var maxPixelSize: Int
        if targetPixelWidth > 0 {
            maxPixelSize = Int(targetPixelWidth)

            // kCGImageSourceThumbnailMaxPixelSize constrains the LARGEST dimension.
            // For portrait/tall images the largest dim is height, so the width ends up
            // much smaller than targetPixelWidth. Read actual dimensions and scale so
            // width meets the target (capped at 4x to bound memory for extreme aspect ratios).
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let pw = properties[kCGImagePropertyPixelWidth] as? CGFloat,
               let ph = properties[kCGImagePropertyPixelHeight] as? CGFloat,
               pw > 0, ph > pw {
                maxPixelSize = Int(targetPixelWidth * min(ph / pw, 4))
            }
        } else {
            maxPixelSize = 0
        }

        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]

        if maxPixelSize > 0 {
            options[kCGImageSourceThumbnailMaxPixelSize] = maxPixelSize
        }

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        return UIImage(cgImage: cgImage)
    }

    private func generateVideoThumbnail(for url: URL) -> UIImage? {
        let asset = AVAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 600, height: 600)

        do {
            let cgImage = try generator.copyCGImage(at: .zero, actualTime: nil)
            return UIImage(cgImage: cgImage)
        } catch {
            #if DEBUG
            print("[ThumbnailCache] Failed to generate video thumbnail: \(error)")
            #endif
            return nil
        }
    }
}
