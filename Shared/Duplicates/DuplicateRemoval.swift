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
        let addedLink: Bool
    }

    static func takeOver(
        from new: MediaItem, by existing: MediaItem?, context: ModelContext, rootURL: URL, isUsingiCloud: Bool
    ) throws -> Takeover {
        // It may have been removed, hidden or changed since the check, here or on another device.
        guard let existing, existing !== new, !existing.isRemoved, !new.isRemoved,
              DuplicateItem(existing).canReplace(DuplicateItem(new)),
              ICloudFile.entryURL(for: rootURL.appendingPathComponent("images/\(existing.filename)")) != nil else {
            throw Failure.existingMissing
        }
        let previous = existing.orderedSpaceIDs
        let addedSpaceIDs = new.orderedSpaces.filter { existing.addSpace($0) }.map(\.id)
        let addsLink = (existing.sourceURL ?? "").isEmpty && !(new.sourceURL ?? "").isEmpty
        if addsLink { existing.sourceURL = new.sourceURL }
        context.saveOrLog()
        if !addedSpaceIDs.isEmpty {
            SidecarWriteService.writeSpaceMembership(
                for: existing, previous: previous, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
        if addsLink { SidecarWriteService.writeSourceURL(for: existing, rootURL: rootURL, isUsingiCloud: isUsingiCloud) }
        return Takeover(existingID: existing.id, addedSpaceIDs: addedSpaceIDs, addedLink: addsLink)
    }

    static func undo(
        _ takeover: Takeover, on existing: MediaItem, context: ModelContext, rootURL: URL, isUsingiCloud: Bool
    ) {
        let previous = existing.orderedSpaceIDs
        for id in takeover.addedSpaceIDs { existing.removeSpace(id: id) }
        if takeover.addedLink { existing.sourceURL = nil }
        context.saveOrLog()
        if existing.orderedSpaceIDs != previous {
            SidecarWriteService.writeSpaceMembership(
                for: existing, previous: previous, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
        if takeover.addedLink {
            SidecarWriteService.writeSourceURL(for: existing, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
    }
}
