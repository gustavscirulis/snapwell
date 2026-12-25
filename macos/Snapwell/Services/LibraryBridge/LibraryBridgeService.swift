import AppKit
import CoreText
import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers

/// Library lookups for AI apps, and adding new media. Never changes or deletes existing items.
@MainActor
final class LibraryBridgeService {
    /// Claude limits a whole tool result to about 150,000 characters. Base64 adds a third.
    nonisolated static let maxImageBytes = 100_000
    /// More thumbnails than this would be too small to compare on one sheet.
    nonisolated static let maxThumbnails = 12

    private let context: ModelContext
    private let search: SearchIndexService
    private let storage: MediaStorageService
    private let importLink: ImportLink
    private let thumbnailWait: Duration
    private var linksBeingAdded: Set<String> = []

    /// Saves a public link through the normal import, optionally in the Space with the given ID.
    typealias ImportLink = @MainActor (URL, _ spaceId: String?) async throws -> MediaItem

    init(
        context: ModelContext, search: SearchIndexService, storage: MediaStorageService,
        thumbnailWait: Duration = .seconds(12), importLink: @escaping ImportLink
    ) {
        self.thumbnailWait = thumbnailWait
        self.importLink = importLink
        self.context = context
        self.search = search
        self.storage = storage
    }

    func respond(to request: LibraryBridgeRequest) async -> LibraryBridgeResponse {
        do {
            switch request.tool {
            case .search: return try await searchReferences(request.arguments)
            case .listSpaces: return try listSpaces()
            case .get: return try json(Details(item(request.arguments.id)))
            case .view: return try await view(item(request.arguments.id))
            case .add: return try await addMedia(request.arguments)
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

    private func space(named name: String) throws -> Space {
        let spaces = try spaces()
        guard let space = spaces.first(where: { $0.id == name })
                ?? spaces.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw LookupError(message: "No space is called \"\(name)\". Use list_spaces to see them.")
        }
        return space
    }

    private func listSpaces() throws -> LibraryBridgeResponse {
        try json(spaces().map { SpaceSummary(id: $0.id, name: $0.name, itemCount: $0.items.count) })
    }

    private func searchReferences(_ arguments: LibraryBridgeRequest.Arguments) async throws -> LibraryBridgeResponse {
        let allItems = try context.fetch(
            FetchDescriptor<MediaItem>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
        var items: [MediaItem]
        if let name = arguments.space, !name.isEmpty {
            let space = try space(named: name)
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

        let limit = min(max(arguments.limit ?? Self.maxThumbnails, 1), 50)
        let shown = Array(items.prefix(limit))
        let thumbnailCount = arguments.thumbnails == false ? 0 : Self.maxThumbnails
        let previews = await thumbnailFiles(for: Array(shown.prefix(thumbnailCount)))
        var notes: [String] = []
        if !matchedAllWords, !items.isEmpty {
            notes.append("No item matched every word, so these are partial matches.")
        }
        if previews.contains(where: { $0 == nil }) {
            notes.append("Empty thumbnails aren't on this Mac yet and may still be downloading from iCloud. "
                + "Search again shortly, or use view_reference.")
        }
        var response = try json(SearchResults(
            totalMatches: items.count,
            note: notes.isEmpty ? nil : notes.joined(separator: " "),
            items: shown.enumerated().map { index, item in
                Summary(item, thumbnailNumber: index < thumbnailCount ? index + 1 : nil)
            }
        ))
        // One numbered sheet rather than separate images, because some clients drop all but the first.
        response.jpeg = await Self.thumbnailSheet(of: previews)
        return response
    }

    // MARK: - Adding

    private func addMedia(_ arguments: LibraryBridgeRequest.Arguments) async throws -> LibraryBridgeResponse {
        guard let link = arguments.url?.trimmingCharacters(in: .whitespacesAndNewlines), !link.isEmpty else {
            let home = AIAppSetup.realHomeDirectory.path + "/"
            let folder = storage.queueDir.path
            return try json(QueueFolder(
                status: "nothing_added",
                queueFolder: folder.hasPrefix(home) ? "~/" + folder.dropFirst(home.count) : folder,
                note: "Copy image, GIF or video files into this folder. Snapwell adds each one within a few "
                    + "seconds while it is open, then removes the copy. A file that stays there couldn't be added."))
        }
        guard let url = URL(string: link), url.scheme?.lowercased() == "https" else {
            throw LookupError(message: "Provide a public https:// link to an image, GIF or video, or to an X post.")
        }
        let space = try arguments.space.flatMap { $0.isEmpty ? nil : try space(named: $0) }

        // Agents retry, so the same link never adds a second copy.
        let sourceURL: String? = url.absoluteString
        var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.sourceURL == sourceURL })
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            return try json(Added(status: "already_in_library", item: Summary(existing)))
        }
        guard linksBeingAdded.insert(url.absoluteString).inserted else {
            throw LookupError(message: "This link is already being added.")
        }
        defer { linksBeingAdded.remove(url.absoluteString) }

        do {
            let item = try await importLink(url, space?.id)
            // An empty index is built in full by the next search.
            if !search.isEmpty { search.addToIndex(item: item) }
            return try json(Added(status: "added", item: Summary(item)))
        } catch {
            throw LookupError(message: "Snapwell couldn't add this link. \(error.localizedDescription)")
        }
    }

    private struct QueueFolder: Encodable {
        let status: String
        let queueFolder: String
        let note: String
    }

    private struct Added: Encodable {
        let status: String
        let item: Summary
    }

    // MARK: - Images

    struct ImageFile: Sendable {
        let url: URL
        /// Older cached thumbnails carry a spare white edge that has to be cropped.
        var isThumbnail = false
    }

    private func view(_ item: MediaItem) async throws -> LibraryBridgeResponse {
        let id = item.id
        let filename = item.filename
        let isVideo = item.isVideo
        var details = try json(Summary(item))

        // Like opening an item in the app, this downloads an online-only original.
        var jpeg: Data?
        if !isVideo, let url = await storage.localMediaURL(
            filename: filename, access: .fullscreen, timeout: .seconds(20)) {
            jpeg = await Self.encodedImage(at: ImageFile(url: url))
        }
        if jpeg == nil, let url = await localThumbnailURL(id: id) {
            jpeg = await Self.encodedImage(at: ImageFile(url: url, isThumbnail: true))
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

    /// macOS can remove any of these from the Mac, so search waits briefly for online-only thumbnails.
    private func thumbnailFiles(for items: [MediaItem]) async -> [ImageFile?] {
        // Read the models before waiting, because an item can be deleted meanwhile.
        let thumbnails = items.map { storage.thumbnailURL(id: $0.id) }
        var files = items.map(localPreview)
        let pending = files.indices.filter { files[$0] == nil && state(of: thumbnails[$0]) == .downloading }
        guard !pending.isEmpty else { return files }

        // Pauses the library's background downloads, so they don't compete with these.
        DownloadRequester.shared.beginForegroundTransfer()
        defer { DownloadRequester.shared.endForegroundTransfer() }
        for index in pending { DownloadRequester.shared.requestDownload(for: thumbnails[index], force: true) }
        let deadline = ContinuousClock.now + thumbnailWait
        while pending.contains(where: { state(of: thumbnails[$0]) == .downloading }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }
        for index in pending where state(of: thumbnails[index]) == .downloaded {
            files[index] = ImageFile(url: thumbnails[index], isThumbnail: true)
        }
        return files
    }

    private func localPreview(for item: MediaItem) -> ImageFile? {
        let thumbnail = storage.thumbnailURL(id: item.id)
        if state(of: thumbnail) == .downloaded { return ImageFile(url: thumbnail, isThumbnail: true) }
        guard !item.isVideo, storage.mediaDownloadState(filename: item.filename) == .downloaded else { return nil }
        return ImageFile(url: storage.mediaURL(filename: item.filename))
    }

    private func localThumbnailURL(id: String) async -> URL? {
        let thumbnail = storage.thumbnailURL(id: id)
        if state(of: thumbnail) == .downloading {
            DownloadRequester.shared.beginForegroundTransfer()
            defer { DownloadRequester.shared.endForegroundTransfer() }
            DownloadRequester.shared.requestDownload(for: thumbnail, force: true)
            let deadline = ContinuousClock.now + .seconds(20)
            while state(of: thumbnail) == .downloading, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return state(of: thumbnail) == .downloaded ? thumbnail : nil
    }

    /// A JPEG that fits in `maxBytes`, reducing size and quality only as far as needed.
    nonisolated static func encodedImage(at file: ImageFile, maxBytes: Int = maxImageBytes) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            encoded(maxBytes: maxBytes) { size in
                loadImage(file, maxPixelSize: size).flatMap { image in
                    let bounds = CGRect(origin: .zero, size: fitted(image, in: CGSize(width: size, height: size)))
                    return draw(size: bounds.size) { $0.draw(image, in: bounds) }
                }
            }
        }.value
    }

    /// Numbered thumbnails in reading order. A missing image keeps its numbered, empty place.
    nonisolated static func thumbnailSheet(of files: [ImageFile?], maxBytes: Int = maxImageBytes) async -> Data? {
        guard files.contains(where: { $0 != nil }) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let cell: CGFloat = 372, gap: CGFloat = 16, label: CGFloat = 32
            let columns = files.count > 9 ? 4 : files.count > 4 ? 3 : min(files.count, 2)
            let rows = (files.count + columns - 1) / columns
            let size = CGSize(
                width: CGFloat(columns) * (cell + gap) + gap,
                height: CGFloat(rows) * (cell + label + gap) + gap)
            let sheet = draw(size: size, background: 0.85) { context in
                for (index, file) in files.enumerated() {
                    let x = gap + CGFloat(index % columns) * (cell + gap)
                    let top = size.height - gap - CGFloat(index / columns) * (cell + label + gap)
                    drawNumber(index + 1, at: CGPoint(x: x, y: top - 22), in: context)
                    guard let file, let image = loadImage(file, maxPixelSize: Int(cell)) else { continue }
                    let fit = fitted(image, in: CGSize(width: cell, height: cell))
                    context.draw(image, in: CGRect(
                        x: x, y: top - label - fit.height, width: fit.width, height: fit.height))
                }
            }
            guard let sheet else { return nil }
            return encoded(maxBytes: maxBytes) { limit in
                let scaled = CGRect(origin: .zero, size: fitted(sheet, in: CGSize(width: limit, height: limit)))
                return draw(size: scaled.size) { $0.draw(sheet, in: scaled) }
            }
        }.value
    }

    private nonisolated static func encoded(maxBytes: Int, render: (Int) -> CGImage?) -> Data? {
        for size in [1568, 1200, 900, 640, 400] {
            guard let image = render(size) else { return nil }
            for quality in [0.8, 0.6] {
                if let data = jpegData(image, quality: quality), data.count <= maxBytes { return data }
            }
        }
        return nil
    }

    private nonisolated static func loadImage(_ file: ImageFile, maxPixelSize: Int) -> CGImage? {
        if file.isThumbnail {
            return NSImage(contentsOf: file.url)?.removingThumbnailFocusPadding()
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        guard let source = CGImageSourceCreateWithURL(file.url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The largest whole-pixel size that fits without enlarging the image.
    private nonisolated static func fitted(_ image: CGImage, in box: CGSize) -> CGSize {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = min(1, box.width / width, box.height / height)
        return CGSize(width: max(1, (width * scale).rounded(.down)), height: max(1, (height * scale).rounded(.down)))
    }

    private nonisolated static func draw(
        size: CGSize, background: CGFloat = 1, _ body: (CGContext) -> Void
    ) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: background, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        body(context)
        return context.makeImage()
    }

    private nonisolated static func drawNumber(_ number: Int, at point: CGPoint, in context: CGContext) {
        let text = NSAttributedString(string: "\(number)", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 24, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ])
        context.textPosition = point
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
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
        let thumbnailNumber: Int?
        let id: String
        let type: String
        let summary: String?
        let patterns: [String]
        let spaces: [String]
        let savedAt: Date
        let sourceUrl: String?

        @MainActor init(_ item: MediaItem, thumbnailNumber: Int? = nil) {
            self.thumbnailNumber = thumbnailNumber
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
