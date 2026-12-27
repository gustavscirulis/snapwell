import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import Snapwell

private final class VideoFixtureBundleMarker {}

@Suite("Embedded video metadata")
struct EmbeddedVideoMetadataTests {
    @Test("The scrubber groups steps by task and keeps precise search targets")
    func taskChapters() {
        let moments = [
            VideoMoment(seconds: 0, title: "Browse products", detail: "Grid", keywords: ""),
            VideoMoment(seconds: 8, title: "Open filters", detail: "Sheet", keywords: ""),
            VideoMoment(seconds: 14, title: "Select filter options", detail: "Choose blue", keywords: "azure"),
            VideoMoment(seconds: 23, title: "Apply filters", detail: "Updated grid", keywords: ""),
            VideoMoment(seconds: 35, title: "Product details", detail: "View jacket", keywords: ""),
            VideoMoment(seconds: 47, title: "It sliouid souiia like me", detail: "", keywords: "unreadable")
        ]
        let chapters = VideoMoment.chapters(moments, duration: 58)
        #expect(chapters.map(\.seconds) == [0, 8, 35])
        #expect(SearchIndexService.matchingMoments(moments, query: "azure").first?.seconds == 14)
    }

    @Test("Legacy text fragments never become chapter names or artificial breaks")
    func localChapters() {
        let fragments = (0..<20).map {
            VideoMoment(seconds: Double($0 * 2), title: "iiot like d LartJ.", detail: "", keywords: "caption")
        }
        let continuous = VideoMoment.chapters(fragments, duration: 58)
        #expect(continuous.count == 1)
        #expect(continuous.first?.title == "")
        let cut = VideoMoment(seconds: 41, title: "Scene 21", detail: "", keywords: "")
        let scenes = VideoMoment.chapters(fragments + [cut], duration: 58)
        #expect(scenes.map(\.title) == ["Chapter 1", "Chapter 2"])
        #expect(scenes.map(\.seconds) == [0, 41])
    }

    @Test("A local rebuild retains existing chapter descriptions and search terms")
    @MainActor func preserveChapters() {
        let open = VideoMoment(seconds: 0, title: "Open", detail: "Menu slides in", keywords: "drawer")
        let prior = AnalysisResult(imageContext: "Menu", imageSummary: "Open", patterns: [], moments: [open], provider: "cloud", model: "test")
        let scene = VideoMoment(seconds: 0, title: "Scene", detail: "", keywords: "")
        let later = VideoMoment(seconds: 9, title: "Checkout", detail: "", keywords: "card")
        let local = AnalysisResult(imageContext: "", imageSummary: "Scene", patterns: [], moments: [scene, later], provider: "local", model: "Vision")
        local.preserveVideoLabels(from: prior)
        #expect(local.moments == [open, later])
        #expect(local.imageSummary == "Open")
    }

    @Test("An on-device pass on another device never replaces a description", arguments: [true, false])
    @MainActor func reconcileDescriptions(localIsNewer: Bool) throws {
        let now = Date.now
        let described = AnalysisResult(imageContext: "Menu", imageSummary: "Open", patterns: [PatternTag(name: "Drawer", confidence: 0.9)],
                                       moments: [VideoMoment(seconds: 0, title: "Open", detail: "Menu slides in", keywords: "drawer")],
                                       analyzedAt: now, provider: "openai", model: "test")
        let scenes = AnalysisResult(imageContext: "", imageSummary: "Scene 1", patterns: [],
                                    moments: [VideoMoment(seconds: 9, title: "Scene 2", detail: "", keywords: "card")],
                                    analyzedAt: now.addingTimeInterval(10), provider: "local", model: "Vision")
        let (local, remote) = localIsNewer ? (scenes, described) : (described, scenes)
        let result = try #require(AnalysisResult.reconciled(SavedAnalysis(remote), analyzedAt: remote.analyzedAt, with: local))
        #expect(result.imageContext == "Menu")
        #expect(result.patterns.map(\.name) == ["Drawer"])
        #expect(result.moments?.map(\.seconds) == [0, 9])
        #expect(result.analyzedAt == scenes.analyzedAt)
        #expect(AnalysisResult.reconciled(SavedAnalysis(remote), analyzedAt: remote.analyzedAt, with: result) == nil)
    }

    @Test("A newer sidecar from a version without moments keeps the local ones")
    @MainActor func reconcileOlderVersion() throws {
        let moment = VideoMoment(seconds: 2, title: "Open", detail: "Slides", keywords: "")
        let local = AnalysisResult(imageContext: "Old", imageSummary: "Old", patterns: [], moments: [moment],
                                   analyzedAt: .distantPast, provider: "openai", model: "test")
        let remote = SavedAnalysis(context: "New", summary: "New", patterns: [], moments: nil)
        let result = try #require(AnalysisResult.reconciled(remote, analyzedAt: .now, with: local))
        #expect(result.imageContext == "New")
        #expect(result.moments == [moment])
    }

    @Test("A synced video without a description is described once")
    @MainActor func awaitsDescription() throws {
        let item = MediaItem(id: "clip", mediaType: .video, filename: "clip.mp4", width: 100, height: 100, duration: 9)
        let scenes = SavedAnalysis(context: "", summary: "Scene 1", patterns: [],
                                   moments: [VideoMoment(seconds: 0, title: "Scene 1", detail: "", keywords: "")])
        item.analysisResult = AnalysisResult.reconciled(scenes, analyzedAt: .now, with: nil)
        #expect(item.awaitsDescription)
        let attempt = AnalysisResult(imageContext: "", imageSummary: "Scene 1", patterns: [], moments: scenes.moments,
                                     analyzedAt: .now, provider: "local", model: "Vision")
        attempt.preserveVideoLabels(from: item.analysisResult)
        item.analysisResult = attempt
        #expect(!item.awaitsDescription)
        // The other device's own failed attempt must not start another one here.
        item.analysisResult = AnalysisResult.reconciled(scenes, analyzedAt: .distantFuture, with: attempt)
        #expect(!item.awaitsDescription)
        // Nor may a provider that answered without a description start over with every sync.
        let empty = AnalysisResult(imageContext: "", imageSummary: "", patterns: [], moments: scenes.moments,
                                   analyzedAt: .distantPast, provider: "openai", model: "test")
        item.analysisResult = AnalysisResult.reconciled(scenes, analyzedAt: .now, with: empty)
        #expect(!item.awaitsDescription)
    }

    @Test("Redo Analysis replaces earlier chapters, and only a description beats newer scenes")
    @MainActor func redoReplacesChapters() {
        let old = VideoMoment(seconds: 8, title: "Second map", detail: "Four identical maps", keywords: "")
        let prior = AnalysisResult(imageContext: "Four identical maps", imageSummary: "Maps", patterns: [], moments: [old],
                                   provider: "openai", model: "test")
        let map = VideoMoment(seconds: 0, title: "World map", detail: "A map turns", keywords: "")
        let redone = AnalysisResult(imageContext: "A map turns", imageSummary: "World map", patterns: [], moments: [map],
                                    provider: "openai", model: "test")
        redone.preserveVideoLabels(from: prior)
        #expect(redone.moments == [map])
        #expect(redone.imageContext == "A map turns")

        let scenes = AnalysisResult(imageContext: "", imageSummary: "Scene 1", patterns: [], moments: [], analyzedAt: .now,
                                    provider: "synced", model: "icloud-sync")
        #expect(redone.canReplace(scenes, readAt: nil, described: nil))
        #expect(!redone.canReplace(prior, readAt: .distantPast, described: "Another description"))
        #expect(redone.canReplace(prior, readAt: prior.analyzedAt, described: nil))
        // Only another device's scenes were added to the description that was there from the start.
        #expect(redone.canReplace(prior, readAt: .distantPast, described: prior.imageContext))
        #expect(!scenes.canReplace(scenes, readAt: .distantPast, described: ""))
    }

    @Test("A stand-in for the chosen provider keeps the better description")
    @MainActor func standInKeepsDescription() {
        let map = VideoMoment(seconds: 0, title: "World map", detail: "A map turns", keywords: "")
        let prior = AnalysisResult(imageContext: "A map turns", imageSummary: "World map", patterns: [], moments: [map],
                                   provider: "openai", model: "test")
        let onDevice = AnalysisResult(imageContext: "A picture", imageSummary: "Picture", patterns: [],
                                      moments: [VideoMoment(seconds: 0, title: "Picture", detail: "A picture", keywords: "")],
                                      provider: "apple_intelligence", model: "system")
        onDevice.preserveVideoLabels(from: prior, isStandIn: true)
        #expect(onDevice.imageContext == "A map turns")
        #expect(onDevice.moments == [map])
    }

    @Test("Named chapters stand alone, without numbered ones between them")
    func namedChapters() {
        let map = VideoMoment(seconds: 0, title: "World map", detail: "A map turns", keywords: "")
        let cut = VideoMoment(seconds: 9, title: "Scene 2", detail: "", keywords: "Europe")
        #expect(VideoMoment.chapters([map, cut], duration: 20).map(\.title) == ["World map"])
    }

    @Test("Key times start with the strongest changes and then spread over the video")
    func keyTimes() {
        let changes = (0...100).map { index in
            VideoSampler.Change(seconds: Double(index) / 5, strength: index == 50 ? 0.9 : index == 25 ? 0.5 : 0)
        }
        let sections = VideoSampler.sections(changes: changes, duration: 20)
        #expect(sections.map(\.start) == [0, 5, 10])
        let times = VideoSampler.keyTimes(sections, duration: 20)
        #expect((0..<5).contains(times[0]))
        #expect((10..<20).contains(times[1]))
        #expect((5..<10).contains(times[2]))
        #expect(Set(times).count == times.count)
        #expect(times.count > 3)

        let still = VideoSampler.keyTimes(VideoSampler.sections(changes: [], duration: 120), duration: 120)
        #expect(still.count >= 3)
        #expect(still.allSatisfy { (0..<120).contains($0) })
    }

    @Test("Key frames respect the limit and leave out repeated screens")
    func keyFrames() async throws {
        let asset = AVURLAsset(url: try Self.fixture("embedded-keyed"))
        let duration = try await asset.load(.duration).seconds
        let sections = VideoSampler.sections(changes: [], duration: duration)
        let frames = try await VideoSampler.keyFrames(asset: asset, sections: sections, duration: duration, limit: 4)
        #expect((1...4).contains(frames.count))
        #expect(frames.map(\.seconds) == frames.map(\.seconds).sorted())
        #expect(VideoSampler.base64JPEG(try #require(frames.first).image) != nil)
    }

    @Test("Chapters name the part they start in, and the rest keeps its text for search")
    func chapterMoments() {
        let changes = [0.0, 5, 10].map { VideoSampler.Change(seconds: $0, strength: $0 > 0 ? 0.9 : 0) }
            + [1.0, 4, 6, 9, 11, 14].map { VideoSampler.Change(seconds: $0, strength: 0) }
        let sections = VideoSampler.sections(changes: changes.sorted { $0.seconds < $1.seconds }, duration: 15)
        #expect(sections.map(\.start) == [0, 5, 10])
        let chapters = [VideoMoment(seconds: 0, title: "Browse", detail: "A grid", keywords: ""),
                        VideoMoment(seconds: 12, title: "Checkout", detail: "A form", keywords: ""),
                        VideoMoment(seconds: 14, title: "Receipt", detail: "A total", keywords: "")]
        let moments = VideoSampler.moments(sections: sections, lines: [["Shoes"], ["Filters"], ["Card"]], times: [3, 12, 14], chapters: chapters)
        #expect(moments.map(\.seconds) == [0, 5, 10, 14])
        #expect(moments.map(\.title) == ["Browse", "Scene 2", "Checkout", "Receipt"])
        #expect(moments.map(\.keywords) == ["Shoes", "Filters", "Card", ""])
        // A screen from before the chapter shows that the cut at 10 isn't where it starts.
        let late = VideoSampler.moments(sections: sections, lines: [[], [], []], times: [3, 11, 12], chapters: Array(chapters.prefix(2)))
        #expect(late.map(\.seconds) == [0, 5, 10, 12])
        #expect(late.last?.title == "Checkout")
    }

    @Test("The overview shows the whole description, and the first sample of older analyses")
    func overview() {
        let long = String(repeating: "A map turns slowly. ", count: 30).trimmingCharacters(in: .whitespaces)
        func overview(_ context: String) -> String? {
            AnalysisResult(imageContext: context, imageSummary: "Map", patterns: [], provider: "test", model: "test").videoOverview
        }
        #expect(overview(long) == long)
        #expect(overview("First sample.\n\nSecond sample.") == "First sample.")
        #expect(overview("Map") == nil)
    }

    @Test("Long recordings keep up to 48 parts for text search")
    func longRecording() {
        let changes = (0..<120).map { VideoSampler.Change(seconds: Double($0), strength: $0 % 2 == 0 ? 0.9 : 0) }
        #expect(VideoSampler.sections(changes: changes, duration: 120).count == 48)
    }

    @Test("Search finds individual intervals and forgets replaced moments")
    @MainActor func searchMoments() {
        let item = MediaItem(id: "movie", mediaType: .video, filename: "movie.mp4", width: 100, height: 100, duration: 9)
        let opening = VideoMoment(seconds: 0, title: "Welcome", detail: "Logo fades", keywords: "animation")
        let middle = VideoMoment(seconds: 3, title: "Drawer opens", detail: "Slides up", keywords: "swipe")
        let closing = VideoMoment(seconds: 6, title: "Drawer closes", detail: "Slides down", keywords: "swipe")
        let pastEnd = VideoMoment(seconds: 9, title: "Invalid", detail: "", keywords: "")
        item.analysisResult = AnalysisResult(imageContext: "Demo", imageSummary: "Tour", patterns: [],
                                             moments: [closing, opening, middle, middle, pastEnd], provider: "test", model: "test")
        let index = SearchIndexService()
        index.buildIndex(items: [item])
        #expect(index.search(query: "drawers swi").first?.itemId == item.id)
        #expect(item.matchingMoments("drawers swi") == [middle, closing])
        #expect(item.matchingMoments("slide down") == [closing])
        #expect(item.matchingMoments("logo swipe").isEmpty)
        #expect(item.matchingMoments("").isEmpty)
        #expect(item.videoMoments == [opening, middle, closing])
        item.analysisResult?.moments = [opening]
        index.buildIndex(items: [item])
        #expect(index.search(query: "swipe").isEmpty)
    }

    @Test("Static shots stay whole and abrupt cuts follow their actual times")
    func sceneCuts() {
        let still = VideoSampler.sections(changes: [], duration: 120)
        #expect(still.map(\.start) == [0])
        let changes = [0.0, 1.2, 1.4, 1.6, 8.0, 8.2, 8.4].map { time in
            VideoSampler.Change(seconds: time, strength: time == 1.4 || time == 8.2 ? 0.8 : 0)
        }
        let scenes = VideoSampler.sections(changes: changes, duration: 10)
        #expect(scenes.map(\.start) == [0, 1.4, 8.2])
        #expect(scenes.map(\.isCut) == [false, true, true])
        #expect(scenes[0].samples.last == 1.2)
        #expect(scenes[1].samples.last == 8.0)
        #expect(VideoMoment(seconds: 59.98, title: "Cut", detail: "", keywords: "").timestamp == "1:00")
    }

    @Test("A long swipe stays together, then a later interaction starts after a pause")
    func interactionBoundaries() {
        let changes = (0...60).map { index in
            let moving = (1...35).contains(index) || (46...48).contains(index)
            return VideoSampler.Change(seconds: Double(index) / 5, strength: moving ? 0.08 : 0)
        }
        let sections = VideoSampler.sections(changes: changes, duration: 30)
        #expect(sections.map(\.start) == [0, 9])
        #expect(sections[1].samples.contains { $0 > 9 && $0 < 9.7 })
        #expect(sections[0].samples.allSatisfy { $0 < 9 })
        #expect(sections[1].samples == sections[1].samples.sorted())
    }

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
