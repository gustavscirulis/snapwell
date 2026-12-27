import Foundation

/// A note that someone pinned to one spot of an image.
struct ImageComment: Identifiable, Equatable, Sendable {
    let id: String
    let itemId: String
    /// From 0 at the image's left and top edges to 1 at its right and bottom edges.
    var x: Double
    var y: Double
    var text: String
    var createdAt: Date
    var editedAt: Date

    init(
        id: String = UUID().uuidString, itemId: String, x: Double, y: Double, text: String = "",
        createdAt: Date = .now, editedAt: Date = .now
    ) {
        self.id = id
        self.itemId = itemId
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
        self.text = text
        self.createdAt = createdAt
        self.editedAt = editedAt
    }

    /// The same words at a spot of another item.
    func moved(to itemId: String, x: Double, y: Double) -> ImageComment {
        ImageComment(id: id, itemId: itemId, x: x, y: y, text: text, createdAt: createdAt, editedAt: editedAt)
    }
}

/// The comments of one library, in `comments/{itemId}_{commentId}.json`. Reached through
/// `MetadataSidecarService` on the Mac and `SidecarWriteService` on iOS, like every other sidecar.
///
/// They stay out of the item's own sidecar, because Snapwell can't make them again and versions
/// that don't know them must not be able to drop them. Each comment has its own file, so two
/// devices can comment on the same image without replacing each other's words.
struct ImageCommentFiles: Sendable {
    let root: URL
    let isUsingiCloud: Bool

    /// Changes when the file does, or when iCloud has a newer one.
    struct Stamp: Equatable, Sendable {
        let state: DownloadState
        let modified: Date
        /// Another device's version can arrive without changing the file.
        let hasConflicts: Bool
    }

    struct Scan: Sendable {
        /// Every file, by its name without the extension.
        var stamps: [String: Stamp] = [:]
        /// The files that changed since the last scan.
        var read: [String: ImageComment] = [:]
        /// Files that are only in iCloud.
        var waiting: [URL] = []
    }

    private var folder: URL { root.appendingPathComponent("comments", isDirectory: true) }

    static func name(of comment: ImageComment) -> String { "\(comment.itemId)_\(comment.id)" }

    static func itemId(fromName name: String) -> String? {
        guard let separator = name.lastIndex(of: "_"), separator > name.startIndex else { return nil }
        return String(name[..<separator])
    }

    /// A library that disappeared must not look like one without comments, or be made again.
    private var isLibraryPresent: Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("metadata").path)
    }

    private func url(named name: String) -> URL { folder.appendingPathComponent("\(name).json") }

    // MARK: - Reading

    static func decode(_ data: Data) -> ImageComment? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String, let itemId = json["itemId"] as? String,
              let x = json["x"] as? Double, let y = json["y"] as? Double, x.isFinite, y.isFinite,
              let text = json["text"] as? String, let createdAt = json["createdAt"] as? Double else { return nil }
        return ImageComment(
            id: id, itemId: itemId, x: x, y: y, text: text,
            createdAt: Date(timeIntervalSince1970: createdAt),
            editedAt: Date(timeIntervalSince1970: json["editedAt"] as? Double ?? createdAt)
        )
    }

    /// Reads the files that differ from `known`. Nil when the library can't be read, which doesn't
    /// mean that there are no comments.
    func scan(known: [String: Stamp] = [:]) -> Scan? {
        guard isLibraryPresent else { return nil }
        guard let files = ContainerScanner.scanMetadata(folder, isUsingiCloud: isUsingiCloud) else {
            return FileManager.default.fileExists(atPath: folder.path) ? nil : Scan()
        }
        var scan = Scan()
        for (name, file) in files {
            let stamp = Stamp(
                state: file.state, modified: file.modDate,
                hasConflicts: isUsingiCloud
                    && NSFileVersion.unresolvedConflictVersionsOfItem(at: file.url)?.isEmpty == false
            )
            scan.stamps[name] = stamp
            guard file.state == .downloaded else {
                scan.waiting.append(file.url)
                continue
            }
            guard stamp != known[name] else { continue }
            if stamp.hasConflicts { keepLatestVersion(at: file.url) }
            // The name says which image it belongs to, also before the file is downloaded.
            guard let data = try? Data(contentsOf: file.url) else {
                // Not remembered as read, so the next scan tries again.
                scan.stamps[name] = Stamp(state: .notPresent, modified: file.modDate, hasConflicts: false)
                continue
            }
            guard let comment = Self.decode(data), Self.name(of: comment) == name else { continue }
            scan.read[name] = comment
        }
        return scan
    }

    /// The comments on one item as they are in the files now, not as they were last read. Throws when some aren't on
    /// this device yet, and asks for them.
    func comments(onItem itemId: String) throws -> [ImageComment] {
        guard isLibraryPresent else { throw CocoaError(.fileNoSuchFile) }
        guard let files = ContainerScanner.scanMetadata(folder, isUsingiCloud: isUsingiCloud) else {
            guard !FileManager.default.fileExists(atPath: folder.path) else { throw CocoaError(.fileReadUnknown) }
            return []
        }
        let own = files.filter { Self.itemId(fromName: $0.key) == itemId }
        let waiting = own.values.filter { $0.state != .downloaded }
        for file in waiting { DownloadRequester.shared.requestDownload(for: file.url) }
        guard waiting.isEmpty else { throw CocoaError(.ubiquitousFileUnavailable) }
        return try own.compactMap { name, file in
            if isUsingiCloud {
                keepLatestVersion(at: file.url)
                // Moving the file would lose a version that can't be read yet.
                guard NSFileVersion.unresolvedConflictVersionsOfItem(at: file.url)?.isEmpty != false else {
                    throw CocoaError(.ubiquitousFileUnavailable)
                }
            }
            let comment = Self.decode(try Data(contentsOf: file.url))
            return comment.flatMap { Self.name(of: $0) == name ? $0 : nil }
        }
    }

    /// Two devices that edited the same comment while offline leave two versions of its file.
    private func keepLatestVersion(at url: URL) {
        for conflict in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
            guard let data = try? Data(contentsOf: conflict.url), let other = Self.decode(data) else { continue }
            let current = (try? Data(contentsOf: url)).flatMap(Self.decode)
            if other.editedAt > current?.editedAt ?? .distantPast {
                guard (try? data.write(to: url, options: .atomic)) != nil else { continue }
            }
            conflict.isResolved = true
            try? conflict.remove()
        }
    }

    // MARK: - Writing

    /// - Parameter source: The comment that this one is a moved version of.
    func write(_ comment: ImageComment, movedFrom source: ImageComment? = nil) throws {
        guard !comment.itemId.isEmpty, !comment.itemId.contains("/"), !comment.itemId.hasPrefix(".") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        guard isLibraryPresent else { throw CocoaError(.fileNoSuchFile) }
        let url = url(named: Self.name(of: comment))
        // The version in iCloud may have words that were never read here.
        guard ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud) != .downloading else {
            DownloadRequester.shared.requestDownload(for: url)
            throw CocoaError(.ubiquitousFileUnavailable)
        }
        // Fields from a later version of Snapwell stay.
        var json = (try? Data(contentsOf: source.map { self.url(named: Self.name(of: $0)) } ?? url))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? ["version": 1]
        json["id"] = comment.id
        json["itemId"] = comment.itemId
        json["x"] = comment.x
        json["y"] = comment.y
        json["text"] = comment.text
        json["createdAt"] = comment.createdAt.timeIntervalSince1970
        json["editedAt"] = comment.editedAt.timeIntervalSince1970
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Saves each comment in its new place, then removes the old files. A newer edit that is already in the new place
    /// stays. Returns what is there now. When it throws, nothing has changed.
    func move(_ moves: [(from: ImageComment, to: ImageComment)]) throws -> [ImageComment] {
        var result: [ImageComment] = []
        var replaced: [(url: URL, previous: Data?)] = []
        do {
            for move in moves {
                let url = url(named: Self.name(of: move.to))
                let previous = try? Data(contentsOf: url)
                if let newer = previous.flatMap(Self.decode), newer.editedAt > move.to.editedAt {
                    result.append(newer)
                    continue
                }
                try write(move.to, movedFrom: move.from)
                replaced.append((url, previous))
                result.append(move.to)
            }
        } catch {
            for (url, previous) in replaced {
                if let previous { try? previous.write(to: url, options: .atomic) } else {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            throw error
        }
        // One that can't be removed only leaves a copy.
        for move in moves { try? remove(move.from) }
        return result
    }

    func remove(_ comment: ImageComment) throws { try remove(named: Self.name(of: comment)) }

    private func remove(named name: String) throws {
        // iCloud can briefly list a file and its placeholder.
        while let entry = ICloudFile.entryURL(for: url(named: name)) {
            try FileManager.default.removeItem(at: entry)
        }
    }

    /// Removes the comments of items that left the trash for good. Until then they stay in place,
    /// so that Undo brings an item back with its comments. An item that is in the library again keeps them.
    /// Call before removing the originals, and keep those when this returns false, to try again later.
    @discardableResult
    func removeComments(ofItems ids: Set<String>) -> Bool {
        guard !ids.isEmpty, FileManager.default.fileExists(atPath: folder.path) else { return true }
        guard let media = ContainerScanner.scanMedia(root.appendingPathComponent("images"), isUsingiCloud: isUsingiCloud),
              let files = ContainerScanner.scanMetadata(folder, isUsingiCloud: isUsingiCloud) else { return false }
        var removedAll = true
        for name in files.keys {
            guard let itemId = Self.itemId(fromName: name), ids.contains(itemId), media[itemId] == nil else { continue }
            do { try remove(named: name) } catch { removedAll = false }
        }
        return removedAll
    }

    /// The items whose original is one of `files` in the trash, including placeholders.
    static func itemIds(ofTrashed files: [URL]) -> Set<String> {
        Set(files.map { file in
            let name = ICloudFile.canonicalName(fromPlaceholder: file.lastPathComponent) ?? file.lastPathComponent
            return (name as NSString).deletingPathExtension
        })
    }

    /// Moves comments saved while iCloud was unavailable into this library.
    func adoptComments(from localRoot: URL) {
        let local = ImageCommentFiles(root: localRoot, isUsingiCloud: false)
        guard localRoot.standardizedFileURL != root.standardizedFileURL, let scan = local.scan() else { return }
        for (name, comment) in scan.read {
            let destination = url(named: name)
            switch ICloudFile.downloadState(of: destination, isUsingiCloud: isUsingiCloud) {
            case .downloading:
                // Wait until it's known which one is newer.
                DownloadRequester.shared.requestDownload(for: destination)
                continue
            case .downloaded:
                guard let saved = (try? Data(contentsOf: destination)).flatMap(Self.decode) else { continue }
                if comment.editedAt > saved.editedAt, (try? write(comment)) == nil { continue }
            case .notPresent:
                guard (try? write(comment)) != nil else { continue }
            }
            try? local.remove(comment)
        }
    }
}
