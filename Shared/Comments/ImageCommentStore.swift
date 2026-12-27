import Foundation
import Observation

/// Saves or removes one comment. Applying it returns the change that takes it back.
struct ImageCommentChange: Equatable, Sendable {
    let id: String
    let itemId: String
    /// Nil removes the comment.
    let comment: ImageComment?

    static func save(_ comment: ImageComment) -> Self { Self(id: comment.id, itemId: comment.itemId, comment: comment) }
    static func remove(_ comment: ImageComment) -> Self { Self(id: comment.id, itemId: comment.itemId, comment: nil) }
}

/// The comments of this library, shared by its windows. Each platform makes `shared`.
@Observable
@MainActor
final class ImageCommentStore {
    /// By item, oldest first.
    private(set) var comments: [String: [ImageComment]] = [:]
    /// Goes up whenever `comments` changes, so that search can follow.
    private(set) var revision = 0

    @ObservationIgnored private var stamps: [String: ImageCommentFiles.Stamp] = [:]
    @ObservationIgnored private var openRoot: URL?
    @ObservationIgnored private var localChanges = 0
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var retryDelay = 2
    /// The library may not be known yet, and can move to iCloud while the app is open.
    @ObservationIgnored private let library: @MainActor () -> ImageCommentFiles?

    init(library: @escaping @MainActor () -> ImageCommentFiles?) {
        self.library = library
    }

    func comments(on itemId: String) -> [ImageComment] { comments[itemId] ?? [] }

    /// The first comment that has every word of a search.
    func match(on itemId: String, query: String) -> ImageComment? {
        comments[itemId]?.first { SearchIndexService.containsEveryWord(of: query, in: $0.text) }
    }

    // MARK: - Loading

    /// Reads comments that changed, for example on another device.
    func refresh() async {
        needsRefresh = true
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        while needsRefresh {
            needsRefresh = false
            guard let files = openLibrary() else { return }
            let changes = localChanges, known = stamps
            guard let scan = await Task.detached(priority: .utility, operation: { files.scan(known: known) }).value
            else { return }
            // Something was saved here meanwhile, so the scan may be older than it.
            guard changes == localChanges, library()?.root == files.root else {
                needsRefresh = true
                continue
            }
            show(scan)
            retryLater(isWaiting: !scan.waiting.isEmpty)
        }
    }

    private func openLibrary() -> ImageCommentFiles? {
        guard let files = library() else { return nil }
        if files.root != openRoot {
            openRoot = files.root
            stamps = [:]
            if !comments.isEmpty {
                comments = [:]
                revision += 1
            }
        }
        return files
    }

    private func show(_ scan: ImageCommentFiles.Scan) {
        for url in scan.waiting { DownloadRequester.shared.requestDownload(for: url) }
        var current: [String: ImageComment] = [:]
        for comment in comments.values.joined() { current[ImageCommentFiles.name(of: comment)] = comment }
        // A file that iCloud removed from this device keeps the text that was read earlier.
        var updated = current.filter { scan.stamps[$0.key] != nil }
        updated.merge(scan.read) { $1 }
        stamps = scan.stamps
        guard updated != current else { return }
        comments = Dictionary(grouping: updated.values, by: \.itemId).mapValues(Self.sorted)
        revision += 1
    }

    private static func sorted(_ comments: [ImageComment]) -> [ImageComment] {
        comments.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Downloads from iCloud finish without telling the app. Offline they don't, so ask less and less often.
    private func retryLater(isWaiting: Bool) {
        retry?.cancel()
        guard isWaiting else {
            retryDelay = 2
            return
        }
        let delay = retryDelay
        retryDelay = min(delay * 2, 300)
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    // MARK: - Editing

    /// Throws when the comment couldn't be saved. Nothing changes then.
    @discardableResult
    func apply(_ change: ImageCommentChange, now: Date = .now) throws -> ImageCommentChange {
        guard let files = openLibrary() else { throw CocoaError(.fileNoSuchFile) }
        let previous = comments(on: change.itemId).first { $0.id == change.id }
        var others = comments(on: change.itemId).filter { $0.id != change.id }
        if var comment = change.comment {
            // Later than the edit it replaces, even if another device's clock is ahead.
            comment.editedAt = max(now, (previous?.editedAt ?? .distantPast).addingTimeInterval(0.001))
            try files.write(comment)
            others = Self.sorted(others + [comment])
        } else if let previous {
            try files.remove(previous)
        }
        localChanges += 1
        comments[change.itemId] = others.isEmpty ? nil : others
        revision += 1
        return ImageCommentChange(id: change.id, itemId: change.itemId, comment: previous)
    }

    /// The comments on an item, read from the files now. Throws when some can't be read yet.
    func savedComments(on itemId: String) throws -> [ImageComment] {
        guard let files = openLibrary() else { throw CocoaError(.fileNoSuchFile) }
        return try files.comments(onItem: itemId)
    }

    /// Moves comments to where `destination` puts them, and returns them as they were. Uses the files instead of what
    /// was read earlier, because another device may have changed them. When it throws, nothing has changed.
    @discardableResult
    func move(
        from itemId: String, only ids: Set<String>? = nil, destination: (ImageComment) -> ImageComment
    ) throws -> [ImageComment] {
        guard let files = openLibrary() else { throw CocoaError(.fileNoSuchFile) }
        let originals = try files.comments(onItem: itemId).filter { ids?.contains($0.id) ?? true }
        guard !originals.isEmpty else { return [] }
        let moves = originals.map { (from: $0, to: destination($0)) }
        var saved: [ImageComment] = []
        do {
            for move in moves {
                try files.write(move.to, movedFrom: move.from)
                saved.append(move.to)
            }
        } catch {
            for comment in saved { try? files.remove(comment) }
            throw error
        }
        // One that can't be removed only leaves a copy.
        for comment in originals { try? files.remove(comment) }
        localChanges += 1
        for move in moves {
            comments[move.from.itemId]?.removeAll { $0.id == move.from.id }
            if comments[move.from.itemId]?.isEmpty == true { comments[move.from.itemId] = nil }
            let others = comments(on: move.to.itemId).filter { $0.id != move.to.id }
            comments[move.to.itemId] = Self.sorted(others + [move.to])
        }
        revision += 1
        return originals
    }

    /// Moves comments saved while iCloud was unavailable into the iCloud library.
    func adoptComments(from localRoot: URL) {
        library()?.adoptComments(from: localRoot)
    }
}
