import AVFoundation
import Foundation
import SwiftData

/// One background scan per active library. The sidecar is the durable record of
/// completion, including an empty dictionary for videos without supported tags.
@MainActor
final class EmbeddedVideoMetadataBackfill {
    private var task: Task<Void, Never>?
    private var rootURL: URL?
    private var needsAnotherPass = false

    func cancel() {
        task?.cancel()
        task = nil
        needsAnotherPass = false
        rootURL = nil
    }

    @discardableResult
    func schedule(
        rootURL: URL,
        context: ModelContext,
        isUsingiCloud: Bool,
        downloadRequester: any DownloadRequesting,
        downloadOriginals: Bool = true,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        write: @escaping @MainActor (String, EmbeddedVideoMetadata) -> EmbeddedVideoMetadata?,
        onTagsAdded: @escaping @MainActor (MediaItem) -> Void
    ) -> Task<Void, Never> {
        if self.rootURL != rootURL {
            cancel()
            self.rootURL = rootURL
        }
        if let task {
            needsAnotherPass = true
            return task
        }

        let images = rootURL.appendingPathComponent("images", isDirectory: true)
        let sidecars = rootURL.appendingPathComponent("metadata", isDirectory: true)
        let scanTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            repeat {
                needsAnotherPass = false
                let pending = (try? context.fetch(MediaItem.unscannedVideoMetadata)) ?? []
                let candidates = pending.filter(\.isVideo).map { (id: $0.id, filename: $0.filename) }
                for candidate in candidates {
                    if Task.isCancelled || !isCurrent() { break }
                    let id = candidate.id
                    let mediaURL = images.appendingPathComponent(candidate.filename)
                    let sidecarURL = sidecars.appendingPathComponent("\(id).json")
                    guard let metadata = await Self.read(
                        id: id, mediaURL: mediaURL, sidecarURL: sidecarURL,
                        isUsingiCloud: isUsingiCloud, downloadRequester: downloadRequester,
                        downloadOriginals: downloadOriginals
                    ) else { continue }
                    if Task.isCancelled || !isCurrent() { break }

                    // The scan suspends. Re-fetch in case sync or deletion changed the item.
                    let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
                    guard let item = try? context.fetch(descriptor).first,
                          item.isVideo, item.filename == candidate.filename,
                          item.embeddedVideoMetadata == nil,
                          let committed = write(id, metadata) else { continue }
                    item.embeddedVideoMetadata = committed
                    context.saveOrLog()
                    if !committed.isEmpty { onTagsAdded(item) }
                }
            } while needsAnotherPass && !Task.isCancelled && isCurrent()
            if !Task.isCancelled { task = nil }
        }
        task = scanTask
        return scanTask
    }

    nonisolated private static func read(
        id: String, mediaURL: URL, sidecarURL: URL,
        isUsingiCloud: Bool, downloadRequester: any DownloadRequesting, downloadOriginals: Bool
    ) async -> EmbeddedVideoMetadata? {
        guard isDownloaded(sidecarURL, isUsingiCloud: isUsingiCloud, downloadRequester: downloadRequester) else { return nil }
        guard let json = try? sidecar(at: sidecarURL, id: id) else { return nil }
        if let tags = json["embeddedVideoMetadata"] as? EmbeddedVideoMetadata { return tags }
        guard isDownloaded(
            mediaURL, isUsingiCloud: isUsingiCloud,
            downloadRequester: downloadOriginals ? downloadRequester : nil
        ),
              (try? mediaURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return try? await EmbeddedVideoMetadataReader.read(from: AVURLAsset(url: mediaURL))
    }

    nonisolated private static func isDownloaded(
        _ url: URL, isUsingiCloud: Bool, downloadRequester: (any DownloadRequesting)?
    ) -> Bool {
        switch ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud) {
        case .downloaded: return true
        case .downloading: downloadRequester?.requestDownload(for: url)
        case .notPresent: break
        }
        return false
    }

    /// Used by the platform sidecar writers. Merge against the latest JSON so
    /// analysis, memberships and other fields survive, and never recreate a deleted sidecar.
    nonisolated static func merge(
        _ metadata: EmbeddedVideoMetadata, id: String, at url: URL, isUsingiCloud: Bool
    ) throws -> EmbeddedVideoMetadata? {
        guard ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud) == .downloaded else { return nil }
        var json = try sidecar(at: url, id: id)
        if let existing = json["embeddedVideoMetadata"] as? EmbeddedVideoMetadata { return existing }
        json["embeddedVideoMetadata"] = metadata
        let output = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try output.write(to: url, options: .atomic)
        return metadata
    }

    nonisolated private static func sidecar(at url: URL, id: String) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["id"] as? String == id, json["type"] as? String == "video" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return json
    }
}
