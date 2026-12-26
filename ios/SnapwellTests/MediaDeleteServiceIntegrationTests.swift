import Testing
import SwiftData
import Foundation
@testable import Snapwell

/// Integration tests for iOS MediaDeleteService trash operations.
/// Verifies move-to-trash, rollback, old-trash cleanup, and trash→sync interaction.
@Suite(.tags(.integration, .filesystem))
struct MediaDeleteServiceIntegrationTests {
    let tempRoot: URL
    let container: ModelContainer
    let context: ModelContext

    init() throws {
        tempRoot = try IntegrationTestSupport.makeTempRoot()
        container = try TestContainer.create()
        context = ModelContext(container)
    }


    // MARK: - Move to Trash

    @Test("Moves image, sidecar, and thumbnail to .trash/ subdirs")
    func moveToTrashMovesAllThreeFiles() throws {
        // Create all three files
        try IntegrationTestSupport.createDummyMedia(id: "trash-1", in: tempRoot)
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "trash-1"), to: tempRoot)
        try IntegrationTestSupport.createDummyThumbnail(id: "trash-1", in: tempRoot)

        try MediaDeleteService.moveToTrash(filename: "trash-1.png", id: "trash-1", rootURL: tempRoot)

        let fm = FileManager.default
        // Original files should be gone
        #expect(!fm.fileExists(atPath: tempRoot.appendingPathComponent("images/trash-1.png").path))
        #expect(!fm.fileExists(atPath: tempRoot.appendingPathComponent("metadata/trash-1.json").path))
        #expect(!fm.fileExists(atPath: tempRoot.appendingPathComponent("thumbnails/trash-1.jpg").path))

        // Trash files should exist
        #expect(fm.fileExists(atPath: tempRoot.appendingPathComponent(".trash/images/trash-1.png").path))
        #expect(fm.fileExists(atPath: tempRoot.appendingPathComponent(".trash/metadata/trash-1.json").path))
        #expect(fm.fileExists(atPath: tempRoot.appendingPathComponent(".trash/thumbnails/trash-1.jpg").path))
    }

    @Test("Handles missing files gracefully (only image exists)")
    func moveToTrashHandlesMissingFiles() throws {
        // Only create the image file — no sidecar, no thumbnail
        try IntegrationTestSupport.createDummyMedia(id: "partial-1", in: tempRoot)

        try MediaDeleteService.moveToTrash(filename: "partial-1.png", id: "partial-1", rootURL: tempRoot)

        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: tempRoot.appendingPathComponent("images/partial-1.png").path))
        #expect(fm.fileExists(atPath: tempRoot.appendingPathComponent(".trash/images/partial-1.png").path))
    }

    @Test("Replaces existing file in trash with same name")
    func moveToTrashReplacesExistingInTrash() throws {
        // Put a file in trash first
        let trashImageURL = tempRoot.appendingPathComponent(".trash/images/replace-1.png")
        try Data([0x01]).write(to: trashImageURL)

        // Create new file with same name
        try IntegrationTestSupport.createDummyMedia(id: "replace-1", in: tempRoot)

        // Should not throw — replaces the existing trash file
        try MediaDeleteService.moveToTrash(filename: "replace-1.png", id: "replace-1", rootURL: tempRoot)

        let fm = FileManager.default
        #expect(fm.fileExists(atPath: trashImageURL.path))
        // Verify it's the new file (PNG data is larger than our 1-byte placeholder)
        let data = try Data(contentsOf: trashImageURL)
        #expect(data.count > 1)
    }

    @Test("Failed thumbnail move restores media and sidecar")
    func failedMoveRollsBack() throws {
        try IntegrationTestSupport.createDummyMedia(id: "rollback-1", in: tempRoot)
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "rollback-1"), to: tempRoot)
        try IntegrationTestSupport.createDummyThumbnail(id: "rollback-1", in: tempRoot)
        let thumbnailTrashDir = tempRoot.appendingPathComponent(".trash/thumbnails")
        try FileManager.default.removeItem(at: thumbnailTrashDir)
        try Data("blocked".utf8).write(to: thumbnailTrashDir)

        #expect(throws: Error.self) {
            try MediaDeleteService.moveToTrash(
                filename: "rollback-1.png", id: "rollback-1", rootURL: tempRoot
            )
        }
        #expect(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("images/rollback-1.png").path))
        #expect(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("metadata/rollback-1.json").path))
    }

    // MARK: - Undo

    @Test("Undo puts the files back and sync returns the item with its details")
    @MainActor func restoreFromTrash() async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        try IntegrationTestSupport.createDummyMedia(id: "undo-1", in: tempRoot)
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "undo-1", width: 640, height: 480), to: tempRoot)
        try IntegrationTestSupport.createDummyThumbnail(id: "undo-1", in: tempRoot)
        try MediaDeleteService.moveToTrash(filename: "undo-1.png", id: "undo-1", rootURL: tempRoot)

        try MediaDeleteService.restoreFromTrash(filename: "undo-1.png", id: "undo-1", rootURL: tempRoot)
        await SyncService().sync(rootURL: tempRoot, context: context)

        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.id == "undo-1" && item.width == 640)
        #expect(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("thumbnails/undo-1.jpg").path))
        #expect(throws: MediaDeleteService.DeleteError.self) {
            try MediaDeleteService.restoreFromTrash(filename: "undo-1.png", id: "undo-1", rootURL: tempRoot)
        }
    }

    @Test("A failed Undo leaves the files in the trash")
    func failedRestoreRollsBack() throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        try IntegrationTestSupport.createDummyMedia(id: "undo-2", in: tempRoot)
        try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: "undo-2"), to: tempRoot)
        try MediaDeleteService.moveToTrash(filename: "undo-2.png", id: "undo-2", rootURL: tempRoot)
        try FileManager.default.removeItem(at: tempRoot.appendingPathComponent("metadata"))

        #expect(throws: Error.self) {
            try MediaDeleteService.restoreFromTrash(filename: "undo-2.png", id: "undo-2", rootURL: tempRoot)
        }
        #expect(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent(".trash/images/undo-2.png").path))
        #expect(!FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("images/undo-2.png").path))
    }

    // MARK: - Old Trash Cleanup

    @Test("emptyOldTrash counts from deletion, not from the file's modification date")
    func emptyOldTrashCountsFromDeletion() throws {
        let fm = FileManager.default
        try IntegrationTestSupport.createDummyMedia(id: "old-1", in: tempRoot)
        let oldDate = Date(timeIntervalSinceNow: -365 * 24 * 3600)
        try fm.setAttributes(
            [.modificationDate: oldDate],
            ofItemAtPath: tempRoot.appendingPathComponent("images/old-1.png").path
        )
        try MediaDeleteService.moveToTrash(filename: "old-1.png", id: "old-1", rootURL: tempRoot)
        let trashed = tempRoot.appendingPathComponent(".trash/images/old-1.png")

        MediaDeleteService.emptyOldTrash(rootURL: tempRoot, olderThan: 30 * 24 * 3600)
        #expect(fm.fileExists(atPath: trashed.path))

        // A cutoff in the future makes the just-trashed file count as expired.
        MediaDeleteService.emptyOldTrash(rootURL: tempRoot, olderThan: -60)
        #expect(!fm.fileExists(atPath: trashed.path))
    }

    // MARK: - Trash + Sync Interaction

    @Test("Trashed item is not reimported by SyncService")
    @MainActor func trashThenSyncDoesNotReimport() async throws {
        // Create media + sidecar
        try IntegrationTestSupport.createDummyMedia(id: "trash-sync-1", in: tempRoot)
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "trash-sync-1"), to: tempRoot)

        // Move to trash — removes sidecar from metadata/
        try MediaDeleteService.moveToTrash(filename: "trash-sync-1.png", id: "trash-sync-1", rootURL: tempRoot)

        // Sync should NOT recreate the item (sidecar is gone from metadata/)
        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.isEmpty)
    }
}
