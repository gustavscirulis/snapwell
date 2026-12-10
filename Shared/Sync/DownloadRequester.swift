import Foundation

protocol DownloadRequesting: Sendable {
    func requestDownload(for url: URL)
    func enqueueDownloads(_ urls: [URL], kind: LibraryDownloadKind)
}

enum LibraryDownloadKind: Sendable {
    case thumbnail, original
}

enum ICloudDownloadPreferences {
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
        now: @escaping @Sendable () -> Date = Date.init,
        cloudState: @escaping @Sendable (URL) -> DownloadState = { ICloudFile.downloadState(of: $0, isUsingiCloud: true) },
        keepsOriginals: @escaping @Sendable () -> Bool = { ICloudDownloadPreferences.keepsOriginals },
        request: @escaping @Sendable (URL) -> Void = { url in
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    ) {
        self.cooldown = cooldown
        self.now = now
        self.cloudState = cloudState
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
            if backgroundWorker == nil {
                backgroundWorker = Task.detached(priority: .utility) { [weak self] in
                    await self?.runBackgroundDownloads()
                }
            }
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
                activeBackground = activeBackground.filter { requestDate.timeIntervalSince($0.value.started) < 20 }
                if !keepsOriginals() { originals.removeAll() }
                if thumbnails.isEmpty && originals.isEmpty {
                    if !activeBackground.isEmpty { return [] }
                    backgroundWorker = nil
                    return nil
                }
                guard foregroundCount == 0 else { return [] }
                var urls: [(URL, LibraryDownloadKind)] = []
                var activeOriginals = activeBackground.values.count { $0.kind == .original }
                let freeSlots = max(0, 4 - activeBackground.count)
                func isEligible(_ url: URL) -> Bool {
                    if let previous = lastRequests[url] {
                        return requestDate.timeIntervalSince(previous) >= cooldown
                    }
                    return true
                }
                for _ in 0..<freeSlots {
                    if let preview = thumbnails.first(where: isEligible) {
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
