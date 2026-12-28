import Testing
import SwiftData
import ImageIO
import UIKit
import UniformTypeIdentifiers
import Foundation
@testable import Snapwell

@Suite("ImageImportService", .tags(.filesystem))
struct ImageImportServiceTests {

    @Test("GIF originals survive import, thumbnail creation and library sync")
    @MainActor func importGIF() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let data = GIFFixture.data
        let result = await ImageImportService.importItems([.image(try stage(data))], to: root)
        #expect(result.successCount == 1)
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let sync = SyncService(isUsingiCloud: false)
        #expect(await sync.sync(rootURL: root, context: context) == 0)
        let item = try #require(context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.isGIF)
        #expect(!item.isVideo)
        #expect(try Data(contentsOf: root.appendingPathComponent("images/\(item.filename)")) == data)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("thumbnails/\(item.id).jpg").path))
    }

    private func makeTempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapwellImportTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Like the pickers, which copy each original under whatever name it came with.
    private func stage(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).picked")
        try data.write(to: url)
        return url
    }

    @Test("Photos keep their original bytes and format, with dimensions as displayed", arguments: [UTType.jpeg, .heic])
    @MainActor func originalsAreKept(type: UTType) async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        let image = try #require(makeTestImage(width: 40, height: 20).cgImage)
        // Orientation 6 is an iPhone photo taken upright: stored sideways, shown rotated.
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let staged = try stage(data as Data)

        let result = await ImageImportService.importItems([.image(staged)], to: root)

        #expect(result.successCount == 1)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        let file = try #require(try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("images"), includingPropertiesForKeys: nil).first)
        #expect(file.pathExtension == (type == .jpeg ? "jpg" : "heic"))
        #expect(try Data(contentsOf: file) == data as Data)
        let id = file.deletingPathExtension().lastPathComponent
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sidecar = try decoder.decode(
            SidecarMetadata.self, from: Data(contentsOf: root.appendingPathComponent("metadata/\(id).json")))
        #expect(sidecar.width == image.height && sidecar.height == image.width)
    }

    private func cleanup(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeTestImage(width: Int = 100, height: Int = 100) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        return renderer.image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    @Test("Large images are sent to AI at the size the provider needs, whatever the screen's scale")
    func analysisUploadIsSmall() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 1500), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3000, height: 1500))
        }
        let encoded = try #require(AIAnalysisService.imageToBase64(image))
        let data = try #require(Data(base64Encoded: encoded))
        let sent = try #require(OriginalImage(data))
        #expect(sent.width == Int(AIAnalysisService.maxImageDimension))
        #expect(sent.height == Int(AIAnalysisService.maxImageDimension) / 2)
    }

    @Test("Originals decode again after memory eviction and retain PNG alpha")
    @MainActor func originalPreservesTransparency() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let diskCache = root.appendingPathComponent("cache")
        let cache = ThumbnailCache(diskCacheDir: diskCache)
        let original = root.appendingPathComponent("transparent.png")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        try #require(image.pngData()).write(to: original)

        for _ in 0..<2 {
            let result = await cache.loadImage(for: original)
            let decoded = try #require(result.image?.cgImage)
            #expect([CGImageAlphaInfo.first, .last, .premultipliedFirst, .premultipliedLast].contains(decoded.alphaInfo))
            #expect(!result.wasCached)
            cache.clear()
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: diskCache.path).isEmpty)
    }

    @Test("Imported video tags reach search through sync and survive analysis edits")
    @MainActor func importedVideoTagsReachSearch() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let source = try EmbeddedVideoMetadataTests.fixture("embedded-itunes")
        let stagedVideo = root.appendingPathComponent("source.mp4")
        try FileManager.default.copyItem(at: source, to: stagedVideo)
        let result = await ImageImportService.importItems([.video(stagedVideo)], to: root)
        #expect(result.successCount == 1)

        let container = try TestContainer.create()
        let context = ModelContext(container)
        let sync = SyncService(isUsingiCloud: false)
        #expect(await sync.sync(rootURL: root, context: context) == 0)
        let item = try #require(context.fetch(FetchDescriptor<MediaItem>()).first)
        let metadata = try #require(item.embeddedVideoMetadata)
        #expect(metadata["description"] == ["  Replacement threaded foot for workbench  "])
        #expect(item.analysisResult == nil)
        let index = SearchIndexService()
        index.buildIndex(items: [item])
        #expect(index.search(query: "leveling foot").map(\.itemId) == [item.id])

        item.analysisResult = AnalysisResult(imageContext: "A purple video", imageSummary: "Purple",
                                             patterns: [], provider: "fixture", model: "fixture")
        SidecarWriteService.writeAnalysis(for: item, rootURL: root)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sidecarURL = root.appendingPathComponent("metadata/\(item.id).json")
        let sidecar = try decoder.decode(SidecarMetadata.self, from: Data(contentsOf: sidecarURL))
        #expect(sidecar.embeddedVideoMetadata == metadata)
        #expect(sidecar.imageSummary == "Purple")
    }

    @Test("Single image import publishes its original, shared JPEG and sidecar")
    func singleImageImport() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }

        let image = makeTestImage()
        let result = await ImageImportService.importImages([image], to: root)

        #expect(result.successCount == 1)
        #expect(result.failureCount == 0)

        let imagesDir = root.appendingPathComponent("images")
        let metadataDir = root.appendingPathComponent("metadata")
        let imageFiles = try FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil)
        let jsonFiles = try FileManager.default.contentsOfDirectory(at: metadataDir, includingPropertiesForKeys: nil)

        #expect(imageFiles.count == 1)
        #expect(jsonFiles.count == 1)
        #expect(imageFiles[0].pathExtension == "png")
        #expect(jsonFiles[0].pathExtension == "json")
        let id = imageFiles[0].deletingPathExtension().lastPathComponent
        let thumbnail = try Data(contentsOf: root.appendingPathComponent("thumbnails/\(id).jpg"))
        #expect(UIImage(data: thumbnail) != nil)
    }

    @Test("Sidecar JSON contains correct dimensions")
    func sidecarDimensions() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }

        let image = makeTestImage(width: 200, height: 150)
        _ = await ImageImportService.importImages([image], to: root)

        let metadataDir = root.appendingPathComponent("metadata")
        let jsonFiles = try FileManager.default.contentsOfDirectory(at: metadataDir, includingPropertiesForKeys: nil)
        let data = try Data(contentsOf: jsonFiles[0])

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sidecar = try decoder.decode(SidecarMetadata.self, from: data)

        // UIImage dimensions are in points, sidecar stores pixels (size * scale)
        // Simulator scale varies (e.g. @3x on iPhone 17 Pro), so verify ratio
        #expect(sidecar.width > 0)
        #expect(sidecar.height > 0)
        // Aspect ratio should match: 200/150 = 4/3
        let ratio = Double(sidecar.width) / Double(sidecar.height)
        #expect(abs(ratio - 4.0/3.0) < 0.01)
        #expect(sidecar.type == "image")
    }

    @Test("spaceId parameter is normalized to spaceIds in sidecar")
    func spaceIdInSidecar() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }

        let image = makeTestImage()
        _ = await ImageImportService.importImages([image], to: root, spaceId: "space-42")

        let metadataDir = root.appendingPathComponent("metadata")
        let jsonFiles = try FileManager.default.contentsOfDirectory(at: metadataDir, includingPropertiesForKeys: nil)
        let data = try Data(contentsOf: jsonFiles[0])

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sidecar = try decoder.decode(SidecarMetadata.self, from: data)

        #expect(sidecar.spaceIds == ["space-42"])
        #expect(sidecar.normalizedSpaceIDs == ["space-42"])
    }

    @Test("Multiple images returns correct counts")
    func multipleImages() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }

        let images = (0..<3).map { _ in makeTestImage() }
        let result = await ImageImportService.importImages(images, to: root)

        #expect(result.successCount == 3)
        #expect(result.failureCount == 0)

        let imageFiles = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("images"),
            includingPropertiesForKeys: nil
        )
        #expect(imageFiles.count == 3)
    }

    @Test("Generated ID is a valid UUID")
    func idFormat() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }

        let image = makeTestImage()
        _ = await ImageImportService.importImages([image], to: root)

        let imageFiles = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("images"),
            includingPropertiesForKeys: nil
        )
        let filename = imageFiles[0].deletingPathExtension().lastPathComponent
        // ID is a UUID string (e.g. "AB2D0053-8EEE-4D8D-A9B8-A9CB826BC718")
        #expect(UUID(uuidString: filename) != nil)
    }

    @Test("Mixed import reports a video that cannot be decoded")
    @MainActor func mixedImportReportsInvalidVideo() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let video = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).mov")
        try Data([0, 1, 2, 3]).write(to: video)
        var progress: [Int] = []
        let result = await ImageImportService.importItems(
            [.image(try stage(#require(makeTestImage().pngData()))), .video(video)], to: root
        ) { completed, _ in progress.append(completed) }
        #expect(result.successCount == 1)
        #expect(result.failureCount == 1)
        #expect(progress == [1, 2])
        #expect(!FileManager.default.fileExists(atPath: video.path))
    }

    @Test("Mixed import keeps picker order and writes video metadata and thumbnail")
    @MainActor func mixedImportKeepsOrder() async throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let fixture = try EmbeddedVideoMetadataTests.fixture("embedded-itunes")
        let stagedVideo = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).mp4")
        try FileManager.default.copyItem(at: fixture, to: stagedVideo)
        defer { try? FileManager.default.removeItem(at: stagedVideo) }

        let png = try #require(makeTestImage().pngData())
        var typesAfterEachItem: [[String]] = []
        let result = await ImageImportService.importItems(
            [.image(try stage(png)), .video(stagedVideo), .image(try stage(png))], to: root
        ) { _, _ in
            let metadata = root.appendingPathComponent("metadata")
            let urls = (try? FileManager.default.contentsOfDirectory(at: metadata, includingPropertiesForKeys: nil)) ?? []
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            typesAfterEachItem.append(urls.compactMap { url in
                (try? decoder.decode(SidecarMetadata.self, from: Data(contentsOf: url)))?.type
            }.sorted())
        }

        #expect(result.successCount == 3)
        #expect(result.failureCount == 0)
        #expect(typesAfterEachItem == [["image"], ["image", "video"], ["image", "image", "video"]])
        let media = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("images"), includingPropertiesForKeys: nil
        )
        let video = try #require(media.first { $0.pathExtension == "mp4" })
        let id = video.deletingPathExtension().lastPathComponent
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("thumbnails/\(id).jpg").path))
        #expect(!FileManager.default.fileExists(atPath: stagedVideo.path))
    }
}
