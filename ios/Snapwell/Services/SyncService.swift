import Foundation
import SwiftData

// MARK: - Sidecar JSON Models (matches Mac's MetadataSidecarService)

struct SidecarMetadata: Codable, Sendable {
    let id: String
    let type: String
    let width: Int
    let height: Int
    let createdAt: Date
    let duration: Double?
    let spaceIds: [String]?
    let imageContext: String?
    let moments: [VideoMoment]?
    let imageSummary: String?
    let patterns: [SidecarPattern]?
    let sourceURL: String?
    let analyzedAt: Date?
    let embeddedVideoMetadata: EmbeddedVideoMetadata?

    init(
        id: String,
        type: String,
        width: Int,
        height: Int,
        createdAt: Date,
        duration: Double?,
        spaceIds: [String]? = nil,
        spaceId: String? = nil,
        imageContext: String?,
        moments: [VideoMoment]? = nil,
        imageSummary: String?,
        patterns: [SidecarPattern]?,
        sourceURL: String?,
        analyzedAt: Date?,
        embeddedVideoMetadata: EmbeddedVideoMetadata? = nil
    ) {
        self.id = id
        self.type = type
        self.width = width
        self.height = height
        self.createdAt = createdAt
        self.duration = duration
        if let spaceIds, !spaceIds.isEmpty {
            self.spaceIds = spaceIds
        } else if let spaceId {
            self.spaceIds = [spaceId]
        } else {
            self.spaceIds = nil
        }
        self.imageContext = imageContext
        self.moments = moments
        self.imageSummary = imageSummary
        self.patterns = patterns
        self.sourceURL = sourceURL
        self.analyzedAt = analyzedAt
        self.embeddedVideoMetadata = embeddedVideoMetadata
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case type
        case width
        case height
        case createdAt
        case duration
        case spaceIds
        case spaceId
        case imageContext
        case moments
        case imageSummary
        case patterns
        case sourceURL
        case analyzedAt
        case embeddedVideoMetadata
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(String.self, forKey: .type)
        width = try container.decode(Int.self, forKey: .width)
        height = try container.decode(Int.self, forKey: .height)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        if let decodedSpaceIds = try container.decodeIfPresent([String].self, forKey: .spaceIds),
           !decodedSpaceIds.isEmpty {
            spaceIds = decodedSpaceIds
        } else if let legacySpaceId = try container.decodeIfPresent(String.self, forKey: .spaceId) {
            spaceIds = [legacySpaceId]
        } else {
            spaceIds = nil
        }
        imageContext = try container.decodeIfPresent(String.self, forKey: .imageContext)
        moments = VideoMoment.validated(try? container.decode([VideoMoment].self, forKey: .moments), duration: duration)
        imageSummary = try container.decodeIfPresent(String.self, forKey: .imageSummary)
        patterns = try container.decodeIfPresent([SidecarPattern].self, forKey: .patterns)
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL)
        analyzedAt = try container.decodeIfPresent(Date.self, forKey: .analyzedAt)
        embeddedVideoMetadata = try container.decodeIfPresent(EmbeddedVideoMetadata.self, forKey: .embeddedVideoMetadata)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(type, forKey: .type)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encodeIfPresent(spaceIds, forKey: .spaceIds)
        try container.encodeIfPresent(imageContext, forKey: .imageContext)
        try container.encodeIfPresent(moments, forKey: .moments)
        try container.encodeIfPresent(imageSummary, forKey: .imageSummary)
        try container.encodeIfPresent(patterns, forKey: .patterns)
        try container.encodeIfPresent(sourceURL, forKey: .sourceURL)
        try container.encodeIfPresent(analyzedAt, forKey: .analyzedAt)
        try container.encodeIfPresent(embeddedVideoMetadata, forKey: .embeddedVideoMetadata)
    }

    /// Videos analyzed on device can have moments but no description.
    var hasAnalysis: Bool {
        imageContext?.isEmpty == false || moments != nil
    }

    var normalizedSpaceIDs: [String] {
        spaceIds ?? []
    }

    var spaceId: String? {
        normalizedSpaceIDs.first
    }
}

struct SidecarPattern: Codable, Sendable {
    let name: String
    let confidence: Double
}

struct SidecarSpace: Codable, Sendable {
    let id: String
    let name: String
    let order: Int
    let createdAt: Date
    let customPrompt: String?
    let useCustomPrompt: Bool
    let hideFromAllMedia: Bool
    let symbolName: String?
    let isSymbolManuallySelected: Bool

    init(id: String, name: String, order: Int, createdAt: Date,
         customPrompt: String?, useCustomPrompt: Bool, hideFromAllMedia: Bool = false,
         symbolName: String? = nil, isSymbolManuallySelected: Bool = false) {
        self.id = id
        self.name = name
        self.order = order
        self.createdAt = createdAt
        self.customPrompt = customPrompt
        self.useCustomPrompt = useCustomPrompt
        self.hideFromAllMedia = hideFromAllMedia
        self.symbolName = symbolName
        self.isSymbolManuallySelected = isSymbolManuallySelected
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id               = try c.decode(String.self, forKey: .id)
        name             = try c.decode(String.self, forKey: .name)
        order            = try c.decode(Int.self, forKey: .order)
        createdAt        = try c.decode(Date.self, forKey: .createdAt)
        customPrompt     = try c.decodeIfPresent(String.self, forKey: .customPrompt)
        useCustomPrompt  = try c.decodeIfPresent(Bool.self, forKey: .useCustomPrompt) ?? false
        hideFromAllMedia = try c.decodeIfPresent(Bool.self, forKey: .hideFromAllMedia) ?? false
        symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName)
        isSymbolManuallySelected = try c.decodeIfPresent(Bool.self, forKey: .isSymbolManuallySelected) ?? false
    }
}

/// Wrapper for spaces.json that includes all-space guidance alongside the spaces array.
struct SidecarSpacesFile: Codable, Sendable {
    let spaces: [SidecarSpace]
    let allSpaceGuidance: String?
    let useAllSpaceGuidance: Bool
}

// MARK: - SyncService

/// Reconciles the library's files with its local SwiftData index.
@MainActor
final class SyncService {

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private let isUsingiCloudOverride: Bool?
    private let downloadRequester: any DownloadRequesting
    private let keepsThumbnails: () -> Bool
    private let keepsOriginals: () -> Bool
    private let embeddedVideoMetadataBackfill = EmbeddedVideoMetadataBackfill()
    private var syncGeneration = 0
    private(set) var searchRevision = 0
    /// iCloud sidecars from the last sync whose original isn't in the library.
    private(set) var missingMediaIDs = Set<String>()
    private var previewBackfillTask: Task<Void, Never>?
    private var previewRoot: URL?
    private var availableThumbnailIds = Set<String>()

    init(
        isUsingiCloud: Bool? = nil,
        downloadRequester: any DownloadRequesting = DownloadRequester.shared,
        keepsThumbnails: @escaping () -> Bool = { ICloudDownloadPreferences.keepsThumbnails },
        keepsOriginals: @escaping () -> Bool = { ICloudDownloadPreferences.keepsOriginals }
    ) {
        isUsingiCloudOverride = isUsingiCloud
        self.downloadRequester = downloadRequester
        self.keepsThumbnails = keepsThumbnails
        self.keepsOriginals = keepsOriginals
    }

    /// Full sync from disk to SwiftData. Call on app launch and when returning to foreground.
    /// Returns the number of pending iCloud files, or nil if the library cannot be read.
    @discardableResult
    func sync(
        rootURL: URL, context: ModelContext, importPendingShares: Bool = false,
        searchService: SearchIndexService? = nil
    ) async -> Int? {
        let metadataDir = rootURL.appendingPathComponent("metadata")
        let imagesDir = rootURL.appendingPathComponent("images")
        let fileSystem = FileSystemManager.shared
        let followsActiveLibrary = fileSystem?.rootURL == rootURL
        let isUsingiCloud = isUsingiCloudOverride ?? fileSystem?.isUsingiCloud ?? false
        syncGeneration += 1
        let generation = syncGeneration
        let isCurrent = {
            !Task.isCancelled && self.syncGeneration == generation
                && (!followsActiveLibrary || fileSystem?.rootURL == rootURL)
        }
        let isActiveLibrary = { !followsActiveLibrary || fileSystem?.rootURL == rootURL }
        guard let hasMediaDirectories = mediaDirectoriesPresent(in: rootURL, context: context) else {
            embeddedVideoMetadataBackfill.cancel()
            print("[SyncService] Library directories unavailable")
            return nil
        }

        // Check before allowing a staged import or pending edit to recreate a missing directory.
        if importPendingShares {
            await Task.detached(priority: .userInitiated) {
                ShareImportService.importPendingItems(to: rootURL)
            }.value
            guard isCurrent() else { return nil }
        }
        SidecarWriteService.flushPending(rootURL: rootURL)

        let thumbnailsDir = rootURL.appendingPathComponent("thumbnails")
        // Large libraries take long enough to list that this can't run on the main thread.
        let (metadataScan, mediaScan, thumbnailScan) = await Task.detached(priority: .userInitiated) {
            (ContainerScanner.scanMetadata(metadataDir, isUsingiCloud: isUsingiCloud),
             ContainerScanner.scanMedia(imagesDir, isUsingiCloud: isUsingiCloud),
             ContainerScanner.scanThumbnails(thumbnailsDir))
        }.value
        guard isCurrent() else { return nil }
        if hasMediaDirectories || metadataScan != nil || mediaScan != nil {
            guard metadataScan != nil, mediaScan != nil else {
                embeddedVideoMetadataBackfill.cancel()
                print("[SyncService] Cannot read both metadata and media directories")
                return nil
            }
        }
        let metadataFiles = metadataScan ?? [:]
        let mediaFiles = mediaScan ?? [:]
        var skipped = 0
        var missingMedia = Set<String>()
        let keepOriginals = keepsOriginals()
        var originals: [URL] = []
        let thumbnails = thumbnailScan ?? [:]
        if isUsingiCloud && keepsThumbnails() {
            let pending = thumbnails.values.filter { $0.state == .downloading }.map(\.url)
            downloadRequester.enqueueDownloads(pending, kind: .thumbnail)
            skipped += pending.count
        }

        // Import spaces before reconciling media memberships.
        let spacesURL = rootURL.appendingPathComponent("spaces.json")
        let spacesState = ICloudFile.downloadState(of: spacesURL, isUsingiCloud: isUsingiCloud)
        if spacesState == .downloading {
            downloadRequester.requestDownload(for: spacesURL)
            skipped += 1
        } else if spacesState == .downloaded && !SidecarWriteService.hasPendingSpaceEdits(rootURL: rootURL) {
            guard syncSpaces(rootURL: rootURL, context: context) else { return nil }
        } else if SidecarWriteService.hasPendingSpaceEdits(rootURL: rootURL) {
            skipped += 1
        }

        print("[SyncService] Found \(metadataFiles.count) metadata files")

        // Load existing items from SwiftData for diffing.
        guard let existingItems = try? context.fetch(FetchDescriptor<MediaItem>()),
              let availableSpaces = try? context.fetch(FetchDescriptor<Space>()) else {
            print("[SyncService] Cannot read the local library index")
            return nil
        }
        let spacesByID = Dictionary(availableSpaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var existingById: [String: MediaItem] = [:]
        for item in existingItems {
            existingById[item.id] = item
        }

        var imported = 0

        let files = metadataFiles.values.sorted { $0.id < $1.id }
        let batchSize = 100
        for start in stride(from: 0, to: files.count, by: batchSize) {
            let batch = files[start..<min(start + batchSize, files.count)]
            let reads = await Task.detached(priority: .utility) {
                Self.readSidecars(batch)
            }.value
            guard isCurrent() else { return nil }
            for metadataFile in batch {
                let id = metadataFile.id
                if SidecarWriteService.hasPendingItemEdit(id: id, rootURL: rootURL) {
                    existingById.removeValue(forKey: id)
                    skipped += 1
                    continue
                }
                guard metadataFile.state == .downloaded else {
                    downloadRequester.requestDownload(for: metadataFile.url)
                    skipped += 1
                    continue
                }

                guard let read = reads[id] else { continue }
                if case .unreadable = read {
                    if isUsingiCloud {
                        downloadRequester.requestDownload(for: metadataFile.url)
                        skipped += 1
                    }
                    continue
                }
                guard case .decoded(let sidecar) = read else { continue }
                // A local edit or deletion may have landed during the background read.
                let currentDate = ICloudFile.modificationDate(of: metadataFile.url)
                guard let currentDate, currentDate == metadataFile.modDate || metadataFile.modDate == .distantPast else {
                    skipped += 1
                    continue
                }

                guard let mediaFile = mediaFiles[id] else {
                    if isUsingiCloud {
                        skipped += 1
                        missingMedia.insert(id)
                    }
                    continue
                }
                if keepOriginals, mediaFile.state == .downloading {
                    originals.append(mediaFile.url)
                    skipped += 1
                }
                let mediaFilename = mediaFile.url.lastPathComponent

                // Upsert into SwiftData
                if let existing = existingById[id] {
                    // Update existing item if analysis changed
                    if updateIfNeeded(existing, from: sidecar, spacesByID: spacesByID) {
                        searchRevision += 1
                    }
                    existingById.removeValue(forKey: id)
                } else {
                    // Create new item
                    let mediaType: MediaType = sidecar.type == "video" ? .video : .image
                    let item = MediaItem(
                        id: id,
                        mediaType: mediaType,
                        filename: mediaFilename,
                        width: sidecar.width,
                        height: sidecar.height,
                        createdAt: sidecar.createdAt,
                        duration: sidecar.duration
                    )
                    item.sourceURL = sidecar.sourceURL
                    item.embeddedVideoMetadata = sidecar.embeddedVideoMetadata

                    // Assign space
                    let resolvedSpaces = spaces(for: sidecar.normalizedSpaceIDs, in: spacesByID)
                    item.setMembership(resolvedSpaces)

                    // Assign analysis result
                    if sidecar.hasAnalysis {
                        let patterns = (sidecar.patterns ?? []).map { PatternTag(name: $0.name, confidence: $0.confidence) }
                        item.analysisResult = AnalysisResult(
                            imageContext: sidecar.imageContext ?? "",
                            imageSummary: sidecar.imageSummary ?? "",
                            patterns: patterns,
                            moments: sidecar.moments,
                            analyzedAt: sidecar.analyzedAt ?? .now,
                            provider: "synced",
                            model: "icloud-sync"
                        )
                    }

                    context.insert(item)
                    imported += 1
                    searchRevision += 1
                }
            }
            if context.hasChanges { context.saveOrLog() }
        }

        guard isCurrent() else { return nil }
        // Remove items only when the sidecar is genuinely absent. A
        // present-but-pending placeholder must protect its SwiftData record.
        var removed = 0
        for (id, orphan) in existingById where metadataFiles[id] == nil {
            if SidecarWriteService.hasPendingItemEdit(id: id, rootURL: rootURL) {
                skipped += 1
                continue
            }
            let sidecarURL = metadataDir.appendingPathComponent(id).appendingPathExtension("json")
            guard ICloudFile.downloadState(of: sidecarURL, isUsingiCloud: isUsingiCloud) == .notPresent,
                  !orphan.isDeleted, orphan.modelContext === context else { continue }
            context.delete(orphan)
            removed += 1
            searchRevision += 1
        }

        if context.hasChanges { context.saveOrLog() }
        downloadRequester.enqueueDownloads(originals, kind: .original)
        if isCurrent() {
            updateThumbnails(
                rootURL: rootURL, thumbnailDirectory: thumbnailsDir, thumbnails: thumbnails,
                localMedia: mediaFiles.values.filter {
                    $0.state == .downloaded && metadataFiles[$0.id]?.state == .downloaded
                }, isUsingiCloud: isUsingiCloud
            )
            embeddedVideoMetadataBackfill.schedule(
                rootURL: rootURL, context: context, isUsingiCloud: isUsingiCloud,
                downloadRequester: downloadRequester, downloadOriginals: false, isCurrent: isActiveLibrary,
                write: { id, metadata in
                    SidecarWriteService.writeEmbeddedVideoMetadata(metadata, id: id, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
                },
                onTagsAdded: { [weak searchService] item in searchService?.addToIndex(item: item) }
            )
        }
        missingMediaIDs = missingMedia
        print("[SyncService] Sync complete: \(imported) new, \(skipped) pending iCloud, \(removed) removed")
        return skipped
    }

    private func updateThumbnails(
        rootURL: URL, thumbnailDirectory: URL, thumbnails: [String: ScannedFile],
        localMedia: [ScannedFile], isUsingiCloud: Bool
    ) {
        if previewRoot != rootURL {
            previewBackfillTask?.cancel()
            previewBackfillTask = nil
            previewRoot = rootURL
            availableThumbnailIds = []
        }
        // In on-demand mode, notify visible cards when a remote preview first appears.
        let available = keepsThumbnails()
            ? Set(thumbnails.values.filter { $0.state == .downloaded }.map(\.id))
            : Set(thumbnails.keys)
        let arrived = available.subtracting(availableThumbnailIds)
        availableThumbnailIds = available
        if !arrived.isEmpty {
            NotificationCenter.default.post(name: .libraryThumbnailsAvailable, object: arrived)
        }
        guard previewBackfillTask == nil else { return }
        let missing = localMedia.filter { thumbnails[$0.id] == nil }
        guard !missing.isEmpty else { return }
        previewBackfillTask = Task { [weak self] in
            let work = Task.detached(priority: .utility) {
                var published = Set<String>()
                for media in missing {
                    if Task.isCancelled { break }
                    guard ICloudFile.downloadState(of: media.url, isUsingiCloud: isUsingiCloud) == .downloaded
                    else { continue }
                    let thumbnail = thumbnailDirectory.appendingPathComponent("\(media.id).jpg")
                    try? SharedThumbnailWriter.writeIfMissing(from: media.url, to: thumbnail, isUsingiCloud: isUsingiCloud)
                    if FileManager.default.fileExists(atPath: thumbnail.path) { published.insert(media.id) }
                }
                return published
            }
            let published = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            guard !Task.isCancelled, let self else { return }
            previewBackfillTask = nil
            availableThumbnailIds.formUnion(published)
            if !published.isEmpty {
                NotificationCenter.default.post(name: .libraryThumbnailsAvailable, object: published)
            }
        }
    }

    /// Returns false for a library that has not created its media directories yet.
    /// A missing directory in an established library is a retryable failure.
    private func mediaDirectoriesPresent(in rootURL: URL, context: ModelContext) -> Bool? {
        let entries: Set<String>
        do {
            entries = Set(try FileManager.default.contentsOfDirectory(atPath: rootURL.path))
        } catch {
            let fileError = error as NSError
            guard fileError.domain == NSCocoaErrorDomain,
                  fileError.code == NSFileReadNoSuchFileError || fileError.code == NSFileNoSuchFileError else {
                return nil
            }
            entries = []
        }

        if entries.contains("images"), entries.contains("metadata") { return true }
        guard entries.isDisjoint(with: ["images", "metadata", ".images.icloud", ".metadata.icloud"]),
              (try? context.fetchCount(FetchDescriptor<MediaItem>())) == 0 else { return nil }
        if entries.isDisjoint(with: ["spaces.json", ".spaces.json.icloud"]),
           (try? context.fetchCount(FetchDescriptor<Space>())) != 0 { return nil }
        return false
    }

    // MARK: - Spaces

    private func syncSpaces(rootURL: URL, context: ModelContext) -> Bool {
        let spacesURL = rootURL.appendingPathComponent("spaces.json")
        guard let data = try? Data(contentsOf: spacesURL) else { return false }

        // Decode wrapper format first, fall back to legacy bare array
        let sidecars: [SidecarSpace]
        if let file = try? Self.decoder.decode(SidecarSpacesFile.self, from: data) {
            sidecars = file.spaces
            // Sync all-space guidance to UserDefaults so it's available during analysis
            if let allGuidance = file.allSpaceGuidance {
                UserDefaults.standard.set(allGuidance, forKey: "allSpacePrompt")
            }
            UserDefaults.standard.set(file.useAllSpaceGuidance, forKey: "useAllSpacePrompt")
        } else if let legacySpaces = try? Self.decoder.decode([SidecarSpace].self, from: data) {
            sidecars = legacySpaces
        } else {
            return false
        }

        guard let existing = try? context.fetch(FetchDescriptor<Space>()) else { return false }
        var existingById: [String: Space] = [:]
        for space in existing { existingById[space.id] = space }

        var seenIds = Set<String>()
        for sidecar in sidecars where seenIds.insert(sidecar.id).inserted {
            if let space = existingById[sidecar.id] {
                if space.name != sidecar.name { space.name = sidecar.name }
                if space.order != sidecar.order { space.order = sidecar.order }
                if space.customPrompt != sidecar.customPrompt { space.customPrompt = sidecar.customPrompt }
                if space.useCustomPrompt != sidecar.useCustomPrompt { space.useCustomPrompt = sidecar.useCustomPrompt }
                if space.hideFromAllMedia != sidecar.hideFromAllMedia { space.hideFromAllMedia = sidecar.hideFromAllMedia }
                if let symbolName = sidecar.symbolName {
                    if space.symbolName != symbolName { space.symbolName = symbolName }
                    if space.isSymbolManuallySelected != sidecar.isSymbolManuallySelected { space.isSymbolManuallySelected = sidecar.isSymbolManuallySelected }
                }
                existingById.removeValue(forKey: sidecar.id)
            } else {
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

        // Remove spaces that no longer exist in sidecar
        for (_, orphan) in existingById {
            context.delete(orphan)
        }

        if context.hasChanges { context.saveOrLog() }
        return true
    }

    // MARK: - Update Helpers

    private func updateIfNeeded(_ item: MediaItem, from sidecar: SidecarMetadata, spacesByID: [String: Space]) -> Bool {
        var searchContentChanged = false
        // Update space assignment if changed
        let resolvedSpaces = spaces(for: sidecar.normalizedSpaceIDs, in: spacesByID)
        if item.orderedSpaceIDs != resolvedSpaces.map(\.id) {
            item.setMembership(resolvedSpaces)
        }

        // Update source URL if it was added
        if item.sourceURL == nil, let sourceURL = sidecar.sourceURL {
            item.sourceURL = sourceURL
        }

        if let metadata = sidecar.embeddedVideoMetadata, item.embeddedVideoMetadata != metadata {
            item.embeddedVideoMetadata = metadata
            searchContentChanged = true
        }

        // Update analysis if the remote sidecar has newer or missing-locally analysis
        if sidecar.hasAnalysis {
            let shouldSync: Bool
            if item.analysisResult == nil {
                shouldSync = true
            } else if let remoteDate = sidecar.analyzedAt,
                      let localDate = item.analysisResult?.analyzedAt,
                      remoteDate > localDate {
                shouldSync = true
            } else {
                shouldSync = false
            }

            if shouldSync {
                searchContentChanged = true
                let patterns = (sidecar.patterns ?? []).map { PatternTag(name: $0.name, confidence: $0.confidence) }
                item.analysisResult = AnalysisResult(
                    imageContext: sidecar.imageContext ?? "",
                    imageSummary: sidecar.imageSummary ?? "",
                    patterns: patterns,
                    moments: sidecar.moments,
                    analyzedAt: sidecar.analyzedAt ?? .now,
                    provider: "synced",
                    model: "icloud-sync"
                )
            }

            if item.analysisError != nil { item.analysisError = nil }
        }
        return searchContentChanged
    }

    private func spaces(for ids: [String], in spacesByID: [String: Space]) -> [Space] {
        Set(ids).compactMap { spacesByID[$0] }.membershipSorted()
    }

    private enum SidecarRead: Sendable {
        case unreadable
        case invalid
        case decoded(SidecarMetadata)
    }

    private nonisolated static func readSidecars(_ files: ArraySlice<ScannedFile>) -> [String: SidecarRead] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var results: [String: SidecarRead] = [:]
        for file in files where file.state == .downloaded {
            guard let data = try? Data(contentsOf: file.url) else {
                results[file.id] = .unreadable
                continue
            }
            if let sidecar = try? decoder.decode(SidecarMetadata.self, from: data) {
                results[file.id] = .decoded(sidecar)
            } else {
                results[file.id] = .invalid
            }
        }
        return results
    }
}
