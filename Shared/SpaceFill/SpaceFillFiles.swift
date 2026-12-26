import Foundation

enum SpaceFillFileState: Equatable, Sendable {
    /// Nobody has described this Space yet.
    case missing
    /// The file exists, but iCloud hasn't downloaded it to this device.
    case waiting
    case unreadable
    case record(SpaceFillRecord)
}

/// The rule files of one library. Reached through `MetadataSidecarService` on the Mac and
/// `SidecarWriteService` on iOS, like every other sidecar.
@MainActor
struct SpaceFillFiles {
    static let folder = "space-rules"

    let root: URL
    let isUsingiCloud: Bool
    var downloadRequester: any DownloadRequesting = DownloadRequester.shared

    private func url(spaceId: String) -> URL? {
        guard !spaceId.isEmpty, !spaceId.contains("/"), !spaceId.hasPrefix(".") else { return nil }
        return root.appendingPathComponent("\(Self.folder)/\(spaceId).json")
    }

    /// Asks iCloud for the file when it isn't on this device.
    func read(spaceId: String) -> SpaceFillFileState {
        guard let url = url(spaceId: spaceId) else { return .unreadable }
        switch ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud) {
        case .notPresent:
            return .missing
        case .downloading:
            downloadRequester.requestDownload(for: url)
            return .waiting
        case .downloaded:
            if isUsingiCloud { mergeConflicts(at: url) }
            guard let record = (try? Data(contentsOf: url)).flatMap(SpaceFillFile.decode) else { return .unreadable }
            return .record(record)
        }
    }

    /// Merges into the file, so changes from another device are kept. Returns false when the file
    /// can't be merged yet. The caller keeps the change and tries again.
    func write(_ record: SpaceFillRecord, spaceId: String, queuedAt: Date, now: Date = .now) -> Bool {
        guard let url = url(spaceId: spaceId) else { return false }
        let state = ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud)
        guard state != .downloading else {
            downloadRequester.requestDownload(for: url)
            return false
        }
        // On a new device iCloud may not have listed the file yet. Writing a new one would replace it.
        if state == .notPresent, isUsingiCloud,
           now.timeIntervalSince(queuedAt) < CanvasFile.unlistedGracePeriod { return false }
        do {
            let existing = state == .downloaded ? try Data(contentsOf: url) : nil
            let merged = try SpaceFillFile.merging(record, into: existing)
            guard merged != existing else { return true }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try merged.write(to: url, options: .atomic)
            return true
        } catch {
            print("[SpaceFill] Failed to save the rule of \(spaceId): \(error)")
            return false
        }
    }

    /// Two devices that worked while offline leave two versions of the file.
    private func mergeConflicts(at url: URL) {
        guard let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !conflicts.isEmpty else { return }
        for conflict in conflicts {
            guard let other = (try? Data(contentsOf: conflict.url)).flatMap(SpaceFillFile.decode),
                  let current = try? Data(contentsOf: url),
                  let merged = try? SpaceFillFile.merging(other, into: current),
                  (try? merged.write(to: url, options: .atomic)) != nil else { continue }
            conflict.isResolved = true
            try? conflict.remove()
        }
    }

    /// Rules in another library folder, such as the one used while iCloud was unavailable.
    func localRecords(in localRoot: URL) -> [(file: URL, record: SpaceFillRecord)] {
        let folder = localRoot.appendingPathComponent(Self.folder, isDirectory: true)
        guard localRoot.standardizedFileURL != root.standardizedFileURL,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            (try? Data(contentsOf: file)).flatMap(SpaceFillFile.decode).map { (file, $0) }
        }
    }
}
