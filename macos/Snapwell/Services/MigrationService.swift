import Foundation
import SwiftData

/// Handles one-time migration of media files from Application Support to the iCloud container.
/// Bootstrapping SwiftData from iCloud sidecars (fresh install / database reset) is handled
/// by SyncWatcher.initialSync which runs asynchronously.
enum MigrationService {

    private static let migrationKey = "iCloudMigrationComplete_v1"
    private static let metadataWrittenKey = "iCloudMigrationMetadataWritten_v1"

    /// Run migration if needed. Call on app launch before starting SyncWatcher.
    @MainActor
    static func migrateIfNeeded(context: ModelContext) {
        let storage = MediaStorageService.shared

        // Only migrate if we're actually using iCloud
        guard storage.isUsingiCloud else { return }
        guard !UserDefaults.standard.bool(forKey: migrationKey) else { return }

        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let oldBase = appSupport.appendingPathComponent("Snapwell", isDirectory: true)
        let oldMediaDir = oldBase.appendingPathComponent("media", isDirectory: true)

        let hasOldData = fm.fileExists(atPath: oldMediaDir.path) && hasFiles(in: oldMediaDir)
        let hasSwiftDataRecords = (try? context.fetchCount(FetchDescriptor<MediaItem>())) ?? 0 > 0

        if hasOldData && hasSwiftDataRecords {
            // Existing Mac app user — move files from App Support to iCloud container
            let isRetry = UserDefaults.standard.bool(forKey: metadataWrittenKey)
            let result = migrateFromAppSupport(oldBase: oldBase, context: context, isRetry: isRetry)
            if result.wroteMetadata { UserDefaults.standard.set(true, forKey: metadataWrittenKey) }
            guard result.isComplete else { return }
        }
        // Note: if SwiftData is empty but sidecars exist in iCloud (fresh install or DB reset),
        // SyncWatcher.initialSync handles it asynchronously with UI yielding.

        UserDefaults.standard.set(true, forKey: migrationKey)
    }

    /// Items added while iCloud was unavailable are in Application Support. Move them into the
    /// iCloud library before sync compares it with the store. Unmoved items are retried next launch.
    static func moveLocalLibraryToiCloud(storage: MediaStorageService = .shared) async {
        guard storage.isUsingiCloud, !AutomationEnvironment.isEnabled else { return }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let local = appSupport.appendingPathComponent("Snapwell", isDirectory: true)
        await SpaceCanvasStore.shared.adoptLayouts(from: local)
        await SpaceFiller.shared.store.adoptRules(from: local)
        await ImageCommentStore.shared.adoptComments(from: local)
        guard LocalToiCloudMigrationService.hasLibrary(at: local) else { return }
        await LocalToiCloudMigrationService.migrate(from: local, to: storage.baseURL)
    }

    // MARK: - Migrate from Application Support

    /// Not complete when a file couldn't be moved. The old folders then stay for the next launch.
    /// A retry only moves files. Other devices may have changed what the first try wrote.
    @MainActor
    static func migrateFromAppSupport(
        oldBase: URL, context: ModelContext, storage: MediaStorageService = .shared,
        sidecarService: MetadataSidecarService = .shared, isRetry: Bool = false
    ) -> (isComplete: Bool, wroteMetadata: Bool) {
        let fm = FileManager.default

        let oldMediaDir = oldBase.appendingPathComponent("media", isDirectory: true)
        let oldThumbDir = oldBase.appendingPathComponent("thumbnails", isDirectory: true)

        guard let items = try? context.fetch(FetchDescriptor<MediaItem>()) else { return (false, false) }

        var migrated = 0
        var failed = 0
        var wroteMetadata = true
        for item in items {
            let sidecarURL = storage.metadataDir.appendingPathComponent("\(item.id).json")
            let hasSidecar = ICloudFile.entryURL(for: sidecarURL) != nil
            // Another device deleted this item since the first try.
            if isRetry, !hasSidecar { continue }

            let oldMediaURL = oldMediaDir.appendingPathComponent(item.filename)
            let newMediaURL = storage.mediaDir.appendingPathComponent(item.filename)

            // Move media file if it exists in old location and not yet in new
            if fm.fileExists(atPath: oldMediaURL.path) && !fm.fileExists(atPath: newMediaURL.path) {
                do {
                    try fm.moveItem(at: oldMediaURL, to: newMediaURL)
                } catch {
                    print("[Migration] Failed to move media \(item.filename): \(error)")
                    // The sidecar below keeps the item in the library until the next try.
                    failed += 1
                }
            }

            // Move thumbnail
            let oldThumbURL = oldThumbDir.appendingPathComponent("\(item.id).jpg")
            let newThumbURL = storage.thumbnailDir.appendingPathComponent("\(item.id).jpg")
            if fm.fileExists(atPath: oldThumbURL.path) && !fm.fileExists(atPath: newThumbURL.path) {
                try? fm.moveItem(at: oldThumbURL, to: newThumbURL)
            }

            // Write JSON sidecar, unless another device already did
            if !hasSidecar {
                sidecarService.writeSidecar(for: item)
                if !fm.fileExists(atPath: sidecarURL.path) { wroteMetadata = false }
            }
            migrated += 1
        }

        // Write spaces.json
        if !isRetry, let spaces = try? context.fetch(FetchDescriptor<Space>()) {
            sidecarService.writeSpaces(spaces)
        }

        if migrated > 0 {
            print("[Migration] Migrated \(migrated) items from Application Support to iCloud container")
        }

        guard failed == 0, wroteMetadata else { return (false, wroteMetadata) }

        // Clean up old directories (keep SwiftData store)
        // An original that isn't in the library stays, in case it's the only copy.
        for item in items where fm.fileExists(atPath: storage.mediaDir.appendingPathComponent(item.filename).path) {
            try? fm.removeItem(at: oldMediaDir.appendingPathComponent(item.filename))
        }
        if !hasFiles(in: oldMediaDir) { try? fm.removeItem(at: oldMediaDir) }
        try? fm.removeItem(at: oldThumbDir)
        let oldQueueDir = oldBase.appendingPathComponent("queue", isDirectory: true)
        try? fm.removeItem(at: oldQueueDir)
        let oldTrashDir = oldBase.appendingPathComponent(".trash", isDirectory: true)
        try? fm.removeItem(at: oldTrashDir)
        return (true, true)
    }

    // MARK: - Helpers

    private static func hasFiles(in dir: URL, ext: String? = nil) -> Bool {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return false }
        if let ext {
            return files.contains { $0.pathExtension == ext }
        }
        return files.contains { !$0.lastPathComponent.hasPrefix(".") }
    }
}
