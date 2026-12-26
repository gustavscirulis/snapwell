import Foundation
import SwiftData
import Testing
@testable import Snapwell

@Suite(.tags(.integration, .sync))
struct DataCleanupSafetyTests {
    @Test("iCloud mode keeps a sidecar whose media has not arrived")
    func iCloudModeDoesNotDeleteSidecarWithMissingMedia() throws {
        let root = try IntegrationTestSupport.makeTempRoot()
        defer { IntegrationTestSupport.cleanup(root) }
        let storage = MediaStorageService(baseURL: root, isUsingiCloud: true)
        let sidecar = IntegrationTestSupport.makeSidecar(id: "cloud-sidecar")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: root)

        DataCleanupService.cleanOrphanedSidecars(storage: storage)

        #expect(FileManager.default.fileExists(
            atPath: storage.metadataDir.appendingPathComponent("cloud-sidecar.json").path
        ))
    }

    @Test("Local mode still removes a truly orphaned sidecar")
    func localModeStillDeletesTrulyOrphanedSidecar() throws {
        let root = try IntegrationTestSupport.makeTempRoot()
        defer { IntegrationTestSupport.cleanup(root) }
        let storage = MediaStorageService(baseURL: root)
        let sidecar = IntegrationTestSupport.makeSidecar(id: "local-sidecar")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: root)
        try IntegrationTestSupport.createDummyMedia(id: "another-item", in: root)

        DataCleanupService.cleanOrphanedSidecars(storage: storage)

        #expect(!FileManager.default.fileExists(
            atPath: storage.metadataDir.appendingPathComponent("local-sidecar.json").path
        ))
    }

    @Test("Local mode keeps everything when the originals folder is empty or gone", arguments: [true, false])
    @MainActor func localModeKeepsLibraryWithoutOriginals(folderExists: Bool) throws {
        let root = try IntegrationTestSupport.makeTempRoot()
        defer { IntegrationTestSupport.cleanup(root) }
        let storage = MediaStorageService(baseURL: root)
        let context = ModelContext(try TestContainer.create())
        context.insert(MediaItem(id: "kept", mediaType: .image, filename: "kept.png", width: 1, height: 1))
        context.saveOrLog()
        try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: "kept"), to: root)
        if !folderExists { try FileManager.default.removeItem(at: storage.mediaDir) }

        DataCleanupService.cleanOrphanedRecords(context: context, storage: storage)
        DataCleanupService.cleanOrphanedSidecars(storage: storage)

        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
        #expect(FileManager.default.fileExists(atPath: storage.metadataDir.appendingPathComponent("kept.json").path))
    }

    @Test("iCloud mode keeps a record whose media has not arrived")
    @MainActor func iCloudModeKeepsRecordWhoseMediaIsMissing() throws {
        let root = try IntegrationTestSupport.makeTempRoot()
        defer { IntegrationTestSupport.cleanup(root) }
        let storage = MediaStorageService(baseURL: root, isUsingiCloud: true)
        let context = ModelContext(try TestContainer.create())
        context.insert(MediaItem(
            id: "cloud-record",
            mediaType: .image,
            filename: "cloud-record.png",
            width: 100,
            height: 100
        ))
        context.saveOrLog()

        DataCleanupService.cleanOrphanedRecords(context: context, storage: storage)

        #expect(try context.fetch(FetchDescriptor<MediaItem>()).count == 1)
    }

    @Test("Moving the oldest library format keeps originals that couldn't be moved")
    @MainActor func failedMoveKeepsOriginals() throws {
        let root = try IntegrationTestSupport.makeTempRoot()
        let old = try IntegrationTestSupport.makeTempRoot()
        defer { IntegrationTestSupport.cleanup(root); IntegrationTestSupport.cleanup(old) }
        let storage = MediaStorageService(baseURL: root)
        let sidecars = MetadataSidecarService(storage: storage)
        let context = ModelContext(try TestContainer.create())
        context.insert(MediaItem(id: "old", mediaType: .image, filename: "old.png", width: 1, height: 1))
        context.insert(Space(id: "space", name: "Space", order: 0))
        context.saveOrLog()
        let original = old.appendingPathComponent("media/old.png")
        try FileManager.default.createDirectory(
            at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: original)
        try FileManager.default.removeItem(at: storage.mediaDir)

        try Data([2]).write(to: old.appendingPathComponent("media/unknown.png"))
        let first = MigrationService.migrateFromAppSupport(
            oldBase: old, context: context, storage: storage, sidecarService: sidecars)
        #expect(!first.isComplete && first.wroteMetadata)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(sidecars.readSidecar(id: "old") != nil)

        // Another device deletes the Space before the next try.
        #expect(sidecars.readSpaces().map(\.id) == ["space"])
        try IntegrationTestSupport.writeSpacesJSON(
            SidecarSpacesFile(spaces: [], allSpaceGuidance: nil, useAllSpaceGuidance: false), to: root)
        try FileManager.default.createDirectory(at: storage.mediaDir, withIntermediateDirectories: true)
        let retry = MigrationService.migrateFromAppSupport(
            oldBase: old, context: context, storage: storage, sidecarService: sidecars, isRetry: true)
        #expect(retry.isComplete)
        #expect(sidecars.readSpaces().isEmpty)
        #expect(FileManager.default.fileExists(atPath: storage.mediaDir.appendingPathComponent("old.png").path))
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: old.appendingPathComponent("media/unknown.png").path))
    }
}
