import Foundation

/// Where an item sits on a Space's canvas. Coordinates are canvas points, not screen points.
struct CanvasPlacement: Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    /// Higher items are drawn in front.
    var z: Int
    /// When someone last moved or resized the item. Zero for a position Snapwell chose, so that
    /// any position chosen by a person replaces it.
    var editedAt: TimeInterval = 0
}

typealias CanvasPlacements = [String: CanvasPlacement]

enum CanvasFileState: Equatable, Sendable {
    /// Nobody has arranged this Space yet.
    case missing
    /// The file exists, but iCloud hasn't downloaded it to this device.
    case waiting
    case unreadable
    case placements(CanvasPlacements)
}

/// `canvas/{spaceId}.json`. Layouts stay out of `spaces.json`, because Mac versions up to 1.1.4
/// rewrite that file without the fields they don't know.
enum CanvasFile {
    /// How long a first file waits, as for `spaces.json` in `SidecarWriteService`.
    static let unlistedGracePeriod: TimeInterval = 60

    static func decode(_ data: Data) -> CanvasPlacements? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [String: [String: Any]] else { return nil }
        return items.compactMapValues { item in
            guard let x = item["x"] as? Double, let y = item["y"] as? Double,
                  let width = item["width"] as? Double,
                  x.isFinite, y.isFinite, width.isFinite, width > 0 else { return nil }
            return CanvasPlacement(
                x: x, y: y, width: width, z: item["z"] as? Int ?? 0,
                editedAt: item["editedAt"] as? Double ?? 0
            )
        }
    }

    /// Adds placements that are newer than the ones in `data`, and keeps everything else in it.
    static func merging(_ placements: CanvasPlacements, into data: Data?) throws -> Data {
        var json: [String: Any] = ["version": 1]
        if let data {
            guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard existing["items"] == nil || existing["items"] is [String: [String: Any]] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            json = existing
        }
        var items = json["items"] as? [String: [String: Any]] ?? [:]
        let saved = data.flatMap(decode) ?? [:]
        for (id, placement) in placements {
            if let existing = saved[id], existing.editedAt >= placement.editedAt { continue }
            var item = items[id] ?? [:]
            item["x"] = placement.x
            item["y"] = placement.y
            item["width"] = placement.width
            item["z"] = placement.z
            item["editedAt"] = placement.editedAt
            items[id] = item
        }
        json["items"] = items
        return try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    }

    /// The latest edit of each item wins. `first` wins a tie.
    static func newest(_ first: CanvasPlacements, _ second: CanvasPlacements) -> CanvasPlacements {
        first.merging(second) { $1.editedAt > $0.editedAt ? $1 : $0 }
    }
}

/// The canvas files of one library. Reached through `MetadataSidecarService` on the Mac and
/// `SidecarWriteService` on iOS, like every other sidecar.
@MainActor
struct CanvasFiles {
    let root: URL
    let isUsingiCloud: Bool
    var downloadRequester: any DownloadRequesting = DownloadRequester.shared

    /// Changes when the file does, or when iCloud has a newer one.
    struct Stamp: Equatable {
        let state: DownloadState
        let modified: Date?
        /// Another device's version can arrive without changing the file.
        let hasConflicts: Bool
    }

    func stamp(spaceId: String) -> Stamp? {
        guard let url = canvasURL(spaceId: spaceId) else { return nil }
        return Stamp(
            state: ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud),
            modified: ICloudFile.modificationDate(of: url),
            hasConflicts: isUsingiCloud
                && NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty == false
        )
    }

    private func canvasURL(spaceId: String) -> URL? {
        guard !spaceId.isEmpty, !spaceId.contains("/"), !spaceId.hasPrefix(".") else { return nil }
        return root.appendingPathComponent("canvas/\(spaceId).json")
    }

    /// Asks iCloud for the file when it isn't on this device.
    func read(spaceId: String) -> CanvasFileState {
        guard let url = canvasURL(spaceId: spaceId) else { return .unreadable }
        switch ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud) {
        case .notPresent:
            return .missing
        case .downloading:
            downloadRequester.requestDownload(for: url)
            return .waiting
        case .downloaded:
            if isUsingiCloud { mergeCanvasConflicts(at: url) }
            guard let data = try? Data(contentsOf: url), let placements = CanvasFile.decode(data) else {
                return .unreadable
            }
            return .placements(placements)
        }
    }

    /// Merges into the file, so positions from another device are kept. Returns false when the
    /// file can't be merged yet. The caller keeps the edit and tries again.
    func write(
        _ placements: CanvasPlacements, spaceId: String, queuedAt: Date = .distantPast, now: Date = .now
    ) -> Bool {
        guard let url = canvasURL(spaceId: spaceId) else { return false }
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
            let merged = try CanvasFile.merging(placements, into: existing)
            guard merged != existing else { return true }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try merged.write(to: url, options: .atomic)
            return true
        } catch {
            print("[Canvas] Failed to save the layout of \(spaceId): \(error)")
            return false
        }
    }

    /// Two devices that arranged a Space while offline leave two versions of the file.
    private func mergeCanvasConflicts(at url: URL) {
        guard let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !conflicts.isEmpty else { return }
        for conflict in conflicts {
            guard let other = (try? Data(contentsOf: conflict.url)).flatMap(CanvasFile.decode),
                  let current = try? Data(contentsOf: url),
                  let merged = try? CanvasFile.merging(other, into: current),
                  (try? merged.write(to: url, options: .atomic)) != nil else { continue }
            conflict.isResolved = true
            try? conflict.remove()
        }
    }

    /// Layouts in another library folder, such as the one used while iCloud was unavailable.
    func localLayouts(in localRoot: URL) -> [(file: URL, placements: CanvasPlacements)] {
        let folder = localRoot.appendingPathComponent("canvas", isDirectory: true)
        guard localRoot.standardizedFileURL != root.standardizedFileURL,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            (try? Data(contentsOf: file)).flatMap(CanvasFile.decode).map { (file, $0) }
        }
    }
}
