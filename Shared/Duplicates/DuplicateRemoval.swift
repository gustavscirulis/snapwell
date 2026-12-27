import Foundation
import SwiftData

/// Lets the item that was already in the library take over what an added duplicate brings, before the duplicate
/// moves to the trash.
@MainActor
enum DuplicateRemoval {
    enum Failure: LocalizedError, Equatable {
        case existingMissing

        var errorDescription: String? { "The one in your library has changed, so the new one was kept." }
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
        let moved = comments.comments(on: new.id)
        if !moved.isEmpty {
            let placement = Self.placement(of: new.id, to: existing.id, thumbnails: rootURL.appendingPathComponent("thumbnails"))
            try comments.move(moved.map { comment in
                let spot = placement?.spotInSecond(of: CGPoint(x: comment.x, y: comment.y))
                    ?? CGPoint(x: comment.x, y: comment.y)
                return (comment, comment.moved(to: existing.id, x: spot.x, y: spot.y))
            })
        }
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

    /// How the duplicate fits the one that stays, so that comments keep pointing at the same detail after a crop.
    private static func placement(of newID: String, to existingID: String, thumbnails: URL) -> DuplicateMatch? {
        guard let new = DuplicateCheck.grayImage(newID, in: thumbnails),
              let existing = DuplicateCheck.grayImage(existingID, in: thumbnails) else { return nil }
        return DuplicateMatcher.match(new, existing)
    }

    /// - Parameter existing: Nil when it was deleted since. The comments still return to the duplicate.
    static func undo(
        _ takeover: Takeover, on existing: MediaItem?, comments: ImageCommentStore, context: ModelContext, rootURL: URL,
        isUsingiCloud: Bool
    ) {
        let current = comments.comments(on: takeover.existingID)
        for original in takeover.comments {
            // One that was removed in the meantime stays removed, and one that was edited keeps its new words.
            guard let comment = current.first(where: { $0.id == original.id }) else { continue }
            var restored = original
            restored.text = comment.text
            do { try comments.move([(comment, restored)]) } catch {
                print("[Duplicates] Couldn't move a comment back: \(error)")
            }
        }
        guard let existing else { return }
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
