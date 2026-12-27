import Testing
import SwiftData
import AppKit
@testable import Snapwell

/// Integration tests for Mac ImportService: file → SwiftData → sidecar flow.
/// Analysis is skipped because no API key is configured in the test environment.
@Suite(.tags(.integration))
struct ImportServiceIntegrationTests {
    let tempRoot: URL
    let storage: MediaStorageService
    let sidecarService: MetadataSidecarService
    let container: ModelContainer
    let context: ModelContext

    init() throws {
        tempRoot = try IntegrationTestSupport.makeTempRoot()
        storage = MediaStorageService(baseURL: tempRoot)
        sidecarService = MetadataSidecarService(storage: storage)
        container = try TestContainer.create()
        context = ModelContext(container)
    }


    /// Create a minimal 2x2 PNG file for import testing.
    private func createTestPNG() throws -> URL {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.lockFocus()
        NSColor.red.drawSwatch(in: NSRect(x: 0, y: 0, width: 2, height: 2))
        image.unlockFocus()

        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            throw TestError.cannotCreatePNG
        }

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".png")
        try pngData.write(to: tempFile)
        return tempFile
    }

    enum TestError: Error { case cannotCreatePNG }

    @Test("Imported video tags are searchable before analysis and survive reanalysis")
    @MainActor func importedVideoTagsSurviveAnalysis() async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        let source = try EmbeddedVideoMetadataTests.fixture("embedded-keyed")
        let importer = ImportService(storage: storage, sidecarService: sidecarService)
        try await importer.importSingleFile(source, into: context, spaceId: nil, analyze: false)
        let item = try #require(context.fetch(FetchDescriptor<MediaItem>()).first)
        let index = SearchIndexService()
        index.buildIndex(items: [item])
        #expect(item.analysisResult == nil)
        #expect(index.search(query: "threaded stud").map(\.itemId) == [item.id])
        let original = try #require(sidecarService.readSidecar(id: item.id)?.embeddedVideoMetadata)
        #expect(original["description"] == ["  Replacement threaded foot for workbench  "])
        #expect(try Data(contentsOf: storage.mediaURL(filename: item.filename)) == Data(contentsOf: source))

        for color in ["orange", "purple"] {
            let analyzer = StubAppleIntelligenceAnalyzer(
                availability: .ready,
                output: AppleIntelligenceOutput(imageContext: "A \(color) video", imageSummary: color, patterns: [])
            )
            let service = ImportService(storage: storage, sidecarService: sidecarService,
                                        analysisService: AIAnalysisService(appleIntelligenceAnalyzer: analyzer),
                                        providerOverride: .appleIntelligence)
            #expect(await service.analyzeItem(item, context: context))
            index.addToIndex(item: item)
            #expect(index.search(query: "\(color) threaded stud").map(\.itemId) == [item.id])
            #expect(sidecarService.readSidecar(id: item.id)?.embeddedVideoMetadata == original)
            #expect(item.matchingMoments(color).first?.seconds == 0)
            #expect(sidecarService.readSidecar(id: item.id)?.moments == item.videoMoments)
        }
    }

    @Test("A link from an AI app can't reach local files or this Mac")
    @MainActor func publicLinkRefusesLocalAddresses() async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        let importer = ImportService(storage: storage, sidecarService: sidecarService)
        for link in ["https://127.0.0.1/a.png", "file:///System/Library/a.png"] {
            await #expect(throws: RemoteMediaDownload.DownloadError.notPublic) {
                _ = try await importer.importPublicLink(try #require(URL(string: link)), into: context, spaceId: nil)
            }
        }
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 0)
    }

    @Test("The queue folder imports finished media once and leaves other files alone")
    @MainActor func importQueue() async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        let importer = ImportService(storage: storage, sidecarService: sidecarService)
        let png = try createTestPNG()
        defer { try? FileManager.default.removeItem(at: png) }
        let good = storage.queueDir.appendingPathComponent("good.png")
        let broken = storage.queueDir.appendingPathComponent("broken.png")
        let notes = storage.queueDir.appendingPathComponent("notes.txt")
        try FileManager.default.copyItem(at: png, to: good)
        try Data("not an image".utf8).write(to: broken)
        try Data("notes".utf8).write(to: notes)

        let patient = ImportQueue(storage: storage, importService: importer, settleTime: 60)
        #expect(await patient.importSettledFiles(context: context))
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 0)

        let queue = ImportQueue(storage: storage, importService: importer, settleTime: 0)
        #expect(await queue.importSettledFiles(context: context) == false)
        #expect(await queue.importSettledFiles(context: context) == false)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1)
        #expect(items.allSatisfy { storage.mediaExists(filename: $0.filename) })
        #expect(!FileManager.default.fileExists(atPath: good.path))
        #expect(FileManager.default.fileExists(atPath: broken.path))
        #expect(FileManager.default.fileExists(atPath: notes.path))
    }

    @Test("Import creates MediaItem in SwiftData")
    @MainActor func importFileCreatesMediaItem() async throws {
        let pngURL = try createTestPNG()
        defer { try? FileManager.default.removeItem(at: pngURL) }

        let importService = ImportService(storage: storage, sidecarService: sidecarService)
        try await importService.importSingleFile(pngURL, into: context, spaceId: nil)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.mediaType == .image)
        #expect(item.width > 0)
        #expect(item.height > 0)
    }

    @Test("Import copies media file to storage directory")
    @MainActor func importFileCopiesMediaToStorage() async throws {
        let pngURL = try createTestPNG()
        defer { try? FileManager.default.removeItem(at: pngURL) }

        let importService = ImportService(storage: storage, sidecarService: sidecarService)
        try await importService.importSingleFile(pngURL, into: context, spaceId: nil)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)

        #expect(storage.mediaExists(filename: item.filename))
    }

    @Test("Copied JPEG retains its extension and encoded bytes")
    @MainActor func jpegImportKeepsFormat() async throws {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.lockFocus()
        NSColor.blue.drawSwatch(in: NSRect(x: 0, y: 0, width: 2, height: 2))
        image.unlockFocus()
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        let source = tempRoot.appendingPathComponent("source.jpg")
        try jpeg.write(to: source)

        let service = ImportService(storage: storage, sidecarService: sidecarService)
        try await service.importSingleFile(source, into: context, spaceId: nil, analyze: false)
        let item = try #require(context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.filename.hasSuffix(".jpg"))
        #expect(try Data(contentsOf: storage.mediaURL(filename: item.filename)) == jpeg)
    }

    @Test("Batch import reports the actual successes and failures")
    @MainActor func batchImportReportsFailures() async throws {
        let image = try createTestPNG()
        defer { try? FileManager.default.removeItem(at: image) }
        let unsupported = tempRoot.appendingPathComponent("unsupported.txt")
        try "bad".write(to: unsupported, atomically: true, encoding: .utf8)
        let service = ImportService(storage: storage, sidecarService: sidecarService)
        let result = await service.importFiles([image, unsupported], into: context)
        #expect(result.successCount == 1)
        #expect(result.failureCount == 1)
    }

    @Test("Import writes sidecar JSON to metadata directory")
    @MainActor func importFileWritesSidecar() async throws {
        let pngURL = try createTestPNG()
        defer { try? FileManager.default.removeItem(at: pngURL) }

        let importService = ImportService(storage: storage, sidecarService: sidecarService)
        try await importService.importSingleFile(pngURL, into: context, spaceId: nil)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)

        let sidecar = sidecarService.readSidecar(id: item.id)
        #expect(sidecar != nil)
        #expect(sidecar?.type == "image")
        #expect(sidecar?.width == item.width)
    }

    @Test("Import assigns space when spaceId provided")
    @MainActor func importFileAssignsSpace() async throws {
        let space = Space(id: "sp-import", name: "Imports", order: 0)
        context.insert(space)
        context.saveOrLog()

        let pngURL = try createTestPNG()
        defer { try? FileManager.default.removeItem(at: pngURL) }

        let importService = ImportService(storage: storage, sidecarService: sidecarService)
        try await importService.importSingleFile(pngURL, into: context, spaceId: "sp-import")

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)
        #expect(item.belongs(to: "sp-import"))
    }

    @Test("Import sets sourceURL after insert")
    @MainActor func importFileSetsSourceURL() async throws {
        let pngURL = try createTestPNG()
        defer { try? FileManager.default.removeItem(at: pngURL) }

        let importService = ImportService(storage: storage, sidecarService: sidecarService)
        try await importService.importSingleFile(pngURL, into: context, spaceId: nil, sourceURL: "https://x.com/post/789")

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)
        #expect(item.sourceURL == "https://x.com/post/789")
    }

    @Test("Sidecar references an item that exists in SwiftData (save before sidecar)")
    @MainActor func importFileSavesBeforeSidecar() async throws {
        let pngURL = try createTestPNG()
        defer { try? FileManager.default.removeItem(at: pngURL) }

        let importService = ImportService(storage: storage, sidecarService: sidecarService)
        try await importService.importSingleFile(pngURL, into: context, spaceId: nil)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)

        // The sidecar's ID must match an item that was saved to the DB
        let sidecar = try #require(sidecarService.readSidecar(id: item.id))
        #expect(sidecar.id == item.id)
    }

    @Test("Import then sync does not duplicate the item")
    @MainActor func importThenSyncDoesNotDuplicate() async throws {
        let pngURL = try createTestPNG()
        defer { try? FileManager.default.removeItem(at: pngURL) }

        let importService = ImportService(storage: storage, sidecarService: sidecarService)
        try await importService.importSingleFile(pngURL, into: context, spaceId: nil)

        // Now run SyncWatcher initial sync on the same directory
        let watcher = SyncWatcher(storage: storage, sidecarService: sidecarService)
        await watcher.initialSync(context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1) // Should NOT have duplicated
    }

    @Test("Import rejects unsupported file extension")
    @MainActor func importRejectsUnsupportedExtension() async throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".txt")
        try "hello".write(to: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let importService = ImportService(storage: storage, sidecarService: sidecarService)
        await #expect(throws: ImportService.ImportError.self) {
            _ = try await importService.importSingleFile(tempFile, into: context, spaceId: nil)
        }
    }
}
