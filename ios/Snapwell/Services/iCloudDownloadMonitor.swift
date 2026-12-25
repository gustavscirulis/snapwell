import Foundation

/// Submits a download through the shared queue and waits for a local file.
final class iCloudDownloadMonitor: Sendable {
    static let shared = iCloudDownloadMonitor()

    private init() {}

    func isDownloaded(_ url: URL) -> Bool {
        state(of: url) == .downloaded
    }

    func state(of url: URL) -> DownloadState {
        ICloudFile.downloadState(of: url.standardizedFileURL, isUsingiCloud: true)
    }

    func waitForDownload(
        of url: URL,
        timeout: Duration = .seconds(120),
        kind: LibraryDownloadKind = .original,
        foreground: Bool = false,
        retry: Bool = false
    ) async {
        guard !Task.isCancelled, state(of: url) == .downloading else { return }
        let visiblePreview = !foreground && kind == .thumbnail
        defer {
            if visiblePreview { DownloadRequester.shared.endVisibleThumbnail(url) }
        }
        if visiblePreview {
            DownloadRequester.shared.beginVisibleThumbnail(url)
        } else if foreground {
            DownloadRequester.shared.requestDownload(for: url, force: retry)
        } else {
            DownloadRequester.shared.enqueueDownloads([url], kind: kind)
        }
        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled, !isDownloaded(url) {
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { return }
            do { try await Task.sleep(for: min(.milliseconds(250), remaining)) }
            catch { return }
        }
    }
}
