import Foundation
import SwiftData

// MARK: - Sidecar JSON Models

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
    /// A link that was removed, so that other devices remove it too.
    var removedSourceURL: String?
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
        case removedSourceURL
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
        removedSourceURL = try container.decodeIfPresent(String.self, forKey: .removedSourceURL)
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
        try container.encodeIfPresent(removedSourceURL, forKey: .removedSourceURL)
        try container.encodeIfPresent(analyzedAt, forKey: .analyzedAt)
        try container.encodeIfPresent(embeddedVideoMetadata, forKey: .embeddedVideoMetadata)
    }

    /// Videos analyzed on device can have moments but no description.
    var hasAnalysis: Bool {
        imageContext?.isEmpty == false || moments != nil
    }

    var savedAnalysis: SavedAnalysis {
        SavedAnalysis(context: imageContext ?? "", summary: imageSummary ?? "",
                      patterns: (patterns ?? []).map { PatternTag(name: $0.name, confidence: $0.confidence) },
                      moments: moments)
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

// MARK: - Service

final class MetadataSidecarService: Sendable {

    static let shared = MetadataSidecarService()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    let storage: MediaStorageService

    private convenience init() {
        self.init(storage: .shared)
    }

    init(storage: MediaStorageService) {
        self.storage = storage
    }

    // MARK: - Item Sidecars

    /// Writes a complete sidecar for a new item. Use the merging writers below for existing items,
    /// because another device may have saved changes that this Mac hasn't read yet.
    func writeSidecar(for item: MediaItem) {
        let url = storage.metadataDir.appendingPathComponent("\(item.id).json")
        var embeddedMetadata = item.embeddedVideoMetadata
        if item.isVideo, embeddedMetadata == nil,
           ICloudFile.downloadState(of: url, isUsingiCloud: storage.isUsingiCloud) == .downloaded {
            embeddedMetadata = readSidecar(id: item.id)?.embeddedVideoMetadata
        }
        let sidecar = SidecarMetadata(
            id: item.id,
            type: item.mediaType.rawValue,
            width: item.width,
            height: item.height,
            createdAt: item.createdAt,
            duration: item.duration,
            spaceIds: item.orderedSpaceIDs,
            imageContext: item.analysisResult?.imageContext,
            moments: item.analysisResult?.moments,
            imageSummary: item.analysisResult?.imageSummary,
            patterns: item.analysisResult?.patterns.map { SidecarPattern(name: $0.name, confidence: $0.confidence) },
            sourceURL: item.sourceURL,
            analyzedAt: item.analysisResult?.analyzedAt,
            embeddedVideoMetadata: embeddedMetadata
        )

        do {
            let data = try Self.encoder.encode(sidecar)
            try data.write(to: url, options: .atomic)
        } catch {
            print("[MetadataSidecar] Failed to write sidecar for \(item.id): \(error)")
        }
    }

    func readSidecar(id: String) -> SidecarMetadata? {
        let url = storage.metadataDir.appendingPathComponent("\(id).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(SidecarMetadata.self, from: data)
    }

    func writeEmbeddedVideoMetadata(_ metadata: EmbeddedVideoMetadata, id: String) -> EmbeddedVideoMetadata? {
        let url = storage.metadataDir.appendingPathComponent("\(id).json")
        do {
            return try EmbeddedVideoMetadataBackfill.merge(metadata, id: id, at: url, isUsingiCloud: storage.isUsingiCloud)
        } catch {
            print("[MetadataSidecar] Failed to save embedded metadata for \(id): \(error)")
            return nil
        }
    }

    func deleteSidecar(id: String) {
        let url = storage.metadataDir.appendingPathComponent("\(id).json")
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Merging edits

    /// Saves a Space change. Only the difference from `previous` is merged into the sidecar.
    @MainActor
    func writeSpaceMembership(for item: MediaItem, previous: [String]) {
        SidecarWriteService.writeSpaceMembership(
            for: item, previous: previous, rootURL: storage.baseURL, isUsingiCloud: storage.isUsingiCloud
        )
    }

    /// Saves an analysis, leaving the item's other fields as they are on disk.
    @MainActor
    func writeAnalysis(for item: MediaItem) {
        SidecarWriteService.writeAnalysis(
            for: item, rootURL: storage.baseURL, isUsingiCloud: storage.isUsingiCloud
        )
    }

    /// Edits that are waiting for iCloud to download their file.
    @MainActor
    func flushPendingEdits() {
        SidecarWriteService.flushPending(rootURL: storage.baseURL, isUsingiCloud: storage.isUsingiCloud)
    }

    @MainActor
    var pendingItemEditIDs: Set<String> { SidecarWriteService.pendingItemIDs(rootURL: storage.baseURL) }

    @MainActor
    func hasPendingItemEdit(id: String) -> Bool {
        SidecarWriteService.hasPendingItemEdit(id: id, rootURL: storage.baseURL)
    }

    @MainActor
    var hasPendingSpaceEdits: Bool { SidecarWriteService.hasPendingSpaceEdits(rootURL: storage.baseURL) }

    @MainActor
    func discardPendingEdit(id: String) {
        SidecarWriteService.discardItemEdit(id: id, rootURL: storage.baseURL)
    }

    // MARK: - Spaces

    @MainActor
    func upsertSpace(_ space: Space, fields: Set<SidecarWriteService.SpaceField>? = nil) {
        writeSpaces([space], fields: fields)
    }

    /// Call after deleting the Space from `context`.
    @MainActor
    func deleteSpace(id: String, from context: ModelContext) {
        SidecarWriteService.deleteSpace(
            id: id, from: context, rootURL: storage.baseURL, isUsingiCloud: storage.isUsingiCloud
        )
    }

    /// Deletes the Space and takes its items out of it. The items stay in the library.
    @MainActor
    func removeSpace(_ space: Space, from context: ModelContext, save: () throws -> Void) rethrows {
        let id = space.id
        let changes = space.items.map { (item: $0, previous: $0.orderedSpaceIDs) }
        for change in changes { change.item.removeSpace(id: id) }
        context.delete(space)
        try save()
        deleteSpace(id: id, from: context)
        for change in changes {
            writeSpaceMembership(for: change.item, previous: change.previous)
        }
    }

    @MainActor
    func writeAllSpaceGuidance(_ text: String?, isEnabled: Bool, from context: ModelContext) {
        SidecarWriteService.writeAllSpaceGuidance(
            text, isEnabled: isEnabled, from: context, rootURL: storage.baseURL, isUsingiCloud: storage.isUsingiCloud
        )
    }

    /// Merges every Space in the store into spaces.json. Spaces that only exist in the file are
    /// kept, because they may come from a device that this Mac hasn't synced with yet.
    @MainActor
    func writeSpaces(from context: ModelContext) {
        let descriptor = FetchDescriptor<Space>(sortBy: [SortDescriptor(\.order)])
        let spaces = (try? context.fetch(descriptor)) ?? []
        writeSpaces(spaces)
    }

    @MainActor
    func writeSpaces(_ spaces: [Space], fields: Set<SidecarWriteService.SpaceField>? = nil) {
        SidecarWriteService.upsertSpaces(
            spaces, fields: fields, rootURL: storage.baseURL, isUsingiCloud: storage.isUsingiCloud
        )
    }

    /// Replaces spaces.json, including the current all-space guidance from UserDefaults.
    /// Anything another device added is lost, so edits must use the merging writers above.
    func writeSpaceSidecars(_ sidecars: [SidecarSpace]) {
        let allGuidance = UserDefaults.standard.string(forKey: "allSpacePrompt")
        let useAllGuidance = UserDefaults.standard.bool(forKey: "useAllSpacePrompt")
        let file = SidecarSpacesFile(
            spaces: sidecars,
            allSpaceGuidance: allGuidance,
            useAllSpaceGuidance: useAllGuidance
        )
        let url = storage.baseURL.appendingPathComponent("spaces.json")
        do {
            let data = try Self.encoder.encode(file)
            try data.write(to: url, options: .atomic)
        } catch {
            print("[MetadataSidecar] Failed to write spaces.json: \(error)")
        }
    }

    /// Read spaces.json, handling both the wrapper format and the legacy bare array.
    func readSpacesFile() -> SidecarSpacesFile {
        readSpacesFileIfValid() ?? SidecarSpacesFile(spaces: [], allSpaceGuidance: nil, useAllSpaceGuidance: false)
    }

    /// Reconciliation must distinguish unreadable files from valid empty ones.
    func readSpacesFileIfValid() -> SidecarSpacesFile? {
        let url = storage.baseURL.appendingPathComponent("spaces.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let file = try? Self.decoder.decode(SidecarSpacesFile.self, from: data) {
            return file
        }
        guard let spaces = try? Self.decoder.decode([SidecarSpace].self, from: data) else { return nil }
        return SidecarSpacesFile(spaces: spaces, allSpaceGuidance: nil, useAllSpaceGuidance: false)
    }

    /// Legacy convenience — returns just the spaces array.
    func readSpaces() -> [SidecarSpace] {
        readSpacesFile().spaces
    }
}
