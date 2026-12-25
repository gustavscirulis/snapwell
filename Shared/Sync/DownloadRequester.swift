import Foundation

protocol DownloadRequesting: Sendable {
    func requestDownload(for url: URL)
    func enqueueDownloads(_ urls: [URL], kind: LibraryDownloadKind)
}

enum LibraryDownloadKind: Sendable {
    case thumbnail, original
}

enum ICloudDownloadPreferences {
    // Existing libraries already prefetch previews.
    static let keepThumbnailsKey = "keepThumbnailsLocal"
    static var keepsThumbnails: Bool { UserDefaults.standard.object(forKey: keepThumbnailsKey) as? Bool ?? true }
    static let keepFilesKey = "keepFilesLocal"
    static var keepsOriginals: Bool { UserDefaults.standard.bool(forKey: keepFilesKey) }
}

extension DownloadRequesting {
    func enqueueDownloads(_ urls: [URL], kind: LibraryDownloadKind) {
        for url in urls { requestDownload(for: url) }
    }
}

/// Thread-safe iCloud download requester. Repeated scans are intentionally cheap:
/// each canonical URL is submitted to Foundation at most once per cooldown window.
final class DownloadRequester: DownloadRequesting, @unchecked Sendable {
    static let shared = DownloadRequester()

    private let lock = NSLock()
    private let cooldown: TimeInterval
    private let now: @Sendable () -> Date
    private let request: @Sendable (URL) -> Void
    private let cloudState: @Sendable (URL) -> DownloadState
    private let keepsThumbnails: @Sendable () -> Bool
    // A thumbnail can be visible in multiple grids or windows at once.
    private var visible: [URL: Int] = [:]
    private let keepsOriginals: @Sendable () -> Bool
    private var lastRequests: [URL: Date] = [:]
    private var thumbnails = Set<URL>()
    private var originals = Set<URL>()
    private struct BackgroundTransfer {
        let started: Date
        let kind: LibraryDownloadKind
    }

    private var activeBackground: [URL: BackgroundTransfer] = [:]
    private var foregroundCount = 0
    private var backgroundWorker: Task<Void, Never>?

    init(
        cooldown: TimeInterval = 60,
        now: @escaping @Sendable () -> Date = { Date() },
        cloudState: @escaping @Sendable (URL) -> DownloadState = { ICloudFile.downloadState(of: $0, isUsingiCloud: true) },
        keepsThumbnails: @escaping @Sendable () -> Bool = { ICloudDownloadPreferences.keepsThumbnails },
        keepsOriginals: @escaping @Sendable () -> Bool = { ICloudDownloadPreferences.keepsOriginals },
        request: @escaping @Sendable (URL) -> Void = { url in
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    ) {
        self.cooldown = cooldown
        self.now = now
        self.cloudState = cloudState
        self.keepsThumbnails = keepsThumbnails
        self.keepsOriginals = keepsOriginals
        self.request = request
    }

    func requestDownload(for url: URL) {
        requestDownload(for: url, force: false)
    }

    func requestDownload(for url: URL, force: Bool) {
        let canonicalURL = url.standardizedFileURL
        let requestDate = now()

        lock.lock()
        thumbnails.remove(canonicalURL)
        originals.remove(canonicalURL)
        if !force, let previous = lastRequests[canonicalURL],
           requestDate.timeIntervalSince(previous) < cooldown {
            lock.unlock()
            return
        }
        lastRequests[canonicalURL] = requestDate
        lock.unlock()

        request(canonicalURL)
    }

    func beginVisibleThumbnail(_ url: URL) {
        let key = url.standardizedFileURL
        lock.withLock {
            visible[key, default: 0] += 1
            thumbnails.insert(key)
            startWorkerIfNeeded()
        }
    }

    func endVisibleThumbnail(_ url: URL) {
        let key = url.standardizedFileURL
        lock.withLock {
            guard let count = visible[key] else { return }
            if count > 1 {
                visible[key] = count - 1
            } else {
                visible.removeValue(forKey: key)
                if !keepsThumbnails() { thumbnails.remove(key) }
            }
        }
    }

    func beginForegroundTransfer() {
        lock.withLock { foregroundCount += 1 }
    }

    func endForegroundTransfer() {
        lock.withLock { foregroundCount -= 1 }
    }

    func enqueueDownloads(_ urls: [URL], kind: LibraryDownloadKind) {
        guard !urls.isEmpty else { return }
        let canonicalURLs = urls.map(\.standardizedFileURL)
        lock.withLock {
            switch kind {
            case .thumbnail: thumbnails.formUnion(canonicalURLs)
            case .original: originals.formUnion(canonicalURLs)
            }
            startWorkerIfNeeded()
        }
    }

    /// Called only with the queue lock held.
    private func startWorkerIfNeeded() {
        guard backgroundWorker == nil else { return }
        backgroundWorker = Task.detached(priority: .utility) { [weak self] in
            await self?.runBackgroundDownloads()
        }
    }

    private func runBackgroundDownloads() async {
        while !Task.isCancelled {
            let active = lock.withLock { activeBackground }
            let finished = active.keys.filter { cloudState($0) != .downloading }
            let requestDate = now()

            let urls: [(URL, LibraryDownloadKind)]? = lock.withLock {
                for url in finished { activeBackground.removeValue(forKey: url) }
                // A failed or offline transfer must eventually give up its slot.
                for (url, transfer) in activeBackground where requestDate.timeIntervalSince(transfer.started) >= 20 {
                    activeBackground.removeValue(forKey: url)
                    // On-demand mode has no library rescan to retry a stalled visible preview.
                    if visible[url] != nil { thumbnails.insert(url) }
                }
                if !keepsOriginals() { originals.removeAll() }
                if !keepsThumbnails() { thumbnails.formIntersection(visible.keys) }
                if thumbnails.isEmpty && originals.isEmpty {
                    if !activeBackground.isEmpty { return [] }
                    backgroundWorker = nil
                    return nil
                }
                guard foregroundCount == 0 else { return [] }
                var urls: [(URL, LibraryDownloadKind)] = []
                var activeOriginals = activeBackground.values.count { $0.kind == .original }
                // Two additional slots let newly visible cells bypass slow background transfers.
                let freeSlots = max(0, 6 - activeBackground.count)
                func isEligible(_ url: URL) -> Bool {
                    if let previous = lastRequests[url] {
                        return requestDate.timeIntervalSince(previous) >= cooldown
                    }
                    return true
                }
                for _ in 0..<freeSlots {
                    if let preview = visible.keys.first(where: { thumbnails.contains($0) && isEligible($0) }) {
                        thumbnails.remove(preview)
                        urls.append((preview, .thumbnail))
                    } else if activeBackground.count + urls.count >= 4 {
                        break
                    } else if let preview = thumbnails.first(where: isEligible) {
                        thumbnails.remove(preview)
                        urls.append((preview, .thumbnail))
                    } else if activeOriginals < 2, let original = originals.first(where: isEligible) {
                        // Keep slots available for newly discovered thumbnails.
                        activeOriginals += 1
                        originals.remove(original)
                        urls.append((original, .original))
                    } else {
                        break
                    }
                }
                return urls
            }
            guard let urls else { return }
            for (url, kind) in urls where cloudState(url) == .downloading {
                let canSubmit = lock.withLock {
                    if kind == .thumbnail, visible[url] == nil, !keepsThumbnails() { return false }
                    if kind == .original, !keepsOriginals() { return false }
                    if foregroundCount > 0 {
                        // The item may have been promoted while the worker was checking its file status.
                        switch kind {
                        case .thumbnail: thumbnails.insert(url)
                        case .original: originals.insert(url)
                        }
                        return false
                    }
                    activeBackground[url] = BackgroundTransfer(started: requestDate, kind: kind)
                    return true
                }
                if canSubmit { requestDownload(for: url) }
            }
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
        }
    }
}
