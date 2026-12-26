import Foundation
import SwiftData

/// Moves the versions someone didn't keep to the trash, after the kept one has taken over what they add.
@MainActor
enum DuplicateRemoval {
    enum Failure: LocalizedError, Equatable {
        case nothingKept, keptVersionMissing

        var errorDescription: String? {
            switch self {
            case .nothingKept: "Keep at least one version."
            case .keptVersionMissing: "The version you're keeping could not be found, so nothing was removed."
            }
        }
    }

    /// What Undo needs to put back.
    struct Outcome: Equatable {
        let receiverID: String
        let addedSpaceIDs: [String]
        let addedLink: Bool
        let removedIDs: [String]
        /// Still in the library, because their files couldn't be moved.
        let failedIDs: [String]
    }

    /// The version that takes over Spaces and the link: the first kept one, which is the largest.
    static func receiver(in group: DuplicateGroup, keeping kept: Set<String>) -> String? {
        group.versions.first { kept.contains($0.id) }?.id
    }

    /// - Parameters:
    ///   - trash: Moves an item's files. When it throws, the item stays in the library.
    ///   - willDelete: Runs before the item leaves the store, for example to remember it for Undo.
    static func remove(
        from group: DuplicateGroup, keeping kept: Set<String>, items: [String: MediaItem], context: ModelContext,
        rootURL: URL, isUsingiCloud: Bool, trash: (MediaItem) throws -> Void, willDelete: (MediaItem) -> Void = { _ in }
    ) throws -> Outcome {
        guard let receiverID = receiver(in: group, keeping: kept) else { throw Failure.nothingKept }
        let images = rootURL.appendingPathComponent("images", isDirectory: true)
        // Another device may have removed the version that is being kept here.
        for version in group.versions where kept.contains(version.id) {
            guard let item = items[version.id], !item.isRemoved,
                  ICloudFile.entryURL(for: images.appendingPathComponent(item.filename)) != nil else {
                throw Failure.keptVersionMissing
            }
        }
        guard let receiver = items[receiverID] else { throw Failure.keptVersionMissing }
        let removed = group.versions.filter { !kept.contains($0.id) }.compactMap { items[$0.id] }.filter { !$0.isRemoved }

        // First, so that stopping halfway leaves too much rather than too little.
        let previousSpaces = receiver.orderedSpaceIDs
        var addedSpaceIDs: [String] = []
        for space in removed.flatMap(\.orderedSpaces) where receiver.addSpace(space) { addedSpaceIDs.append(space.id) }
        let link = (receiver.sourceURL ?? "").isEmpty ? removed.compactMap(\.sourceURL).first { !$0.isEmpty } : nil
        if let link { receiver.sourceURL = link }
        context.saveOrLog()
        if !addedSpaceIDs.isEmpty {
            SidecarWriteService.writeSpaceMembership(
                for: receiver, previous: previousSpaces, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
        if link != nil {
            SidecarWriteService.writeSourceURL(for: receiver, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }

        var removedIDs: [String] = [], failedIDs: [String] = []
        for item in removed {
            let id = item.id
            do {
                try trash(item)
            } catch {
                print("[Duplicates] Couldn't remove \(id): \(error.localizedDescription)")
                failedIDs.append(id)
                continue
            }
            willDelete(item)
            SidecarWriteService.discardItemEdit(id: id, rootURL: rootURL)
            context.delete(item)
            removedIDs.append(id)
        }
        context.saveOrLog()
        return Outcome(
            receiverID: receiverID, addedSpaceIDs: addedSpaceIDs, addedLink: link != nil,
            removedIDs: removedIDs, failedIDs: failedIDs)
    }

    /// Takes back what the kept version gained. The caller restores the removed ones.
    static func undoTakeover(
        _ outcome: Outcome, receiver: MediaItem, context: ModelContext, rootURL: URL, isUsingiCloud: Bool
    ) {
        let previous = receiver.orderedSpaceIDs
        for id in outcome.addedSpaceIDs { receiver.removeSpace(id: id) }
        if outcome.addedLink { receiver.sourceURL = nil }
        context.saveOrLog()
        if receiver.orderedSpaceIDs != previous {
            SidecarWriteService.writeSpaceMembership(
                for: receiver, previous: previous, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
        if outcome.addedLink {
            SidecarWriteService.writeSourceURL(for: receiver, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        }
    }
}
