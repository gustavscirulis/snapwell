@preconcurrency import AppKit
import AVFoundation
import Foundation
import SwiftData
import UniformTypeIdentifiers

@Observable
@MainActor
final class ImportService {

    struct ImportResult {
        let successCount: Int
        let failureCount: Int
    }

    let storage: MediaStorageService
    private let analysisService: AIAnalysisService
    private let providerOverride: AIProvider?
    private let modelOverride: String?
    let sidecarService: MetadataSidecarService

    var analysisAlertError: String?
    private var backlog: [MediaItem] = []
    private var backlogTask: Task<Void, Never>?

    init(
        storage: MediaStorageService = .shared,
        sidecarService: MetadataSidecarService = .shared,
        analysisService: AIAnalysisService = .shared,
        providerOverride: AIProvider? = nil,
        modelOverride: String? = nil
    ) {
        self.storage = storage
        self.sidecarService = sidecarService
        self.analysisService = analysisService
        self.providerOverride = providerOverride
        self.modelOverride = modelOverride
    }

    private let imageTypes = SupportedMedia.imageExtensions
    private let videoTypes = SupportedMedia.videoExtensions

    @discardableResult
    func importFiles(_ urls: [URL], into context: ModelContext, spaceId: String? = nil) async -> ImportResult {
        var successCount = 0
        var failureCount = 0
        for url in urls {
            do {
                try await importSingleFile(url, into: context, spaceId: spaceId, analyze: false)
                successCount += 1
            } catch {
                failureCount += 1
                print("[ImportService] Failed to import \(url.lastPathComponent): \(error)")
            }
            await Task.yield()
        }

        let unanalyzed = (try? context.fetch(FetchDescriptor<MediaItem>()))?.filter {
            needsAnalysis($0)
        } ?? []
        // The import is finished. Analysis can take much longer, and nothing should wait for it.
        Task { await analyzeUnanalyzedItems(from: unanalyzed, context: context) }
        return ImportResult(successCount: successCount, failureCount: failureCount)
    }

    /// Import a raw NSImage (e.g. from pasteboard or browser drag) — preserves GIF data or converts to PNG and runs the full pipeline.
    @discardableResult
    func importImage(_ image: NSImage, gifData: Data? = nil, into context: ModelContext, spaceId: String? = nil) async -> Bool {
        do {
            let data: Data
            let ext: String
            if let gifData, gifData.isGIF {
                data = gifData
                ext = "gif"
            } else {
                guard let tiffData = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiffData),
                      let pngData = bitmap.representation(using: .png, properties: [:]) else {
                    throw ImportError.cannotReadDimensions
                }
                data = pngData
                ext = "png"
            }

            guard let pixelSize = image.pixelSize else {
                throw ImportError.cannotReadDimensions
            }

            let id = UUID().uuidString
            let filename = "\(id).\(ext)"
            let width = Int(pixelSize.width)
            let height = Int(pixelSize.height)

            _ = try storage.saveMedia(data: data, filename: filename)
            _ = try ThumbnailService.generateThumbnail(from: image, id: id)

            let item = MediaItem(id: id, mediaType: .image, filename: filename, width: width, height: height)

            if let spaceId {
                let descriptor = FetchDescriptor<Space>(predicate: #Predicate { $0.id == spaceId })
                if let space = try? context.fetch(descriptor).first {
                    item.addSpace(space)
                }
            }

            context.insert(item)
            try context.save()
            sidecarService.writeSidecar(for: item)
            checkForDuplicates(of: item, context: context)

            Task { @MainActor [weak self] in
                await self?.analyzeItem(item, context: context)
            }
            return true
        } catch {
            print("[ImportService] Failed to import pasted image: \(error)")
            return false
        }
    }

    @discardableResult
    func importSingleFile(
        _ url: URL, into context: ModelContext, spaceId: String?, sourceURL: String? = nil,
        id: String = UUID().uuidString, analyze: Bool = true
    ) async throws -> MediaItem {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let ext = url.pathExtension.lowercased()
        let isVideo = videoTypes.contains(ext)
        let isImage = imageTypes.contains(ext)

        guard isVideo || isImage else {
            throw ImportError.unsupportedFileType(ext)
        }

        let mediaType: MediaType = isVideo ? .video : .image
        // The file is copied byte-for-byte. Keep its actual extension so file consumers
        // do not mistake a MOV for MP4 or a HEIC/JPEG for PNG.
        let filename = "\(id).\(ext)"

        // Get dimensions
        var width: Int
        var height: Int
        var duration: Double?
        var embeddedMetadata: EmbeddedVideoMetadata?

        if isVideo {
            let info = try await VideoFrameExtractor.getVideoInfo(from: url)
            width = info.width
            height = info.height
            duration = info.duration
            embeddedMetadata = info.embeddedMetadata
        } else {
            guard let image = NSImage(contentsOf: url), let pixelSize = image.pixelSize else {
                throw ImportError.cannotReadDimensions
            }
            width = Int(pixelSize.width)
            height = Int(pixelSize.height)
        }

        // Copy file to media storage
        _ = try storage.copyMedia(from: url, filename: filename)

        // Generate thumbnail
        if isVideo {
            if let posterFrame = try? await VideoFrameExtractor.extractPosterFrame(from: storage.mediaURL(filename: filename)) {
                // Use poster frame pixel dimensions as authoritative —
                // they reflect the true display aspect ratio (handles PAR, rotation)
                if let pixelSize = posterFrame.pixelSize, Int(pixelSize.width) > 0, Int(pixelSize.height) > 0 {
                    width = Int(pixelSize.width)
                    height = Int(pixelSize.height)
                }
                _ = try? ThumbnailService.generateThumbnail(from: posterFrame, id: id, storage: storage)
            }
        } else {
            _ = try? await ThumbnailService.generateThumbnail(from: storage.mediaURL(filename: filename), id: id, storage: storage)
        }

        // Create SwiftData model
        let item = MediaItem(id: id, mediaType: mediaType, filename: filename, width: width, height: height, duration: duration)

        item.embeddedVideoMetadata = embeddedMetadata

        // Assign to space if specified
        if let spaceId {
            let descriptor = FetchDescriptor<Space>(predicate: #Predicate { $0.id == spaceId })
            if let space = try? context.fetch(descriptor).first {
                item.addSpace(space)
            }
        }

        context.insert(item)

        // Set sourceURL after insert so SwiftData tracks the property change
        item.sourceURL = sourceURL

        try context.save()
        sidecarService.writeSidecar(for: item)
        checkForDuplicates(of: item, context: context)

        if analyze {
            Task { @MainActor [weak self] in
                await self?.analyzeItem(item, context: context)
            }
        }
        return item
    }

    private func checkForDuplicates(of item: MediaItem, context: ModelContext) {
        // Other storage has no window that shows the answer.
        guard storage === MediaStorageService.shared else { return }
        DuplicateCheck.shared.check(
            [item.id], in: context, folders: .init(originals: storage.mediaDir, thumbnails: storage.thumbnailDir))
    }

    // Shared by every window and the import queue, which each have their own ImportService.
    private static var runningAnalyses: [UUID: (itemID: String, task: Task<Bool, Never>)] = [:]
    private static var repeatRequests = Set<String>()

    /// Stops work on an item that is being deleted.
    static func cancelAnalysis(of itemID: String) {
        repeatRequests.remove(itemID)
        for analysis in runningAnalyses.values where analysis.itemID == itemID { analysis.task.cancel() }
    }

    /// Returns false when analysing more items would fail for the same reason.
    /// With `repeatIfBusy`, an item that is already being analysed is analysed again afterwards,
    /// so guidance added in the meantime applies.
    @discardableResult
    func analyzeItem(
        _ item: MediaItem, context: ModelContext, downloadIfNeeded: Bool = false, repeatIfBusy: Bool = false,
        userInitiated: Bool = false
    ) async -> Bool {
        guard !item.isRemoved else { return true }
        let itemID = item.id
        if item.isAnalyzing, repeatIfBusy {
            Self.repeatRequests.insert(itemID)
            return true
        }

        let key = UUID()
        let task = Task { await performAnalysis(of: item, context: context, downloadIfNeeded: downloadIfNeeded, userInitiated: userInitiated) }
        Self.runningAnalyses[key] = (itemID, task)
        let canContinue = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        Self.runningAnalyses[key] = nil

        guard !item.isRemoved, !item.isAnalyzing, Self.repeatRequests.remove(itemID) != nil,
              canContinue, !Task.isCancelled else { return canContinue }
        return await analyzeItem(item, context: context, downloadIfNeeded: downloadIfNeeded)
    }

    private func performAnalysis(of item: MediaItem, context: ModelContext, downloadIfNeeded: Bool, userInitiated: Bool) async -> Bool {
        let itemID = item.id
        // Prevent duplicate analysis (e.g. SyncWatcher detecting our own sidecar write)
        guard !item.isAnalyzing else {
            print("[Analysis] Skipping \(item.id) — already analyzing")
            return true
        }

        let priorDate = item.analysisResult?.analyzedAt
        let started = Date()
        let priorContext = item.analysisResult?.imageContext
        let screens = VideoScreens.limit
        var provider = providerOverride
            ?? AIProvider(rawValue: UserDefaults.standard.string(forKey: "aiProvider") ?? "openai")
            ?? .openai
        let chosenProvider = provider
        if item.isVideo && (screens == 0 || (provider.requiresAPIKey && !KeychainService.exists(service: provider.keychainService))) {
            provider = .appleIntelligence
        }
        guard !provider.requiresAPIKey || KeychainService.exists(service: provider.keychainService) else {
            if userInitiated { analysisAlertError = "Add an API key in Settings to analyze this \(item.isVideo ? "video" : "image")." }
            print("[Analysis] No API key for \(provider.rawValue), skipping")
            return true
        }

        if !item.isVideo && provider == .appleIntelligence {
            let availability = analysisService.appleIntelligenceAvailability
            guard availability == .ready else {
                if userInitiated { analysisAlertError = availability.statusMessage }
                print("[Analysis] Apple Intelligence unavailable: \(availability.statusTitle)")
                return true
            }
        }

        if storage.isUsingiCloud, storage.mediaDownloadState(filename: item.filename) != .downloaded {
            guard downloadIfNeeded else { return true }
            guard storage.keepsOriginalsDownloaded else {
                analysisAlertError = "Open the online-only item in fullscreen before running analysis."
                return false
            }
            guard await storage.localMediaURL(filename: item.filename) != nil else {
                if !Task.isCancelled, !item.isRemoved {
                    analysisAlertError = "Couldn't download the original from iCloud."
                }
                return item.isRemoved
            }
        }

        let storedModel = modelOverride
            ?? UserDefaults.standard.string(forKey: "\(provider.rawValue)Model")
            ?? ModelDiscoveryService.autoModelValue
        let isAutoResolved = provider != .appleIntelligence
            && storedModel == ModelDiscoveryService.autoModelValue
        let model: String
        if provider == .appleIntelligence {
            model = provider.defaultModel
        } else if isAutoResolved {
            model = await ModelDiscoveryService.shared.resolveAutoModel(for: provider)
        } else {
            model = storedModel
        }
        guard !Task.isCancelled, !item.isRemoved, !item.isAnalyzing else { return true }
        print("[Analysis] Starting analysis with \(provider.rawValue)/\(model) for \(item.id)")

        item.isAnalyzing = true
        analysisAlertError = nil
        context.saveOrLog()

        do {
            let result: AnalysisResult
            let storage = self.storage

            let resolvedGuidance = SpaceGuidanceResolver.resolve(for: item)
            let guidance = resolvedGuidance.guidance
            let spaceContext = resolvedGuidance.spaceContext
            print("[Analysis] Guidance for \(item.id): \(guidance ?? "<default>")")

            do {
                result = try await runAnalysis(item, storage: storage, screens: screens, provider: provider, model: model, guidance: guidance, spaceContext: spaceContext)
            } catch where isAutoResolved && Self.indicatesUnusableModel(error) {
                // An auto-picked model the provider rejects outright is most likely retired,
                // so drop it and re-resolve rather than surfacing a dead end to the user.
                ModelDiscoveryService.shared.clearCache(for: provider)
                let fallback = await ModelDiscoveryService.shared.resolveAutoModel(for: provider, excluding: [model])
                guard fallback != model else { throw error }
                print("[Analysis] \(model) was rejected; retrying with \(fallback)")
                result = try await runAnalysis(item, storage: storage, screens: screens, provider: provider, model: fallback, guidance: guidance, spaceContext: spaceContext)
            }

            guard !item.isRemoved else {
                print("[Analysis] Discarded the result for \(itemID) because it was deleted")
                return true
            }
            print("[Analysis] Success for \(itemID): \(result.patterns.count) patterns")
            if item.isVideo {
                guard result.canReplace(item.analysisResult, readAt: priorDate, described: priorContext) else {
                    item.isAnalyzing = false
                    context.saveOrLog()
                    return true
                }
                result.analyzedAt = max(started, item.analysisResult?.analyzedAt ?? started)
                result.preserveVideoLabels(from: item.analysisResult, isStandIn: provider != chosenProvider)
            }
            item.analysisResult = result
            item.isAnalyzing = false
            item.analysisError = nil
            context.saveOrLog()
            sidecarService.writeAnalysis(for: item)
            NotificationCenter.default.post(name: .searchIndexItemChanged, object: nil, userInfo: ["itemId": item.id])
            return true
        } catch {
            guard !item.isRemoved else { return true }
            print("[Analysis] Failed for \(itemID): \(error)")
            item.isAnalyzing = false
            guard !Task.isCancelled else {
                context.saveOrLog()
                return true
            }
            if let analysisError = error as? AIAnalysisService.AnalysisError,
               case .appleIntelligenceUnavailable = analysisError {
                item.analysisError = nil
                analysisAlertError = nil
            } else {
                let message = provider.connectionMessage(for: error) ?? error.localizedDescription
                item.analysisError = message
                analysisAlertError = message
            }
            context.saveOrLog()
            return Self.affectsOnlyThisItem(error)
        }
    }

    /// A file that can't be read says nothing about the next one. Provider, account and network errors do.
    static func affectsOnlyThisItem(_ error: Error) -> Bool {
        if error is ImportError || error is VideoFrameExtractor.VideoError || error is AIAnalysisService.VideoReadError { return true }
        if case .imageConversionFailed? = error as? AIAnalysisService.AnalysisError { return true }
        return [AVFoundationErrorDomain, NSCocoaErrorDomain].contains((error as NSError).domain)
    }

    private func runAnalysis(
        _ item: MediaItem,
        storage: MediaStorageService,
        screens: Int,
        provider: AIProvider,
        model: String,
        guidance: String?,
        spaceContext: String?
    ) async throws -> AnalysisResult {
        guard !item.isRemoved else { throw CancellationError() }
        if item.isVideo {
            let url = storage.mediaURL(filename: item.filename)
            return try await analysisService.analyzeVideo(url: url, provider: provider, model: model, screens: screens, guidance: guidance, spaceContext: spaceContext)
        }
        guard let image = NSImage(contentsOf: storage.mediaURL(filename: item.filename)) else {
            throw ImportError.cannotReadDimensions
        }
        return try await analysisService.analyze(image: image, provider: provider, model: model, guidance: guidance, spaceContext: spaceContext)
    }

    /// True for the statuses that mean "this model cannot serve this request" — a bad or
    /// retired model ID (404) or a body the model won't accept (400). Auth, quota and rate
    /// limits are deliberately excluded: swapping models cannot fix those.
    static func indicatesUnusableModel(_ error: Error) -> Bool {
        if let ollamaError = error as? OllamaError {
            return ollamaError == .modelNotInstalled
        }
        guard let analysisError = error as? AIAnalysisService.AnalysisError,
              case .apiError(let code, _, _) = analysisError else { return false }
        return code == 400 || code == 404
    }

    private func needsAnalysis(_ item: MediaItem) -> Bool {
        guard item.analysisError == nil, !item.isAnalyzing else { return false }
        if item.analysisResult == nil { return true }
        guard item.awaitsDescription, VideoScreens.limit > 0 else { return false }
        let provider = providerOverride
            ?? AIProvider(rawValue: UserDefaults.standard.string(forKey: "aiProvider") ?? "openai")
            ?? .openai
        return provider.requiresAPIKey && KeychainService.exists(service: provider.keychainService)
    }

    func analyzeUnanalyzedItems(from items: [MediaItem], context: ModelContext) async {
        // Items deleted since the caller listed them can't be read.
        backlog.removeAll(where: \.isRemoved)
        let unanalyzed = items.filter {
            !$0.isRemoved && needsAnalysis($0)
                && (!storage.isUsingiCloud || storage.mediaDownloadState(filename: $0.filename) == .downloaded)
        }
        let waiting = Set(backlog.map(\.id))
        backlog += unanalyzed.filter { !waiting.contains($0.id) }

        // Imports, sync and activation can all ask at once. Work through one list, one item at a time.
        if backlogTask == nil, !backlog.isEmpty {
            print("[Analysis] Batch analyzing \(backlog.count) unanalyzed items")
            backlogTask = Task {
                await drainBacklog(context: context)
                backlogTask = nil
            }
        }
        await backlogTask?.value
    }

    private func drainBacklog(context: ModelContext) async {
        while let item = backlog.first {
            backlog.removeFirst()
            // It may have been deleted, or analysed on another device, while it waited.
            guard !item.isRemoved, needsAnalysis(item) else { continue }
            guard await analyzeItem(item, context: context) else {
                backlog = []
                return
            }
            await Task.yield()
        }
    }

    /// Retry the affected items first, then resume the untouched queue. A failure that would
    /// affect every item, such as a missing connection, stops the batch again.
    func retryFailedItems(
        _ items: [MediaItem],
        continuingWith allItems: [MediaItem],
        context: ModelContext
    ) async {
        for item in items {
            guard await analyzeItem(item, context: context, downloadIfNeeded: true, userInitiated: true) else { return }
        }

        await analyzeUnanalyzedItems(from: allItems, context: context)
    }

    /// Import media from an X / Twitter post URL — resolves the tweet to a direct
    /// MP4 or image link and runs it through the standard URL import pipeline.
    func importFromTwitterURL(_ url: URL, into context: ModelContext, spaceId: String? = nil) async throws {
        let result = try await TwitterVideoService.extractMediaURL(from: url)
        switch result {
        case .video(let mediaURL), .image(let mediaURL):
            try await importFromURL(mediaURL, into: context, spaceId: spaceId, sourceURL: url.absoluteString)
        }
    }

    /// Import media from a remote HTTP/HTTPS URL — downloads the file, determines its type,
    /// and runs it through the standard import pipeline.
    func importFromURL(_ url: URL, into context: ModelContext, spaceId: String? = nil, sourceURL: String? = nil) async throws {
        let (data, response) = try await URLSession.shared.data(from: url)

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw ImportError.downloadFailed(code)
        }

        let ext = Self.fileExtension(
            from: httpResponse.value(forHTTPHeaderField: "Content-Type"),
            urlPathExtension: url.pathExtension.lowercased()
        )

        guard let ext, (imageTypes.contains(ext) || videoTypes.contains(ext)) else {
            throw ImportError.unsupportedFileType(ext ?? "unknown")
        }

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "." + ext)
        try data.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        try await importSingleFile(tempFile, into: context, spaceId: spaceId, sourceURL: sourceURL)
    }

    /// Import a link that an AI app supplied. Unlike a link the user pastes, it is only
    /// followed to public sites, and its size is limited.
    func importPublicLink(_ url: URL, into context: ModelContext, spaceId: String?) async throws -> MediaItem {
        var mediaURL = url
        if TwitterVideoService.isTwitterURL(url) {
            switch try await TwitterVideoService.extractMediaURL(from: url) {
            case .video(let resolved), .image(let resolved): mediaURL = resolved
            }
        }
        let (download, contentType) = try await RemoteMediaDownload.download(mediaURL)
        defer { try? FileManager.default.removeItem(at: download) }
        guard let ext = Self.fileExtension(
            from: contentType, urlPathExtension: mediaURL.pathExtension.lowercased()) else {
            throw ImportError.notMedia
        }
        let file = download.appendingPathExtension(ext)
        try FileManager.default.moveItem(at: download, to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await importSingleFile(file, into: context, spaceId: spaceId, sourceURL: url.absoluteString)
    }

    /// Map a Content-Type MIME string to a file extension. Falls back to URL path extension.
    static func fileExtension(from contentType: String?, urlPathExtension: String?) -> String? {
        if let mime = contentType?.lowercased().split(separator: ";").first?.trimmingCharacters(in: .whitespaces) {
            if let ext = SupportedMedia.mimeToExtension[mime] { return ext }
        }

        if let ext = urlPathExtension, SupportedMedia.allExtensions.contains(ext) { return ext }
        return nil
    }

    enum ImportError: LocalizedError {
        case unsupportedFileType(String)
        case cannotReadDimensions
        case downloadFailed(Int)
        case notMedia

        var errorDescription: String? {
            switch self {
            case .unsupportedFileType(let ext): return "Unsupported file type: .\(ext)"
            case .cannotReadDimensions: return "Cannot read image dimensions"
            case .downloadFailed(let code): return "Download failed (HTTP \(code))"
            case .notMedia: return "The link isn't an image, GIF or video that Snapwell supports."
            }
        }
    }
}
