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
    }

    @Test("An attempt that never reached the provider can be used again")
    func releasedAttempt() {
        let limits = VideoAllowance(estimate: 2, video: 2, monthly: 2)
        let charge = VideoCharge(fingerprint: "a", mode: .balanced)
        var ledger = VideoCharge.Ledger()
        for _ in 0..<5 {
            let allowed = ledger.reserve(charge, month: "2026-01", allowance: limits)
            #expect(allowed)
            ledger.release(charge, month: "2026-01", allowance: limits)
        }
        let first = ledger.reserve(charge, month: "2026-01", allowance: limits)
        let second = ledger.reserve(charge, month: "2026-01", allowance: limits)
        #expect(first && !second)
    }

    @Test("Attempts survive relaunch and monthly rollover preserves the per-video limit")
    func videoAllowance() throws {
        let limits = VideoAllowance(estimate: 3, video: 9, monthly: 7)
        var ledger = VideoCharge.Ledger()
        let first = VideoCharge(fingerprint: "a", mode: .balanced)
        let second = VideoCharge(fingerprint: "b", mode: .balanced)
        #expect((ledger.reserve(first, month: "2026-01", allowance: limits)) == true)
        #expect((ledger.reserve(first, month: "2026-01", allowance: limits)) == true)
        ledger = try JSONDecoder().decode(VideoCharge.Ledger.self, from: JSONEncoder().encode(ledger))
        #expect((!ledger.reserve(second, month: "2026-01", allowance: limits)) == true)
        #expect((ledger.reserve(first, month: "2026-02", allowance: limits)) == true)
        #expect((!ledger.reserve(first, month: "2026-02", allowance: limits)) == true)
        #expect((ledger.reserve(second, month: "2026-02", allowance: limits)) == true)
        #expect((!ledger.reserve(VideoCharge(fingerprint: "c", mode: .local), month: "2026-03", allowance: limits)) == true)
    }

    @Test("Long recordings get more local scenes without expanding automatic cloud requests")
    func longRecording() {
        let changes = (0..<120).map { VideoSampler.Change(seconds: Double($0), strength: $0 % 2 == 0 ? 0.9 : 0) }
        let scenes = VideoSampler.sections(changes: changes, duration: 120)
        #expect(scenes.count == 48)
        #expect(scenes.filter { $0.priority < VideoMode.balanced.requestLimit }.count == 4)
        var ledger = VideoCharge.Ledger()
        let allowance = VideoAllowance(estimate: 1, video: 100, monthly: 100)
        for i in 0..<5 {
            let allowed = ledger.reserve(VideoCharge(fingerprint: "movie", mode: .balanced), month: "2026-01", allowance: allowance)
            #expect(allowed == (i < 4))
        }
        #expect((ledger.reserve(VideoCharge(fingerprint: "movie", mode: .detailed), month: "2026-01", allowance: allowance)) == true)
    }

    @Test("Completed labels are reusable only with matching media, timing and instructions")
    func checkpoint() throws {
        let url = try Self.fixture("embedded-keyed")
        let model = UUID().uuidString
        func cache(_ guidance: String) throws -> VideoCheckpoint {
            try VideoCheckpoint(url: url, provider: "test", model: model, guidance: guidance, context: nil)
        }
        let first = try cache("A")
        let section = VideoSampler.sections(changes: [], duration: 8)[0]
        try first.save(VideoLabel(title: "Open", detail: "", patterns: []), for: section)
        let reopened = try cache("A")
        let changed = try cache("B")
        #expect(reopened.read(section)?.title == "Open")
        #expect(changed.read(section) == nil)
        #expect(reopened.read(VideoSampler.sections(changes: [], duration: 9)[0]) == nil)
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

    @Test("Continued actions retain search terms, but cuts with the same label stay separate")
    func mergeContinuations() {
        var moments = [VideoMoment(seconds: 0, title: "Scroll", detail: "Products", keywords: "grid")]
        let next = VideoMoment(seconds: 2, title: "Scroll", detail: "Favorites", keywords: "hearts")
        VideoSampler.append(next, isCut: false, to: &moments)
        #expect(moments.map(\.seconds) == [0])
        #expect(moments[0].text.contains("Favorites"))
        #expect(moments[0].text.contains("grid"))
        VideoSampler.append(next, isCut: true, to: &moments)
        #expect(moments.map(\.seconds) == [0, 2])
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
