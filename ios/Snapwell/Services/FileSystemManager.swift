import Foundation
import SwiftUI
import SwiftData

@MainActor
class FileSystemManager: ObservableObject {
    /// Shared instance for use by SwiftData computed properties (set on app launch).
    static var shared: FileSystemManager?

    @Published var rootURL: URL?
    @Published var isAccessGranted = false
    @Published var isCheckingAccess = false
    @Published var iCloudContainerActive = false
    @Published var isUsingiCloud = false
    @Published var error: String?
    /// Goes up when local items join the open iCloud library, so it can be read again.
    @Published private(set) var migrationCount = 0
    private var isMigrating = false

    private let iCloudContainerID = "iCloud.co.SnapWell"

    var imagesDir: URL? { rootURL?.appendingPathComponent("images") }
    var metadataDir: URL? { rootURL?.appendingPathComponent("metadata") }
    var thumbnailsDir: URL? { rootURL?.appendingPathComponent("thumbnails") }

    /// Local storage path (used as fallback when iCloud is unavailable)
    var localStorageURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("Snapwell", isDirectory: true)
    }

    // MARK: - Access Restoration

    func restoreAccess() {
        if AutomationEnvironment.isEnabled {
            rootURL = AutomationEnvironment.rootURL
            isAccessGranted = true
            return
        }
        guard !isCheckingAccess else { return }
        isCheckingAccess = true

        Task.detached { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            let containerURL = fm.url(forUbiquityContainerIdentifier: self.iCloudContainerID)
            // Move items saved without iCloud first, or the first sync would drop them from the library.
            if let containerURL {
                _ = await self.migrateLocalLibrary(to: containerURL.appendingPathComponent("Documents", isDirectory: true))
            }

            await MainActor.run {
                if let containerURL {
                    let docsURL = containerURL.appendingPathComponent("Documents", isDirectory: true)
                    self.rootURL = docsURL
                    self.isUsingiCloud = true
                    self.iCloudContainerActive = true
                } else {
                    // The first import creates storage. Eager creation can hide a missing library.
                    self.rootURL = self.localStorageURL
                    self.isUsingiCloud = false
                    self.iCloudContainerActive = false
                }
                self.isAccessGranted = true
                self.error = nil
                self.isCheckingAccess = false
            }
        }
    }

    // MARK: - Silent iCloud Migration

    /// Check if iCloud became available and silently migrate local data.
    /// Safe to call repeatedly. Also retries items that an earlier launch couldn't move.
    func checkAndMigrateToiCloud(context: ModelContext) {
        guard !AutomationEnvironment.isEnabled else { return }
        guard isAccessGranted else { return }
        let wasUsingiCloud = isUsingiCloud

        Task.detached { [weak self] in
            guard let self else { return }
            let fm = FileManager.default

            // Check if iCloud is now available
            guard let containerURL = fm.url(forUbiquityContainerIdentifier: self.iCloudContainerID) else {
                return // Still no iCloud
            }

            let iCloudRoot = containerURL.appendingPathComponent("Documents", isDirectory: true)
            if wasUsingiCloud {
                let localRoot = await self.localStorageURL
                guard LocalToiCloudMigrationService.hasLibrary(at: localRoot) else { return }
            }

            // Run migration
            guard await self.migrateLocalLibrary(to: iCloudRoot) else { return }

            // Switch to iCloud
            await MainActor.run {
                guard !wasUsingiCloud else {
                    self.migrationCount += 1
                    return
                }
                self.rootURL = iCloudRoot
                self.isUsingiCloud = true
                self.iCloudContainerActive = true
                print("[FileSystemManager] Switched to iCloud storage")
            }
        }
    }

    private func migrateLocalLibrary(to iCloudRoot: URL) async -> Bool {
        guard !isMigrating else { return false }
        isMigrating = true
        defer { isMigrating = false }
        return await LocalToiCloudMigrationService.migrate(from: localStorageURL, to: iCloudRoot)
    }
}
