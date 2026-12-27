import Foundation
import Observation
import SwiftData
#if os(iOS)
import UIKit
#endif

/// Where backups go, when the last one was made, and the backup or restore that is running.
/// Settings shows it, and the Mac app keeps one running in the background.
@Observable
@MainActor
final class LibraryBackupController {
    struct Library {
        let root: URL
        let isUsingiCloud: Bool
    }

    enum Activity: Equatable {
        case backingUp(LibraryBackupProgress)
        case restoring(LibraryBackupProgress)
    }

    private enum Key {
        static let bookmark = "backupLocationBookmark"
        static let name = "backupLocationName"
        static let isInICloud = "backupLocationIsInICloud"
        static let last = "lastLibraryBackup"
        static let automatic = "backsUpAutomatically"
        static let owner = "backupDeviceID"
    }

    private(set) var activity: Activity?
    private(set) var locationName: String?
    private(set) var isLocationInICloud = false
    /// Remembered on this device, so that it shows while the drive is disconnected.
    private(set) var lastBackup: BackupSummary?
    private(set) var errorMessage: String?
    var isAutomatic: Bool {
        didSet { defaults.set(isAutomatic, forKey: Key.automatic) }
    }

    /// Goes up after a restore, so that the apps read the library again.
    private(set) var restoreCount = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let library: @MainActor () -> Library?
    /// Saves edits that aren't in the library's files yet.
    @ObservationIgnored private let saveEdits: @MainActor () -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var schedule: Task<Void, Never>?
    /// How many restore sheets are reading a backup. An automatic one could remove it meanwhile.
    @ObservationIgnored private var openSources = 0
    @ObservationIgnored private weak var context: ModelContext?

    init(
        defaults: UserDefaults = .standard, library: @escaping @MainActor () -> Library?,
        saveEdits: @escaping @MainActor () -> Void = {}
    ) {
        self.defaults = defaults
        self.library = library
        self.saveEdits = saveEdits
        locationName = defaults.string(forKey: Key.name)
        isLocationInICloud = defaults.bool(forKey: Key.isInICloud)
        isAutomatic = defaults.object(forKey: Key.automatic) as? Bool ?? true
        lastBackup = defaults.data(forKey: Key.last).flatMap { try? JSONDecoder().decode(BackupSummary.self, from: $0) }
    }

    var hasLocation: Bool { locationName != nil }
    var isBusy: Bool { activity != nil }

    /// A backup that stopped happening without anyone noticing is worse than none.
    func isOverdue(now: Date = .now) -> Bool {
        lastBackup.map { now.timeIntervalSince($0.checkedAt) > 7 * 86_400 } ?? false
    }

    // MARK: - Location

    /// Call with a folder that someone just picked. Starts the first backup.
    func chooseLocation(_ url: URL) {
        guard !isBusy else { return }
        let accesses = url.startAccessingSecurityScopedResource()
        defer { if accesses { url.stopAccessingSecurityScopedResource() } }
        let folder = BackupFolder.locate(in: url)
        do {
            if let library = library(), BackupFolder.isInside(folder.root, library.root) {
                throw LibraryBackupError.locationInLibrary
            }
            #if os(macOS)
            let bookmark = try url.bookmarkData(options: .withSecurityScope)
            #else
            let bookmark = try url.bookmarkData()
            #endif
            defaults.set(bookmark, forKey: Key.bookmark)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        // The folder that Snapwell makes says less than the place it is in.
        let place = url.lastPathComponent == BackupFolder.folderName ? url.deletingLastPathComponent() : url
        let name = FileManager.default.displayName(atPath: place.path)
        locationName = name
        defaults.set(name, forKey: Key.name)
        isLocationInICloud = FileManager.default.isUbiquitousItem(at: url)
        defaults.set(isLocationInICloud, forKey: Key.isInICloud)
        setLastBackup(nil)
        backUp()
    }

    private func setLastBackup(_ backup: BackupSummary?) {
        lastBackup = backup
        defaults.set(backup.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.last)
    }

    /// Nil when the drive isn't connected. The caller has to stop accessing it.
    private func openLocation() async -> URL? {
        guard let bookmark = defaults.data(forKey: Key.bookmark) else { return nil }
        // A network drive can take long to answer.
        let resolved = await Task.detached { () -> (url: URL, isStale: Bool)? in
            var isStale = false
            #if os(macOS)
            let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI, .withoutMounting]
            #else
            let options: URL.BookmarkResolutionOptions = []
            #endif
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &isStale),
                  url.startAccessingSecurityScopedResource() else { return nil }
            guard (try? url.checkResourceIsReachable()) == true else {
                url.stopAccessingSecurityScopedResource()
                return nil
            }
            return (url, isStale)
        }.value
        guard let resolved else { return nil }
        if resolved.isStale {
            #if os(macOS)
            let renewed = try? resolved.url.bookmarkData(options: .withSecurityScope)
            #else
            let renewed = try? resolved.url.bookmarkData()
            #endif
            if let renewed { defaults.set(renewed, forKey: Key.bookmark) }
        }
        return resolved.url
    }

    // MARK: - Backing up

    func backUp() { startBackup(isAutomatic: false) }

    func cancel() { task?.cancel() }

    private func startBackup(isAutomatic: Bool) {
        guard !isBusy, hasLocation, let library = library() else { return }
        activity = .backingUp(LibraryBackupProgress())
        errorMessage = nil
        saveEdits()
        let owner = deviceID, device = Self.deviceName
        task = Task {
            let stayAwake = StayAwake(isAutomatic: isAutomatic)
            defer {
                stayAwake.end()
                activity = nil
                task = nil
            }
            guard let location = await openLocation() else {
                // Expected while a drive is away. Settings shows how old the last backup is.
                if !isAutomatic { errorMessage = LibraryBackupError.locationUnavailable.localizedDescription }
                return
            }
            defer { location.stopAccessingSecurityScopedResource() }
            let backup = LibraryBackup(
                library: library.root, isUsingiCloud: library.isUsingiCloud, destination: .locate(in: location),
                device: device, owner: owner, keepsOriginals: ICloudDownloadPreferences.keepsOriginals
            )
            do {
                setLastBackup(try await backup.run { progress in
                    Task { @MainActor [weak self] in self?.show(progress) }
                })
            } catch is CancellationError {
            } catch LibraryBackupError.emptyLibrary where isAutomatic {
            } catch {
                print("[Backup] Failed: \(error)")
                errorMessage = error.localizedDescription
            }
        }
    }

    private func show(_ progress: LibraryBackupProgress) {
        switch activity {
        case .backingUp: activity = .backingUp(progress)
        case .restoring: activity = .restoring(progress)
        case nil: break
        }
    }

    /// Whether the daily backup should run now.
    func isDue(now: Date = .now) -> Bool {
        guard isAutomatic, hasLocation, !isBusy, openSources == 0 else { return false }
        // Less than a day, so that it doesn't move later every day.
        return lastBackup.map { now.timeIntervalSince($0.checkedAt) > 20 * 3600 } ?? true
    }

    /// Checks regularly while the app is open, also for a drive that was connected again.
    func startAutomaticBackups() {
        guard schedule == nil, !AutomationEnvironment.isEnabled else { return }
        schedule = Task { [weak self] in
            // Launch has more urgent work.
            try? await Task.sleep(for: .seconds(120))
            while !Task.isCancelled {
                if let self, self.isDue() { self.startBackup(isAutomatic: true) }
                try? await Task.sleep(for: .seconds(900))
            }
        }
    }

    private var deviceID: String {
        if let id = defaults.string(forKey: Key.owner) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Key.owner)
        return id
    }

    private static var deviceName: String {
        #if os(iOS)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    // MARK: - Restoring

    /// Backups that are open for restoring. Close it when done.
    @MainActor
    final class Source {
        let folder: BackupFolder
        let backups: [BackupSummary]
        private var url: URL?
        private let onClose: () -> Void

        fileprivate init(url: URL, folder: BackupFolder, backups: [BackupSummary], onClose: @escaping () -> Void) {
            self.url = url
            self.onClose = onClose
            self.folder = folder
            self.backups = backups
        }

        func close() {
            guard let url else { return }
            url.stopAccessingSecurityScopedResource()
            self.url = nil
            onClose()
        }
    }

    /// Opens the backups at a folder that someone picked, or at the usual location.
    func openBackups(at picked: URL? = nil) async throws -> Source {
        let url: URL
        if let picked {
            guard picked.startAccessingSecurityScopedResource() else { throw LibraryBackupError.locationUnavailable }
            url = picked
        } else {
            guard let location = await openLocation() else { throw LibraryBackupError.locationUnavailable }
            url = location
        }
        let folder = BackupFolder.locate(in: url)
        do {
            let backups = try await Task.detached { try folder.summaries() }.value
            guard !backups.isEmpty else { throw LibraryBackupError.noBackups }
            openSources += 1
            return Source(url: url, folder: folder, backups: backups) { [weak self] in self?.openSources -= 1 }
        } catch {
            url.stopAccessingSecurityScopedResource()
            throw error
        }
    }

    func plan(for backup: BackupSummary, in source: Source) async throws -> RestorePlan {
        saveEdits()
        return try await restorer(for: source).plan(for: backup)
    }

    /// Whether the open library is in iCloud, where a new device may not list everything yet.
    var isLibraryInICloud: Bool { library()?.isUsingiCloud == true }

    private func restorer(for source: Source) throws -> LibraryRestore {
        guard let library = library() else { throw LibraryBackupError.libraryUnavailable }
        let context = context
        return LibraryRestore(
            library: library.root, isUsingiCloud: library.isUsingiCloud, source: source.folder, store: { context })
    }

    func restore(
        _ plan: RestorePlan, from source: Source, itemIDs: Set<String>, spaceIDs: Set<String>,
        includesDetails: Bool, context: ModelContext
    ) async throws -> RestoreResult {
        guard !isBusy else { throw LibraryBackupError.inUse }
        self.context = context
        let restorer = try restorer(for: source)
        activity = .restoring(LibraryBackupProgress(total: itemIDs.count))
        let stayAwake = StayAwake(isAutomatic: false)
        defer {
            stayAwake.end()
            activity = nil
            // Also after stopping halfway, because what was restored is in the library.
            restoreCount += 1
        }
        return try await restorer.restore(
            plan, itemIDs: itemIDs, spaceIDs: spaceIDs, includesDetails: includesDetails
        ) { progress in
            Task { @MainActor [weak self] in self?.show(progress) }
        }
    }
}

/// Keeps the device from sleeping while files are copied.
@MainActor
private final class StayAwake {
    #if os(iOS)
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    init(isAutomatic: Bool) {
        UIApplication.shared.isIdleTimerDisabled = true
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    func end() {
        UIApplication.shared.isIdleTimerDisabled = false
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
    #else
    private let activity: any NSObjectProtocol

    init(isAutomatic: Bool) {
        activity = ProcessInfo.processInfo.beginActivity(
            options: isAutomatic ? .background : .userInitiated, reason: "Copying the Snapwell library")
    }

    func end() { ProcessInfo.processInfo.endActivity(activity) }
    #endif
}
