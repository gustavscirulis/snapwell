import Foundation
import SwiftData
import AppKit

/// Watches the metadata/ directory for JSON sidecars arriving via iCloud from other devices.
/// When new or updated sidecars are detected, imports them into SwiftData.
///
/// File I/O (JSON reads, file-existence checks, iCloud download triggers) runs on background
/// threads via `Task.detached`. SwiftData mutations stay on `@MainActor`.
@MainActor
final class SyncWatcher {
    private var metadataSource: DispatchSourceFileSystemObject?
    private var mediaSource: DispatchSourceFileSystemObject?
    private var thumbnailSource: DispatchSourceFileSystemObject?
    private var spacesSource: DispatchSourceFileSystemObject?
    private var metadataFD: Int32 = -1
    private var mediaFD: Int32 = -1
    private var spacesFD: Int32 = -1
    private var debounceTask: Task<Void, Never>?
    private var spacesDebounceTask: Task<Void, Never>?
    private var thumbnailDebounceTask: Task<Void, Never>?
    private var pendingRetryTask: Task<Void, Never>?
    private var originalDownloadTask: Task<Void, Never>?
    private var pendingRetryAttempt = 0
    private var knownSidecarIds: [String: Date] = [:]
    private var pendingSidecarIds = Set<String>()
    private var awaitingMediaIds = Set<String>()
    private var pendingThumbnailDownloads = false
    private var availableThumbnailIds = Set<String>()
    private var thumbnailScanGeneration = 0
    private var context: ModelContext?
    private let embeddedVideoMetadataBackfill = EmbeddedVideoMetadataBackfill()
    /// When true, ignore file-system events (we caused them ourselves).
    private var suppressingLocalChanges = false

    let storage: MediaStorageService
    let sidecarService: MetadataSidecarService
    let downloadRequester: any DownloadRequesting

    init(
        storage: MediaStorageService = .shared,
        sidecarService: MetadataSidecarService = .shared,
        downloadRequester: any DownloadRequesting = DownloadRequester.shared
    ) {
        self.storage = storage
        self.sidecarService = sidecarService
        self.downloadRequester = downloadRequester
    }

    /// Called when new items without analysis are imported via sync.
    var onNewUnanalyzedItems: (([String]) -> Void)?

    // MARK: - Background I/O Types

    /// Sendable bridge carrying file-derived data from background thread to main actor.
    private struct SidecarImportData: Sendable {
        let id: String
        let sidecar: SidecarMetadata
        let mediaType: MediaType
        let filename: String
        let mediaState: DownloadState
        let needsThumbnail: Bool
    }

    // MARK: - Public API

    /// Call BEFORE local mutations that write sidecar/spaces files.
    func beginLocalChange() {
        suppressingLocalChanges = true
    }

    /// Call AFTER local mutations complete. Updates known state so the watcher
    /// won't react to our own file changes when suppression ends.
    func endLocalChange() {
        updateKnownSidecars(Self.currentSidecarIdsWithDatesFromDisk(storage: storage))
        // Keep suppressed briefly to outlast any DispatchSource events
        // that are already queued from our write.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.suppressingLocalChanges = false
        }
    }

    func startWatching(context: ModelContext) {
        stopWatching()
        self.context = context

        updateKnownSidecars(Self.currentSidecarIdsWithDatesFromDisk(storage: storage))

        let downloads = NotificationCenter.default.notifications(named: .originalDownloaded, object: storage)
        originalDownloadTask = Task { [weak self] in
            for await notification in downloads {
                if let id = notification.userInfo?["itemId"] as? String {
                    self?.awaitingMediaIds.insert(id)
                }
                self?.scheduleSync()
            }
        }

        // Watch metadata/ directory — use main queue so event handler is
        // already on the main thread, avoiding cross-isolation captures.
        metadataFD = open(storage.metadataDir.path, O_EVTONLY)
        if metadataFD >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: metadataFD,
                eventMask: .write,
                queue: .main
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    self?.scheduleSync()
                }
            }
            let fd = metadataFD
            source.setCancelHandler { close(fd) }
            source.resume()
            metadataSource = source
        }

        // Media materialization does not touch the sidecar, so it needs its own
        // watcher to re-evaluate pending imports immediately.
        mediaFD = open(storage.mediaDir.path, O_EVTONLY)
        if mediaFD >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: mediaFD,
                eventMask: .write,
                queue: .main
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    self?.scheduleSync()
                }
            }
            let fd = mediaFD
            source.setCancelHandler { close(fd) }
            source.resume()
            mediaSource = source
        }

        // A thumbnail can arrive after its sidecar and original.
        if storage.isUsingiCloud {
            let fd = open(storage.thumbnailDir.path, O_EVTONLY)
            if fd >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd, eventMask: .write, queue: .main
                )
                source.setEventHandler { [weak self] in
                    Task { @MainActor in self?.scheduleThumbnailSync() }
                }
                source.setCancelHandler { close(fd) }
                source.resume()
                thumbnailSource = source
            }
            scheduleThumbnailSync()
        }

        // Watch base directory for spaces.json changes
        spacesFD = open(storage.baseURL.path, O_EVTONLY)
        if spacesFD >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: spacesFD,
                eventMask: .write,
                queue: .main
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    self?.scheduleSyncSpaces()
                }
            }
            let fd = spacesFD
            source.setCancelHandler { close(fd) }
            source.resume()
            spacesSource = source
        }

        schedulePendingRetryIfNeeded()
        scheduleEmbeddedVideoMetadataBackfill(context: context)
    }

    func stopWatching() {
        embeddedVideoMetadataBackfill.cancel()
        metadataSource?.cancel()
        metadataSource = nil
        metadataFD = -1
        mediaSource?.cancel()
        mediaSource = nil
        mediaFD = -1
        thumbnailSource?.cancel()
        thumbnailSource = nil
        spacesSource?.cancel()
        spacesSource = nil
        spacesFD = -1
        debounceTask?.cancel()
        spacesDebounceTask?.cancel()
        thumbnailDebounceTask?.cancel()
        thumbnailDebounceTask = nil
        thumbnailScanGeneration += 1
        pendingRetryTask?.cancel()
        pendingRetryTask = nil
        originalDownloadTask?.cancel()
        originalDownloadTask = nil
        context = nil
    }

    /// Perform an initial sync on launch — picks up items that arrived via iCloud while the app was closed.
    func initialSync(context: ModelContext) async {
        self.context = context
        iCloudDownloadManager.shared.ensureIndexDownloaded(
            storage: storage,
            downloadRequester: downloadRequester
        )
        async let thumbnails: Void = syncThumbnails()
        await syncSpaces()          // Spaces FIRST so items can resolve space IDs
        await thumbnails
        await syncMetadataAsync()
    }

    /// Force a full re-sync by clearing cached state so every file on disk is re-evaluated.
    /// Handles additions, modifications, and deletions. Use on app focus to catch iCloud changes
    /// that DispatchSource may have missed.
    func resyncFromDisk() async {
        knownSidecarIds = [:]
        iCloudDownloadManager.shared.ensureIndexDownloaded(
            storage: storage,
            downloadRequester: downloadRequester
        )
        async let thumbnails: Void = syncThumbnails()
        await syncSpaces()
        await thumbnails
        await syncMetadata()
    }

    // MARK: - Debouncing

    private func scheduleSync() {
        guard !suppressingLocalChanges else { return }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, !self.suppressingLocalChanges else { return }
            await self.syncMetadata()
        }
    }

    private func scheduleSyncSpaces() {
        guard !suppressingLocalChanges else { return }
        spacesDebounceTask?.cancel()
        spacesDebounceTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, !self.suppressingLocalChanges else { return }
            await self.syncSpaces()
        }
    }

    private func scheduleThumbnailSync() {
        thumbnailDebounceTask?.cancel()
        thumbnailDebounceTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(1.5)) }
            catch { return }
            await self?.syncThumbnails()
        }
    }

    private func syncThumbnails() async {
        thumbnailScanGeneration += 1
        let generation = thumbnailScanGeneration
        let scan = await iCloudDownloadManager.shared.prefetchThumbnails(
            storage: storage, downloadRequester: downloadRequester
        )
        guard !Task.isCancelled, context != nil, generation == thumbnailScanGeneration else { return }
        if let scan {
            let newlyAvailable = scan.availableIDs.subtracting(availableThumbnailIds)
            availableThumbnailIds = scan.availableIDs
            pendingThumbnailDownloads = scan.hasPending
            if !newlyAvailable.isEmpty {
                NotificationCenter.default.post(name: .thumbnailsRegenerated, object: newlyAvailable)
            }
        }
        updatePendingRetry()
    }

    private func requestDownloads(for changes: GatheredChanges) {
        for url in Set(changes.metadataDownloadURLs) {
            downloadRequester.requestDownload(for: url)
        }
        if storage.keepsOriginalsDownloaded {
            downloadRequester.enqueueDownloads(changes.mediaDownloadURLs, kind: .original)
        }
    }

    private func updateKnownSidecars(_ currentDates: [String: Date]) {
        knownSidecarIds = currentDates.filter { !pendingSidecarIds.contains($0.key) }
    }

    private func finishSync(_ changes: GatheredChanges) {
        pendingSidecarIds = changes.pendingIds
        awaitingMediaIds = changes.awaitingMediaIds
        updateKnownSidecars(changes.currentDates)
        updatePendingRetry()
    }

    private func updatePendingRetry() {
        if !pendingThumbnailDownloads && !hasPendingMetadataOrOriginals {
            pendingRetryTask?.cancel()
            pendingRetryTask = nil
            pendingRetryAttempt = 0
        } else {
            schedulePendingRetryIfNeeded()
        }
    }

    private var hasPendingMetadataOrOriginals: Bool {
        !pendingSidecarIds.isEmpty || (storage.keepsOriginalsDownloaded && !awaitingMediaIds.isEmpty)
    }

    private func schedulePendingRetryIfNeeded() {
        guard pendingThumbnailDownloads || hasPendingMetadataOrOriginals,
              pendingRetryTask == nil, context != nil else { return }
        let delays: [Duration] = [.seconds(5), .seconds(10), .seconds(20), .seconds(30)]
        let delay = delays[min(pendingRetryAttempt, delays.count - 1)]
        pendingRetryAttempt += 1

        pendingRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.pendingRetryTask = nil
            guard !self.suppressingLocalChanges else {
                self.schedulePendingRetryIfNeeded()
                return
            }
            if self.pendingThumbnailDownloads { await self.syncThumbnails() }
            if self.hasPendingMetadataOrOriginals { await self.syncMetadata() }
        }
    }

    // MARK: - Metadata Sync

    /// Result of gathering file changes on a background thread.
    private struct GatheredChanges: Sendable {
        let newItems: [SidecarImportData]
        let updates: [SidecarMetadata]
        let deletedIds: Set<String>
        let currentDates: [String: Date]
        let pendingIds: Set<String>
        let awaitingMediaIds: Set<String>
        let metadataDownloadURLs: [URL]
        let mediaDownloadURLs: [URL]
    }

    /// Shared Phase 1: Gather all file-derived changes on a background thread.
    ///
    /// Deletions are detected by diffing the persisted SwiftData records against disk rather
    /// than against `knownSidecarIds`, which is in-memory only and therefore empty on launch
    /// and after `resyncFromDisk()`. Diffing the store is what lets a deletion made on another
    /// device while this app was closed be noticed at all. Mirrors `SyncService.sync` on iOS.
    private func gatherChangesFromDisk() async -> GatheredChanges {
        let knownDates = knownSidecarIds
        let storage = self.storage
        let sidecarService = self.sidecarService
        let persistedIds = persistedItemIds()
        let previouslyAwaitedMedia = awaitingMediaIds

        return await Task.detached(priority: .userInitiated) {
            let scannedMetadata = ContainerScanner.scanMetadata(
                storage.metadataDir,
                isUsingiCloud: storage.isUsingiCloud
            )
            let metadataFiles = scannedMetadata ?? [:]
            let mediaFiles = ContainerScanner.scanMedia(
                storage.mediaDir,
                isUsingiCloud: storage.isUsingiCloud
            ) ?? [:]
            let currentDates = metadataFiles.mapValues(\.modDate)
            let currentIds = Set(currentDates.keys)
            let knownIds = Set(knownDates.keys)
            // An online-only item is already in the library. Revisit it when its
            // original becomes available, without polling or fetching it for sync.
            var awaitingMediaIds = previouslyAwaitedMedia
            if scannedMetadata != nil {
                awaitingMediaIds.formIntersection(currentIds)
            }
            let arrivedMediaIds = awaitingMediaIds.filter { mediaFiles[$0]?.state == .downloaded }
            let newIds = currentIds.subtracting(knownIds).union(arrivedMediaIds)
            var pendingIds = Set<String>()
            var metadataDownloadURLs: [URL] = []

            // Detect modified sidecars (existing IDs whose mod date changed)
            var modifiedIds: Set<String> = []
            for id in currentIds.intersection(knownIds).subtracting(newIds) {
                if let currentDate = currentDates[id],
                   let knownDate = knownDates[id],
                   currentDate > knownDate {
                    modifiedIds.insert(id)
                }
            }

            var newItems: [SidecarImportData] = []
            newItems.reserveCapacity(newIds.count)
            for id in newIds {
                guard let metadataFile = metadataFiles[id] else { continue }
                guard metadataFile.state == .downloaded else {
                    pendingIds.insert(id)
                    metadataDownloadURLs.append(metadataFile.url)
                    continue
                }
                guard let mediaFile = mediaFiles[id], mediaFile.state != .notPresent else {
                    pendingIds.insert(id)
                    continue
                }
                guard let data = Self.gatherSidecarData(
                    id: id,
                    mediaFile: mediaFile,
                    storage: storage,
                    sidecarService: sidecarService
                ) else {
                    if storage.isUsingiCloud {
                        pendingIds.insert(id)
                        metadataDownloadURLs.append(metadataFile.url)
                    }
                    continue
                }
                if mediaFile.state == .downloading {
                    awaitingMediaIds.insert(id)
                } else {
                    awaitingMediaIds.remove(id)
                }
                newItems.append(data)
            }

            var updates: [SidecarMetadata] = []
            for id in modifiedIds {
                guard metadataFiles[id]?.state == .downloaded else {
                    pendingIds.insert(id)
                    if let url = metadataFiles[id]?.url { metadataDownloadURLs.append(url) }
                    continue
                }
                if let sidecar = sidecarService.readSidecar(id: id) {
                    updates.append(sidecar)
                }
            }

            // Any persisted item whose sidecar is gone from disk was deleted elsewhere. A
            // present-but-still-downloading placeholder is in `currentIds`, so it protects its
            // own record. `.trash/` counts as gone: it lives inside the shared container, so a
            // sidecar sitting there was trashed by *some* device — a local delete already
            // removed its own record under change suppression, and undo restores the sidecar
            // to `metadata/` before re-inserting. A nil scan means the directory was unreadable
            // rather than emptied; acting on that would wipe the whole library.
            var deletedIds: Set<String> = []
            if scannedMetadata != nil {
                deletedIds = persistedIds.subtracting(currentIds)
            } else if !persistedIds.isEmpty {
                print("[SyncWatcher] metadata/ unreadable — skipping deletion pass for \(persistedIds.count) records")
            }

            return GatheredChanges(
                newItems: newItems, updates: updates,
                deletedIds: deletedIds, currentDates: currentDates,
                pendingIds: pendingIds, awaitingMediaIds: awaitingMediaIds,
                metadataDownloadURLs: metadataDownloadURLs,
                mediaDownloadURLs: awaitingMediaIds.compactMap { id in
                    guard let file = mediaFiles[id], file.state == .downloading else { return nil }
                    return file.url
                }
            )
        }.value
    }

    /// Initial sync on launch — gathers then applies in batches with yielding.
    private func syncMetadataAsync() async {
        guard let context else { return }

        let changes = await gatherChangesFromDisk()
        guard !Task.isCancelled, self.context === context else { return }
        requestDownloads(for: changes)
        guard let spacesByID = membershipLookup(in: context) else {
            deferMetadataChanges(changes)
            return
        }

        // Apply to SwiftData on main actor, in batches
        if !changes.newItems.isEmpty {
            print("[SyncWatcher] Initial sync: importing \(changes.newItems.count) items...")
            var count = 0
            for (index, data) in changes.newItems.enumerated() {
                let result = applyImport(data, spacesByID: spacesByID)
                if result.inserted { count += 1 }
                if (index + 1) % 20 == 0 {
                    if context.hasChanges { context.saveOrLog() }
                    await Task.yield()
                    guard !Task.isCancelled, self.context === context else { return }
                }
            }
            print("[SyncWatcher] Initial sync complete: imported \(count) items")
        }

        for update in changes.updates {
            applyUpdate(update, spacesByID: spacesByID)
        }

        for id in changes.deletedIds {
            removeItemFromContext(id: id)
        }

        context.saveOrLog()
        finishSync(changes)
    }

    /// Ongoing sync — triggered by DispatchSource after debounce.
    func syncMetadata() async {
        guard let context else { return }

        let changes = await gatherChangesFromDisk()
        guard !Task.isCancelled, self.context === context else { return }
        requestDownloads(for: changes)
        guard let spacesByID = membershipLookup(in: context) else {
            deferMetadataChanges(changes)
            return
        }

        var unanalyzedIds: [String] = []
        for data in changes.newItems {
            let result = applyImport(data, spacesByID: spacesByID)
            if result.needsAnalysis, result.inserted || awaitingMediaIds.contains(data.id) {
                unanalyzedIds.append(data.id)
            }
        }

        for update in changes.updates {
            applyUpdate(update, spacesByID: spacesByID)
        }

        for id in changes.deletedIds {
            removeItemFromContext(id: id)
        }

        if !changes.newItems.isEmpty || !changes.updates.isEmpty || !changes.deletedIds.isEmpty {
            context.saveOrLog()
        }

        if !unanalyzedIds.isEmpty {
            onNewUnanalyzedItems?(unanalyzedIds)
        }

        finishSync(changes)
        scheduleEmbeddedVideoMetadataBackfill(context: context)
    }

    private func scheduleEmbeddedVideoMetadataBackfill(context: ModelContext) {
        embeddedVideoMetadataBackfill.schedule(
            rootURL: storage.baseURL, context: context, isUsingiCloud: storage.isUsingiCloud,
            downloadRequester: downloadRequester,
            downloadOriginals: false,
            isCurrent: { [weak self] in self?.context === context },
            write: { [sidecarService] id, metadata in
                sidecarService.writeEmbeddedVideoMetadata(metadata, id: id)
            },
            onTagsAdded: { item in
                NotificationCenter.default.post(name: .searchIndexItemChanged, object: nil, userInfo: ["itemId": item.id])
            }
        )
    }

    /// Apply pre-gathered sidecar data to SwiftData. No file I/O — only model operations.
    private struct ImportResult {
        let inserted: Bool
        let needsAnalysis: Bool
    }

    private func applyImport(_ data: SidecarImportData, spacesByID: [String: Space]) -> ImportResult {
        guard let context else { return ImportResult(inserted: false, needsAnalysis: false) }

        let dataId = data.id
        let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == dataId })
        if let existing = try? context.fetch(descriptor), let existingItem = existing.first {
            reconcile(existingItem, from: data.sidecar, spacesByID: spacesByID)
            if data.mediaState == .downloaded, data.needsThumbnail {
                generateThumbnail(for: data)
            }
            return ImportResult(
                inserted: false,
                needsAnalysis: data.mediaState == .downloaded
                    && existingItem.analysisResult == nil && existingItem.analysisError == nil
            )
        }

        let item = MediaItem(
            id: data.id,
            mediaType: data.mediaType,
            filename: data.filename,
            width: data.sidecar.width,
            height: data.sidecar.height,
            createdAt: data.sidecar.createdAt,
            duration: data.sidecar.duration
        )

        item.sourceURL = data.sidecar.sourceURL
        item.embeddedVideoMetadata = data.sidecar.embeddedVideoMetadata

        item.setMembership(spaces(for: data.sidecar.normalizedSpaceIDs, in: spacesByID))

        if let imageContext = data.sidecar.imageContext, !imageContext.isEmpty {
            let patterns = (data.sidecar.patterns ?? []).map { PatternTag(name: $0.name, confidence: $0.confidence) }
            item.analysisResult = AnalysisResult(
                imageContext: imageContext,
                imageSummary: data.sidecar.imageSummary ?? "",
                patterns: patterns,
                analyzedAt: data.sidecar.analyzedAt ?? .now,
                provider: "synced",
                model: "icloud-sync"
            )
        }

        context.insert(item)

        if data.mediaState == .downloaded, data.needsThumbnail {
            generateThumbnail(for: data)
        }

        print("[SyncWatcher] Imported \(data.id) from iCloud")
        return ImportResult(
            inserted: true,
            needsAnalysis: data.mediaState == .downloaded && item.analysisResult == nil
        )
    }

    private func generateThumbnail(for data: SidecarImportData) {
        let filename = data.filename
        let mediaType = data.mediaType
        let id = data.id
        Task.detached { [storage] in
            let mediaURL = storage.mediaURL(filename: filename)
            let thumbnailURL: URL?
            if mediaType == .video {
                guard let posterFrame = try? await VideoFrameExtractor.extractPosterFrame(from: mediaURL) else { return }
                thumbnailURL = try? ThumbnailService.generateThumbnail(from: posterFrame, id: id, storage: storage)
            } else {
                thumbnailURL = try? await ThumbnailService.generateThumbnail(from: mediaURL, id: id, storage: storage)
            }
            if thumbnailURL != nil {
                await MainActor.run {
                    NotificationCenter.default.post(name: .thumbnailsRegenerated, object: Set([id]))
                }
            }
        }
    }

    /// IDs of every persisted item, used as the durable "last seen" set for deletion detection.
    private func persistedItemIds() -> Set<String> {
        guard let context,
              let items = try? context.fetch(FetchDescriptor<MediaItem>()) else { return [] }
        return Set(items.map(\.id))
    }

    /// Remove a SwiftData item by ID. No file I/O.
    private func removeItemFromContext(id: String) {
        guard let context else { return }
        let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
        guard let item = (try? context.fetch(descriptor))?.first else { return }
        context.delete(item)
        print("[SyncWatcher] Removed \(id) (sidecar deleted on other device)")
    }

    /// Update space assignment, analysis, and source URL on an existing item. No file I/O.
    private func applyUpdate(_ update: SidecarMetadata, spacesByID: [String: Space]) {
        guard let context else { return }

        let updateId = update.id
        let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == updateId })
        guard let item = (try? context.fetch(descriptor))?.first else { return }

        reconcile(item, from: update, spacesByID: spacesByID)
    }

    private func reconcile(_ item: MediaItem, from update: SidecarMetadata, spacesByID: [String: Space]) {
        let resolvedSpaces = spaces(for: update.normalizedSpaceIDs, in: spacesByID)
        if item.orderedSpaceIDs != resolvedSpaces.map(\.id) {
            item.setMembership(resolvedSpaces)
            print("[SyncWatcher] Updated spaces for \(update.id) -> \(resolvedSpaces.map(\.id))")
        }

        if item.sourceURL == nil, let sourceURL = update.sourceURL {
            item.sourceURL = sourceURL
            print("[SyncWatcher] Updated sourceURL for \(update.id)")
        }

        var searchContentChanged = false
        if let metadata = update.embeddedVideoMetadata, item.embeddedVideoMetadata != metadata {
            item.embeddedVideoMetadata = metadata
            searchContentChanged = true
        }

        // Sync analysis results if the remote sidecar has newer or missing-locally analysis
        if let imageContext = update.imageContext, !imageContext.isEmpty {
            let shouldSync: Bool
            if item.analysisResult == nil {
                shouldSync = true
            } else if let remoteDate = update.analyzedAt,
                      let localDate = item.analysisResult?.analyzedAt,
                      remoteDate > localDate {
                shouldSync = true
            } else {
                shouldSync = false
            }

            if shouldSync {
                let patterns = (update.patterns ?? []).map { PatternTag(name: $0.name, confidence: $0.confidence) }
                item.analysisResult = AnalysisResult(
                    imageContext: imageContext,
                    imageSummary: update.imageSummary ?? "",
                    patterns: patterns,
                    analyzedAt: update.analyzedAt ?? .now,
                    provider: "synced",
                    model: "icloud-sync"
                )
                searchContentChanged = true
                print("[SyncWatcher] Synced analysis result for \(update.id)")
            }
        }

        if searchContentChanged {
            NotificationCenter.default.post(name: .searchIndexItemChanged, object: nil, userInfo: ["itemId": item.id])
        }
    }

    private func membershipLookup(in context: ModelContext) -> [String: Space]? {
        guard let spaces = try? context.fetch(FetchDescriptor<Space>()) else {
            print("[SyncWatcher] Cannot read the local Spaces index")
            return nil
        }
        return Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func spaces(for ids: [String], in spacesByID: [String: Space]) -> [Space] {
        Set(ids).compactMap { spacesByID[$0] }.membershipSorted()
    }

    private func deferMetadataChanges(_ changes: GatheredChanges) {
        pendingSidecarIds.formUnion(changes.pendingIds)
        pendingSidecarIds.formUnion(changes.newItems.map(\.id))
        pendingSidecarIds.formUnion(changes.updates.map(\.id))
        pendingSidecarIds.formUnion(changes.deletedIds)
        updatePendingRetry()
    }

    // MARK: - Spaces Sync

    /// Read spaces.json on background thread, apply to SwiftData on main actor.
    private func syncSpaces() async {
        guard let context else { return }

        let spacesURL = storage.baseURL.appendingPathComponent("spaces.json")
        switch ICloudFile.downloadState(of: spacesURL, isUsingiCloud: storage.isUsingiCloud) {
        case .downloading:
            downloadRequester.requestDownload(for: spacesURL)
            return
        case .notPresent where storage.isUsingiCloud:
            // A temporarily incomplete iCloud directory listing must not be
            // interpreted as an authoritative empty spaces index.
            return
        case .downloaded, .notPresent:
            break
        }

        // Phase 1: Read JSON on background thread (use wrapper format for all-space guidance)
        let sidecarService = self.sidecarService
        func modificationDate() -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: spacesURL.path))?[.modificationDate] as? Date
        }
        var loaded: SidecarSpacesFile?
        var loadedDate: Date?
        repeat {
            loadedDate = modificationDate()
            loaded = await Task.detached { sidecarService.readSpacesFileIfValid() }.value
            guard !Task.isCancelled, self.context === context else { return }
            // A Space saved during the read is missing from it, and must not be removed below.
        } while modificationDate() != loadedDate
        guard let spacesFile = loaded else { return }

        let sidecarSpaces = spacesFile.spaces

        // Phase 2: Sync all-space guidance to UserDefaults
        if let allGuidance = spacesFile.allSpaceGuidance {
            UserDefaults.standard.set(allGuidance, forKey: "allSpacePrompt")
        }
        UserDefaults.standard.set(spacesFile.useAllSpaceGuidance, forKey: "useAllSpacePrompt")

        // Phase 3: Apply spaces to SwiftData on main actor
        let descriptor = FetchDescriptor<Space>()
        guard let existingSpaces = try? context.fetch(descriptor) else { return }
        let existingById = Dictionary(uniqueKeysWithValues: existingSpaces.map { ($0.id, $0) })
        let sidecarById = Dictionary(uniqueKeysWithValues: sidecarSpaces.map { ($0.id, $0) })

        for sidecar in sidecarSpaces {
            if existingById[sidecar.id] == nil {
                let space = Space(
                    id: sidecar.id,
                    name: sidecar.name,
                    order: sidecar.order,
                    createdAt: sidecar.createdAt
                )
                space.customPrompt = sidecar.customPrompt
                space.useCustomPrompt = sidecar.useCustomPrompt
                space.hideFromAllMedia = sidecar.hideFromAllMedia
                space.symbolName = sidecar.symbolName
                space.isSymbolManuallySelected = sidecar.isSymbolManuallySelected
                context.insert(space)
            }
        }

        for space in existingSpaces {
            if let sidecar = sidecarById[space.id] {
                if space.name != sidecar.name { space.name = sidecar.name }
                if space.order != sidecar.order { space.order = sidecar.order }
                if space.customPrompt != sidecar.customPrompt { space.customPrompt = sidecar.customPrompt }
                if space.useCustomPrompt != sidecar.useCustomPrompt { space.useCustomPrompt = sidecar.useCustomPrompt }
                if space.hideFromAllMedia != sidecar.hideFromAllMedia { space.hideFromAllMedia = sidecar.hideFromAllMedia }
                if let symbolName = sidecar.symbolName {
                    if space.symbolName != symbolName { space.symbolName = symbolName }
                    if space.isSymbolManuallySelected != sidecar.isSymbolManuallySelected {
                        space.isSymbolManuallySelected = sidecar.isSymbolManuallySelected
                    }
                }
            } else {
                // Space was deleted on the other device
                context.delete(space)
                print("[SyncWatcher] Removed space \(space.name) (deleted on other device)")
            }
        }

        context.saveOrLog()
    }

    // MARK: - Background File I/O Helpers (nonisolated)

    /// Gather all file-derived data for a single sidecar on a background thread.
    /// Reads JSON and checks thumbnail availability. No SwiftData access.
    private nonisolated static func gatherSidecarData(
        id: String,
        mediaFile: ScannedFile,
        storage: MediaStorageService,
        sidecarService: MetadataSidecarService
    ) -> SidecarImportData? {
        guard let sidecar = sidecarService.readSidecar(id: id) else { return nil }

        let mediaType: MediaType = sidecar.type == "video" ? .video : .image
        let filename = mediaFile.url.lastPathComponent

        let thumbnailURL = storage.thumbnailURL(id: id)
        let needsThumbnail = ICloudFile.downloadState(of: thumbnailURL, isUsingiCloud: storage.isUsingiCloud) == .notPresent

        return SidecarImportData(
            id: id,
            sidecar: sidecar,
            mediaType: mediaType,
            filename: filename,
            mediaState: mediaFile.state,
            needsThumbnail: needsThumbnail
        )
    }

    /// List sidecar IDs with their modification dates from disk. Safe to call from any thread.
    private nonisolated static func currentSidecarIdsWithDatesFromDisk(storage: MediaStorageService = .shared) -> [String: Date] {
        (ContainerScanner.scanMetadata(
            storage.metadataDir,
            isUsingiCloud: storage.isUsingiCloud
        ) ?? [:]).mapValues(\.modDate)
    }
}
