import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers

/// Read-only library lookups for AI apps. Never changes media, sidecars or Spaces.
@MainActor
final class LibraryBridgeService {
    /// Claude limits a whole tool result to about 150,000 characters. Base64 adds a third.
    nonisolated static let maxImageBytes = 100_000

    private let context: ModelContext
    private let search: SearchIndexService
    private let storage: MediaStorageService

    init(context: ModelContext, search: SearchIndexService, storage: MediaStorageService) {
        self.context = context
        self.search = search
        self.storage = storage
    }

    func respond(to request: LibraryBridgeRequest) async -> LibraryBridgeResponse {
        do {
            switch request.tool {
            case .search: return try searchReferences(request.arguments)
            case .listSpaces: return try listSpaces()
            case .get: return try json(Details(item(request.arguments.id)))
            case .view: return try await view(item(request.arguments.id))
            }
        } catch let error as LookupError {
            return .failure(error.message)
        } catch {
            return .failure("Snapwell couldn't read its library. Try again.")
        }
    }

    // MARK: - Lookups

    private struct LookupError: Error { let message: String }

    private func item(_ id: String?) throws -> MediaItem {
        guard let id, !id.isEmpty else { throw LookupError(message: "Provide an item ID from search_references.") }
        var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let item = try context.fetch(descriptor).first else {
            throw LookupError(message: "No item has the ID \(id). It may have been deleted.")
        }
        return item
    }

    private func spaces() throws -> [Space] {
        try context.fetch(FetchDescriptor<Space>(sortBy: [SortDescriptor(\.order)]))
    }

    private func listSpaces() throws -> LibraryBridgeResponse {
        try json(spaces().map { SpaceSummary(id: $0.id, name: $0.name, itemCount: $0.items.count) })
    }

    private func searchReferences(_ arguments: LibraryBridgeRequest.Arguments) throws -> LibraryBridgeResponse {
        let allItems = try context.fetch(
            FetchDescriptor<MediaItem>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
        var items: [MediaItem]
        if let name = arguments.space, !name.isEmpty {
            let spaces = try spaces()
            guard let space = spaces.first(where: { $0.id == name })
                    ?? spaces.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
                throw LookupError(message: "No space is called \"\(name)\". Use list_spaces to see them.")
            }
            items = allItems.filter { $0.belongs(to: space.id) }
        } else {
            // Match All Media, which leaves out Spaces the user has hidden from it.
            items = allItems.filter { !$0.spaces.contains(where: \.hideFromAllMedia) }
        }
        switch arguments.type {
        case nil, "": break
        case "image": items.removeAll(where: \.isVideo)
        case "video": items.removeAll { !$0.isVideo }
        default: throw LookupError(message: "type must be \"image\" or \"video\".")
        }

        var matchedAllWords = true
        let query = arguments.query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !query.isEmpty {
            // The helper may have just launched the app, before the library window built its index.
            if search.isEmpty { search.buildIndex(items: allItems) }
            var scores = search.scores(for: query)
            if !items.contains(where: { scores[$0.id] != nil }) {
                // In-app search needs every word. Agents write longer queries, so rank partial matches.
                matchedAllWords = false
                scores = [:]
                for word in Set(SearchIndexService.tokenize(query)) {
                    scores.merge(search.scores(for: word), uniquingKeysWith: +)
                }
            }
            items = items.filter { scores[$0.id] != nil }
                .sorted { (scores[$0.id] ?? 0, $1.id) > (scores[$1.id] ?? 0, $0.id) }
        }

        let limit = min(max(arguments.limit ?? 10, 1), 50)
        return try json(SearchResults(
            totalMatches: items.count,
            note: matchedAllWords || items.isEmpty ? nil : "No item matched every word, so these are partial matches.",
            items: items.prefix(limit).map(Summary.init)
        ))
    }

    // MARK: - Images

    private func view(_ item: MediaItem) async throws -> LibraryBridgeResponse {
        let id = item.id
        let filename = item.filename
        let isVideo = item.isVideo
        var details = try json(Summary(item))

        var jpeg: Data?
        if let url = await previewURL(id: id, filename: filename, isVideo: isVideo) {
            jpeg = await Self.encodedImage(at: url)
        }
        let thumbnail = storage.thumbnailURL(id: id)
        if jpeg == nil, state(of: thumbnail) == .downloaded {
            jpeg = await Self.encodedImage(at: thumbnail)
        }
        guard let jpeg else {
            return .failure("This item's image isn't available on this Mac yet. It may still be downloading from iCloud.")
        }
        details.jpeg = jpeg
        return details
    }

    private func state(of url: URL) -> DownloadState {
        ICloudFile.downloadState(of: url, isUsingiCloud: storage.isUsingiCloud)
    }

    /// Prefer files already on this Mac, then the small synced preview, then the original.
    private func previewURL(id: String, filename: String, isVideo: Bool) async -> URL? {
        if !isVideo, storage.mediaDownloadState(filename: filename) == .downloaded {
            return storage.mediaURL(filename: filename)
        }
        let thumbnail = storage.thumbnailURL(id: id)
        if state(of: thumbnail) == .downloading {
            DownloadRequester.shared.requestDownload(for: thumbnail)
            let deadline = ContinuousClock.now + .seconds(20)
            while state(of: thumbnail) == .downloading, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        if state(of: thumbnail) == .downloaded { return thumbnail }
        guard !isVideo else { return nil }
        return await storage.localMediaURL(filename: filename, access: .fullscreen, timeout: .seconds(25))
    }

    /// A JPEG that fits in `maxBytes`, reducing size and quality only as far as needed.
    nonisolated static func encodedImage(at url: URL, maxBytes: Int = maxImageBytes) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            for size in [1568, 1200, 900, 640, 400] {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: size
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                      let opaque = flattened(image) else { return nil }
                for quality in [0.8, 0.6] {
                    if let data = jpegData(opaque, quality: quality), data.count <= maxBytes { return data }
                }
            }
            return nil
        }.value
    }

    private nonisolated static func flattened(_ image: CGImage) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        return context.makeImage()
    }

    private nonisolated static func jpegData(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: - Results

    private func json(_ value: some Encodable) throws -> LibraryBridgeResponse {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return LibraryBridgeResponse(text: String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    private struct SearchResults: Encodable {
        let totalMatches: Int
        let note: String?
        let items: [Summary]
    }

    private struct SpaceSummary: Encodable {
        let id: String
        let name: String
        let itemCount: Int
    }

    private struct Summary: Encodable {
        let id: String
        let type: String
        let summary: String?
        let patterns: [String]
        let spaces: [String]
        let savedAt: Date
        let sourceUrl: String?

        @MainActor init(_ item: MediaItem) {
            id = item.id
            type = item.mediaType.rawValue
            summary = item.analysisResult?.imageSummary
            patterns = item.analysisResult?.patterns.map(\.name) ?? []
            spaces = item.orderedSpaces.map(\.name)
            savedAt = item.createdAt
            sourceUrl = item.sourceURL
        }
    }

    private struct Details: Encodable {
        let item: Summary
        let description: String?
        let width: Int
        let height: Int
        let durationSeconds: Double?
        let embeddedVideoMetadata: EmbeddedVideoMetadata?

        @MainActor init(_ item: MediaItem) {
            self.item = Summary(item)
            description = item.analysisResult?.imageContext
            width = item.width
            height = item.height
            durationSeconds = item.duration
            embeddedVideoMetadata = item.embeddedVideoMetadata
        }
    }
}
