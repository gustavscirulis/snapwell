import Foundation
import SwiftData

/// Lets the item that was already in the library take over what an added duplicate brings, before the duplicate
/// moves to the trash.
@MainActor
enum DuplicateRemoval {
    enum Failure: LocalizedError, Equatable {
        case existingMissing, commentsUnavailable, commentsStayed

        var errorDescription: String? {
            switch self {
            case .existingMissing: "The one in your library has changed, so the new one was kept."
            case .commentsUnavailable: "Couldn’t move the comments yet, so the new one was kept. Try again in a moment."
            case .commentsStayed: "Couldn’t move the comments back. They’re on the one you had."
            }
        }
    }

    /// What Undo needs to put back.
    struct Takeover: Equatable {
        let existingID: String
        let addedSpaceIDs: [String]
        let addedLink: String?
        /// As they were on the duplicate.
        var comments: [ImageComment] = []
    }

    static func takeOver(
        from new: MediaItem, by existing: MediaItem?, comments: ImageCommentStore, context: ModelContext, rootURL: URL,
        isUsingiCloud: Bool
    ) throws -> Takeover {
        // It may have been removed, hidden or changed since the check, here or on another device.
        guard let existing, existing !== new, !existing.isRemoved, !new.isRemoved,
              DuplicateItem(existing).canReplace(DuplicateItem(new)),
              ICloudFile.entryURL(for: rootURL.appendingPathComponent("images/\(existing.filename)")) != nil else {
            throw Failure.existingMissing
        }
        // First, because it can fail, and nothing may have changed then.
        let moved = try moveComments(from: new.id, to: existing.id, in: comments, rootURL: rootURL)
        let previous = existing.orderedSpaceIDs
        let addedSpaceIDs = new.orderedSpaces.filter { existing.addSpace($0) }.map(\.id)
        let hasLink = !(existing.sourceURL ?? "").isEmpty
        let link = hasLink ? nil : new.sourceURL.flatMap { $0.isEmpty ? nil : $0 }
        if let link { existing.sourceURL = link }
        context.saveOrLog()
        if !addedSpaceIDs.isEmpty {
            SidecarWriteService.writeSpaceMembership(
                for: existing, previous: previous, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
        if let link { SidecarWriteService.addSourceURL(link, to: existing, rootURL: rootURL, isUsingiCloud: isUsingiCloud) }
        return Takeover(existingID: existing.id, addedSpaceIDs: addedSpaceIDs, addedLink: link, comments: moved)
    }

    /// Throws when the comments on a duplicate can't be moved yet. Call before anything is taken off the screen.
    static func checkComments(on ids: [String], in comments: ImageCommentStore) throws {
        for id in ids {
            do { _ = try comments.savedComments(on: id) } catch { throw Failure.commentsUnavailable }
        }
    }

    /// Returns the comments as they were on the duplicate.
    private static func moveComments(
        from newID: String, to existingID: String, in comments: ImageCommentStore, rootURL: URL
    ) throws -> [ImageComment] {
        do {
            guard try !comments.savedComments(on: newID).isEmpty else { return [] }
            // After a crop, comments keep pointing at the same detail.
            let placement = Self.placement(
                of: newID, to: existingID, thumbnails: rootURL.appendingPathComponent("thumbnails"))
            return try comments.move(from: newID) { comment in
                let spot = CGPoint(x: comment.x, y: comment.y)
                let moved = placement?.spotInSecond(of: spot) ?? spot
                return comment.moved(to: existingID, x: moved.x, y: moved.y)
            }
        } catch {
            throw Failure.commentsUnavailable
        }
    }

    private static func placement(of newID: String, to existingID: String, thumbnails: URL) -> DuplicateMatch? {
        guard let new = DuplicateCheck.grayImage(newID, in: thumbnails),
              let existing = DuplicateCheck.grayImage(existingID, in: thumbnails) else { return nil }
        return DuplicateMatcher.match(new, existing)
    }

    /// Throws when the comments had to stay with the existing item. The rest is undone also then.
    /// - Parameter existing: Nil when it was deleted since. The comments still return to the duplicate.
    static func undo(
        _ takeover: Takeover, on existing: MediaItem?, comments: ImageCommentStore, context: ModelContext, rootURL: URL,
        isUsingiCloud: Bool
    ) throws {
        if let existing {
            undoMembership(takeover, on: existing, context: context, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
        guard !takeover.comments.isEmpty else { return }
        let originals = Dictionary(takeover.comments.map { ($0.id, $0) }) { first, _ in first }
        do {
            // One that was removed in the meantime stays removed, and one that was edited keeps its new words.
            try comments.move(from: takeover.existingID, only: Set(originals.keys)) { comment in
                guard let original = originals[comment.id] else { return comment }
                return comment.moved(to: original.itemId, x: original.x, y: original.y)
            }
        } catch {
            throw Failure.commentsStayed
        }
    }

    private static func undoMembership(
        _ takeover: Takeover, on existing: MediaItem, context: ModelContext, rootURL: URL, isUsingiCloud: Bool
    ) {
        let previous = existing.orderedSpaceIDs
        for id in takeover.addedSpaceIDs { existing.removeSpace(id: id) }
        if let link = takeover.addedLink, existing.sourceURL == link { existing.sourceURL = nil }
        context.saveOrLog()
        if existing.orderedSpaceIDs != previous {
            SidecarWriteService.writeSpaceMembership(
                for: existing, previous: previous, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
        if let link = takeover.addedLink {
            SidecarWriteService.removeSourceURL(link, from: existing, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
    }
}
