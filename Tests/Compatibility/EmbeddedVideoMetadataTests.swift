import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import Snapwell

private final class VideoFixtureBundleMarker {}

@Suite("Embedded video metadata")
struct EmbeddedVideoMetadataTests {
    static func fixture(_ name: String, extension ext: String = "mp4") throws -> URL {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: VideoFixtureBundleMarker.self)
        #endif
        return try #require(bundle.url(forResource: name, withExtension: ext))
    }

    @Test("Reads all seven descriptive fields from MP4", arguments: ["embedded-itunes", "embedded-keyed"])
    func readsMP4(name: String) async throws {
        let url = try Self.fixture(name)
        let metadata = try await EmbeddedVideoMetadataReader.read(from: AVURLAsset(url: url))
        #expect(metadata == [
            "title": ["Adjustable Foot Modification"],
            "description": ["  Replacement threaded foot for workbench  "],
            "keywords": ["leveling foot, threaded stud, workbench"],
            "comment": ["Prototype Élève"],
            "artist": ["Workshop Collective"],
            "album": ["Workbench Retrofit"],
            "genre": ["Fabrication"]
        ])
    }

    @Test("Reads QuickTime user data")
    func readsMOV() async throws {
        let url = try Self.fixture("embedded-quicktime", extension: "mov")
        let metadata = try await EmbeddedVideoMetadataReader.read(from: AVURLAsset(url: url))
        #expect(metadata["title"] == ["Adjustable Foot Modification"])
        #expect(metadata["keywords"] == ["leveling foot, threaded stud, workbench"])
        #expect(metadata["comment"] == ["Prototype Élève"])
        #expect(metadata["genre"] == ["Fabrication"])
    }

    @Test("Search finds source tags before analysis and after analysis is replaced")
    @MainActor
    func searchableWithoutAI() async throws {
        let url = try Self.fixture("embedded-keyed")
        let item = MediaItem(id: "tagged-video", mediaType: .video, filename: "tagged-video.mp4", width: 64, height: 64)
        item.embeddedVideoMetadata = try await EmbeddedVideoMetadataReader.read(from: AVURLAsset(url: url))
        let index = SearchIndexService()
        index.buildIndex(items: [item])

        for query in ["workbench", "threaded stud", "leveling foot", "prototype", "fabrication",
                      "workshop collective", "retrofit", "adjustable modification"] {
            #expect(index.search(query: query).map(\.itemId) == [item.id])
        }

        item.analysisResult = AnalysisResult(imageContext: "Orange demonstration", imageSummary: "orange",
                                             patterns: [], provider: "fixture", model: "fixture")
        index.addToIndex(item: item)
        #expect(index.search(query: "orange threaded stud").map(\.itemId) == [item.id])

        item.analysisResult = AnalysisResult(imageContext: "Purple demonstration", imageSummary: "purple",
                                             patterns: [], provider: "fixture", model: "fixture")
        index.addToIndex(item: item)
        #expect(index.search(query: "purple threaded stud").map(\.itemId) == [item.id])
        #expect(index.search(query: "orange threaded stud").isEmpty)
    }

    @Test("Backfill searches old videos and requests originals according to download policy",
          arguments: [true, false])
    @MainActor
    func backfillsUnscannedVideos(downloadOriginals: Bool) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let images = root.appendingPathComponent("images")
        let sidecars = root.appendingPathComponent("metadata")
        try files.createDirectory(at: images, withIntermediateDirectories: true)
        try files.createDirectory(at: sidecars, withIntermediateDirectories: true)
        let schema = Schema([MediaItem.self, Space.self, AnalysisResult.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)

        func stage(_ id: String, from source: URL?, tags: EmbeddedVideoMetadata? = nil) throws -> MediaItem {
            let filename = "\(id).mp4"
            let item = MediaItem(id: id, mediaType: .video, filename: filename, width: 64, height: 64)
            item.embeddedVideoMetadata = tags
            context.insert(item)
            if let source { try files.copyItem(at: source, to: images.appendingPathComponent(filename)) }
            var json: [String: Any] = [
                "id": id, "type": "video", "imageSummary": "Existing summary",
                "spaceIds": ["work"], "customField": "Existing value"
            ]
            json["embeddedVideoMetadata"] = tags
            try JSONSerialization.data(withJSONObject: json).write(to: sidecars.appendingPathComponent("\(id).json"))
            return item
        }

        let taggedFixture = try Self.fixture("embedded-keyed")
        #if SWIFT_PACKAGE
        let untaggedFixture = try Self.fixture("clip")
        #else
        let untaggedFixture = try #require(Bundle.main.url(forResource: "clip", withExtension: "mp4"))
        #endif
        let tagged = try stage("tagged", from: taggedFixture)
        let untagged = try stage("untagged", from: untaggedFixture)
        let scanned = try stage("already-scanned", from: taggedFixture, tags: [:])
        let pending = try stage("pending", from: nil)
        let broken = try stage("broken", from: nil)
        let brokenURL = images.appendingPathComponent(broken.filename)
        try Data([0, 1, 2]).write(to: brokenURL)
        let pendingURL = images.appendingPathComponent(pending.filename)
        let placeholder = ICloudFile.placeholderURL(for: pendingURL)
        try Data().write(to: placeholder)
        try context.save()

        let backfill = EmbeddedVideoMetadataBackfill()
        let index = SearchIndexService()
        let requests = AsyncStream<URL>.makeStream()
        let requester = DownloadRequester(request: { requests.continuation.yield($0) })
        #if os(macOS)
        let sidecarService = MetadataSidecarService(storage: MediaStorageService(baseURL: root, isUsingiCloud: true))
        #endif
        var updates: [String] = []
        func scan() async {
            await backfill.schedule(
                rootURL: root, context: context, isUsingiCloud: true, downloadRequester: requester,
                downloadOriginals: downloadOriginals,
                write: { id, metadata in
                    #if os(macOS)
                    return sidecarService.writeEmbeddedVideoMetadata(metadata, id: id)
                    #else
                    return SidecarWriteService.writeEmbeddedVideoMetadata(metadata, id: id, rootURL: root, isUsingiCloud: true)
                    #endif
                },
                onTagsAdded: { item in
                    index.addToIndex(item: item)
                    updates.append(item.id)
                }
            ).value
        }

        await scan()
        requests.continuation.finish()
        var downloadRequests = requests.stream.makeAsyncIterator()
        let expectedRequest = downloadOriginals ? pendingURL.standardizedFileURL : nil
        #expect(await downloadRequests.next() == expectedRequest)
        #expect(await downloadRequests.next() == nil)

        #expect(tagged.analysisResult == nil)
        #expect(index.search(query: "threaded stud").map(\.itemId) == [tagged.id])
        #expect(untagged.embeddedVideoMetadata == [:])
        #expect(scanned.embeddedVideoMetadata == [:])
        #expect(pending.embeddedVideoMetadata == nil)
        #expect(broken.embeddedVideoMetadata == nil)
        #expect(updates == [tagged.id])
        let taggedSidecarData = try Data(contentsOf: sidecars.appendingPathComponent("tagged.json"))
        let taggedSidecar = try #require(JSONSerialization.jsonObject(with: taggedSidecarData) as? [String: Any])
        #expect(taggedSidecar["embeddedVideoMetadata"] as? EmbeddedVideoMetadata == tagged.embeddedVideoMetadata)
        #expect(taggedSidecar["imageSummary"] as? String == "Existing summary")
        #expect(taggedSidecar["spaceIds"] as? [String] == ["work"])
        #expect(taggedSidecar["customField"] as? String == "Existing value")
        let untaggedSidecarData = try Data(contentsOf: sidecars.appendingPathComponent("untagged.json"))
        let untaggedSidecar = try #require(JSONSerialization.jsonObject(with: untaggedSidecarData) as? [String: Any])
        #expect(untaggedSidecar["embeddedVideoMetadata"] as? EmbeddedVideoMetadata == [:])

        try files.removeItem(at: placeholder)
        try files.copyItem(at: taggedFixture, to: pendingURL)
        try files.removeItem(at: brokenURL)
        try files.copyItem(at: untaggedFixture, to: brokenURL)
        await scan()
        #expect(updates == [tagged.id, pending.id])
        #expect(broken.embeddedVideoMetadata == [:])
        #expect(Set(index.search(query: "threaded stud").map(\.itemId)) == [tagged.id, pending.id])
    }
}
