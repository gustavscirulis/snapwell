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
        try container.encodeIfPresent(imageSummary, forKey: .imageSummary)
        try container.encodeIfPresent(patterns, forKey: .patterns)
        try container.encodeIfPresent(sourceURL, forKey: .sourceURL)
        try container.encodeIfPresent(analyzedAt, forKey: .analyzedAt)
        try container.encodeIfPresent(embeddedVideoMetadata, forKey: .embeddedVideoMetadata)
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
    private let keepsOriginals: () -> Bool
    private let embeddedVideoMetadataBackfill = EmbeddedVideoMetadataBackfill()
    private var previewBackfillTask: Task<Void, Never>?
    private var previewRoot: URL?
    private var availableThumbnailIds = Set<String>()

    init(
        isUsingiCloud: Bool? = nil,
        downloadRequester: any DownloadRequesting = DownloadRequester.shared,
        keepsOriginals: @escaping () -> Bool = { ICloudDownloadPreferences.keepsOriginals }
    ) {
        isUsingiCloudOverride = isUsingiCloud
        self.downloadRequester = downloadRequester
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
        guard let hasMediaDirectories = mediaDirectoriesPresent(in: rootURL, context: context) else {
            embeddedVideoMetadataBackfill.cancel()
            print("[SyncService] Library directories unavailable")
            return nil
        }

        // Check before allowing a staged import or pending edit to recreate a missing directory.
        if importPendingShares { ShareImportService.importPendingItems(to: rootURL) }
        SidecarWriteService.flushPending(rootURL: rootURL)

        let metadataScan = ContainerScanner.scanMetadata(metadataDir, isUsingiCloud: isUsingiCloud)
        let mediaScan = ContainerScanner.scanMedia(imagesDir, isUsingiCloud: isUsingiCloud)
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
        let thumbnailsDir = rootURL.appendingPathComponent("thumbnails")
        let keepOriginals = keepsOriginals()
        var originals: [URL] = []
        let thumbnails = ContainerScanner.scanThumbnails(thumbnailsDir) ?? [:]
        if isUsingiCloud {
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
            syncSpaces(rootURL: rootURL, context: context)
        } else if SidecarWriteService.hasPendingSpaceEdits(rootURL: rootURL) {
            skipped += 1
        }

        print("[SyncService] Found \(metadataFiles.count) metadata files")

        // Load existing items from SwiftData for diffing.
        let existingItems = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        var existingById: [String: MediaItem] = [:]
        for item in existingItems {
            existingById[item.id] = item
        }

        var imported = 0

        for metadataFile in metadataFiles.values.sorted(by: { $0.id < $1.id }) {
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

            guard let data = try? Data(contentsOf: metadataFile.url) else {
                if isUsingiCloud {
                    downloadRequester.requestDownload(for: metadataFile.url)
                    skipped += 1
                }
                continue
            }
            guard let sidecar = try? Self.decoder.decode(SidecarMetadata.self, from: data) else { continue }

            guard let mediaFile = mediaFiles[id] else {
                if isUsingiCloud { skipped += 1 }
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
                updateIfNeeded(existing, from: sidecar, context: context)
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
                let resolvedSpaces = spaces(for: sidecar.normalizedSpaceIDs, in: context)
                item.setMembership(resolvedSpaces)

                // Assign analysis result
                if let imageContext = sidecar.imageContext, !imageContext.isEmpty {
                    let patterns = (sidecar.patterns ?? []).map { PatternTag(name: $0.name, confidence: $0.confidence) }
                    item.analysisResult = AnalysisResult(
                        imageContext: imageContext,
                        imageSummary: sidecar.imageSummary ?? "",
                        patterns: patterns,
                        analyzedAt: sidecar.analyzedAt ?? .now,
                        provider: "synced",
                        model: "icloud-sync"
                    )
                }

                context.insert(item)
                imported += 1
            }

            // Yield periodically
            if imported % 20 == 0 && imported > 0 {
                context.saveOrLog()
                await Task.yield()
            }
        }

        // Remove items only when the sidecar is genuinely absent. A
        // present-but-pending placeholder must protect its SwiftData record.
        var removed = 0
        for (id, orphan) in existingById where metadataFiles[id] == nil {
            if SidecarWriteService.hasPendingItemEdit(id: id, rootURL: rootURL) {
                skipped += 1
                continue
            }
            context.delete(orphan)
            removed += 1
        }

        context.saveOrLog()
        downloadRequester.enqueueDownloads(originals, kind: .original)
        let isCurrent = { !followsActiveLibrary || fileSystem?.rootURL == rootURL }
        if isCurrent() {
            updateThumbnails(
                rootURL: rootURL, thumbnailDirectory: thumbnailsDir, thumbnails: thumbnails,
                localMedia: mediaFiles.values.filter {
                    $0.state == .downloaded && metadataFiles[$0.id]?.state == .downloaded
                }, isUsingiCloud: isUsingiCloud
            )
            embeddedVideoMetadataBackfill.schedule(
                rootURL: rootURL, context: context, isUsingiCloud: isUsingiCloud,
                downloadRequester: downloadRequester, downloadOriginals: false, isCurrent: isCurrent,
                write: { id, metadata in
                    SidecarWriteService.writeEmbeddedVideoMetadata(metadata, id: id, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
                },
                onTagsAdded: { [weak searchService] item in searchService?.addToIndex(item: item) }
            )
        }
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
        let available = Set(thumbnails.values.filter { $0.state == .downloaded }.map(\.id))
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

    private func syncSpaces(rootURL: URL, context: ModelContext) {
        let spacesURL = rootURL.appendingPathComponent("spaces.json")
        guard let data = try? Data(contentsOf: spacesURL) else { return }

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
            return
        }

        let existing = (try? context.fetch(FetchDescriptor<Space>())) ?? []
        var existingById: [String: Space] = [:]
        for space in existing { existingById[space.id] = space }

        for sidecar in sidecars {
            if let space = existingById[sidecar.id] {
                space.name = sidecar.name
                space.order = sidecar.order
                space.customPrompt = sidecar.customPrompt
                space.useCustomPrompt = sidecar.useCustomPrompt
                space.hideFromAllMedia = sidecar.hideFromAllMedia
                if let symbolName = sidecar.symbolName {
                    space.symbolName = symbolName
                    space.isSymbolManuallySelected = sidecar.isSymbolManuallySelected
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

        context.saveOrLog()
    }

    // MARK: - Update Helpers

    private func updateIfNeeded(_ item: MediaItem, from sidecar: SidecarMetadata, context: ModelContext) {
        // Update space assignment if changed
        let resolvedSpaces = spaces(for: sidecar.normalizedSpaceIDs, in: context)
        if item.orderedSpaceIDs != resolvedSpaces.map(\.id) {
            item.setMembership(resolvedSpaces)
        }

        // Update source URL if it was added
        if item.sourceURL == nil, let sourceURL = sidecar.sourceURL {
            item.sourceURL = sourceURL
        }

        if let metadata = sidecar.embeddedVideoMetadata, item.embeddedVideoMetadata != metadata {
            item.embeddedVideoMetadata = metadata
        }

        // Update analysis if the remote sidecar has newer or missing-locally analysis
        let hasAnalysis = sidecar.imageContext != nil && !(sidecar.imageContext?.isEmpty ?? true)
        if hasAnalysis {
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
                let patterns = (sidecar.patterns ?? []).map { PatternTag(name: $0.name, confidence: $0.confidence) }
                item.analysisResult = AnalysisResult(
                    imageContext: sidecar.imageContext!,
                    imageSummary: sidecar.imageSummary ?? "",
                    patterns: patterns,
                    analyzedAt: sidecar.analyzedAt ?? .now,
                    provider: "synced",
                    model: "icloud-sync"
                )
            }

            item.analysisError = nil
        }
    }

    private func spaces(for ids: [String], in context: ModelContext) -> [Space] {
        guard !ids.isEmpty else { return [] }
        let availableSpaces = (try? context.fetch(FetchDescriptor<Space>())) ?? []
        let idSet = Set(ids)
        return availableSpaces
            .filter { idSet.contains($0.id) }
            .membershipSorted()
    }
}
