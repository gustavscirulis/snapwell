import Testing
import CoreGraphics
import Foundation
import ImageIO
import SwiftData
@testable import Snapwell

@Suite("SearchIndexService", .tags(.search))
@MainActor
struct SearchIndexServiceTests {

    // MARK: - Tokenization

    @Test("Tokenize lowercases and splits on non-alphanumeric")
    func tokenizeBasic() {
        let tokens = SearchIndexService.tokenize("Hello World!")
        #expect(tokens == ["hello", "world"])
    }

    @Test("Tokenize filters tokens shorter than 2 characters")
    func tokenizeFiltersShort() {
        let tokens = SearchIndexService.tokenize("I am a big cat")
        #expect(tokens == ["am", "big", "cat"])
    }

    @Test("Tokenize empty string returns empty")
    func tokenizeEmpty() {
        #expect(SearchIndexService.tokenize("").isEmpty)
    }

    @Test("Tokenize handles punctuation and special characters")
    func tokenizePunctuation() {
        let tokens = SearchIndexService.tokenize("UI/UX design — best-practices 2024!")
        #expect(tokens.contains("ui"))
        #expect(tokens.contains("ux"))
        #expect(tokens.contains("design"))
        #expect(tokens.contains("best"))
        #expect(tokens.contains("practices"))
        #expect(tokens.contains("2024"))
    }

    // MARK: - Search with SwiftData

    @Test("Background embeddings do not resurrect deleted items")
    func backgroundEmbeddingsRespectDeletion() async throws {
        let container = try TestContainer.create()
        let item = makeItem(id: "deleted", summary: "Forest", context: "Forest trees", patterns: [], container: container)
        let service = SearchIndexService()
        service.buildIndex(items: [item])

        let build = service.buildEmbeddingsInBackground(items: [item])
        service.removeFromIndex(itemId: item.id)
        await build?.value

        #expect(service.search(query: "forest").isEmpty)
    }

    @Test("Background embeddings preserve incremental analysis updates",
          arguments: ["Ocean waves sea beach", "zzzzzzzz qqqqqqqq"])
    func backgroundEmbeddingsRespectAnalysisUpdates(updatedText: String) async throws {
        let container = try TestContainer.create()
        let item = makeItem(id: "updated", summary: "Forest", context: "Forest trees woodland", patterns: [], container: container)
        let service = SearchIndexService()
        service.buildIndex(items: [item])
        let build = service.buildEmbeddingsInBackground(items: [item])

        item.analysisResult?.imageSummary = updatedText
        item.analysisResult?.imageContext = updatedText
        service.addToIndex(item: item)
        let reference = SearchIndexService()
        reference.buildIndex(items: [item])
        let referenceBuild = reference.buildEmbeddingsInBackground(items: [item])
        await build?.value
        await referenceBuild?.value

        for query in ["forest", "woodland", "seaside", "waves"] {
            #expect(service.search(query: query).map(\.itemId) == reference.search(query: query).map(\.itemId))
        }
    }

    @Test("Replacing an indexed item yields the same scores as a rebuild")
    func replacementMatchesRebuild() throws {
        let container = try TestContainer.create()
        let edited = makeItem(id: "edited", summary: "Garden", context: "Garden path", patterns: [], container: container)
        let retained = makeItem(id: "retained", summary: "Garden", context: "Garden pond", patterns: [], container: container)
        let index = SearchIndexService()
        index.buildIndex(items: [edited, retained])
        let generation = index.generation

        edited.analysisResult?.imageSummary = "Greenhouse"
        edited.analysisResult?.imageContext = "Greenhouse plants"
        index.addToIndex(item: edited)

        let rebuilt = SearchIndexService()
        rebuilt.buildIndex(items: [edited, retained])
        #expect(index.generation == generation + 1)
        for query in ["garden", "gar", "greenhouse plants", "path", "pond"] {
            #expect(index.scores(for: query) == rebuilt.scores(for: query))
        }
    }

    private func makeItem(id: String, summary: String, context: String, patterns: [String], container: ModelContainer) -> MediaItem {
        let item = MediaItem(id: id, mediaType: .image, filename: "\(id).png", width: 100, height: 100)
        let analysis = AnalysisResult(
            imageContext: context,
            imageSummary: summary,
            patterns: patterns.map { PatternTag(name: $0, confidence: 0.9) },
            provider: "test",
            model: "test"
        )
        let context = container.mainContext
        context.insert(item)
        context.insert(analysis)
        item.analysisResult = analysis
        return item
    }

    @Test("Plurals and singulars find each other")
    func searchPlurals() throws {
        let container = try TestContainer.create()
        let one = makeItem(id: "one", summary: "Category", context: "Box", patterns: ["Button"], container: container)
        let many = makeItem(id: "many", summary: "Categories", context: "Boxes", patterns: ["Buttons"], container: container)
        let service = SearchIndexService()
        service.buildIndex(items: [one, many])

        for query in ["button", "buttons", "category", "categories", "box", "boxes"] {
            #expect(Set(service.search(query: query).map(\.itemId)) == ["one", "many"], "\(query)")
        }
        #expect(["glass", "status", "analysis", "news"].allSatisfy { SearchIndexService.singular($0) == $0 })
    }

    @Test("Words used together rank above the same words apart")
    func searchRanksPhrases() throws {
        let container = try TestContainer.create()
        let dark = makeItem(id: "dark", summary: "Analytics", context: "A dark dashboard with charts", patterns: ["Chart"], container: container)
        let light = makeItem(id: "light", summary: "Light dashboard", context: "Dashboard dashboard with a dark icon", patterns: ["Dashboard"], container: container)
        let service = SearchIndexService()
        service.buildIndex(items: [dark, light])

        #expect(service.search(query: "dark dashboard").map(\.itemId) == ["dark", "light"])
    }

    @Test("Building again only processes changed items")
    func rebuildIsIncremental() async throws {
        let container = try TestContainer.create()
        let kept = makeItem(id: "kept", summary: "Garden", context: "Garden path", patterns: [], container: container)
        let removed = makeItem(id: "removed", summary: "Garden", context: "Garden pond", patterns: [], container: container)
        let index = SearchIndexService()
        index.buildIndex(items: [kept, removed])
        await index.buildEmbeddingsInBackground(items: [kept, removed])?.value

        let generation = index.generation
        index.buildIndex(items: [kept, removed])
        #expect(index.generation == generation)
        #expect(index.buildEmbeddingsInBackground(items: [kept, removed]) == nil)

        kept.analysisResult?.imageSummary = "Greenhouse"
        index.buildIndex(items: [kept])
        let rebuilt = SearchIndexService()
        rebuilt.buildIndex(items: [kept])
        for query in ["garden", "greenhouse", "path"] {
            #expect(index.search(query: query).map(\.itemId) == ["kept"], "\(query)")
            #expect(rebuilt.search(query: query).map(\.itemId) == ["kept"], "\(query)")
        }
        #expect(!index.scores(for: "pond").keys.contains("removed"))
    }

    @Test("Empty query returns no results")
    func searchEmpty() throws {
        let service = SearchIndexService()
        let results = service.search(query: "")
        #expect(results.isEmpty)
    }

    @Test("Search finds item by pattern name")
    func searchByPattern() throws {
        let container = try TestContainer.create()
        let item = makeItem(id: "1", summary: "Login", context: "A login form", patterns: ["Text Field", "Submit Button"], container: container)

        let service = SearchIndexService()
        service.buildIndex(items: [item])

        let results = service.search(query: "button")
        #expect(results.count == 1)
        #expect(results[0].itemId == "1")
    }

    @Test("Search finds item by summary")
    func searchBySummary() throws {
        let container = try TestContainer.create()
        let item = makeItem(id: "1", summary: "Dashboard", context: "Analytics dashboard", patterns: ["Chart"], container: container)

        let service = SearchIndexService()
        service.buildIndex(items: [item])

        let results = service.search(query: "dashboard")
        #expect(results.count == 1)
    }

    @Test("Multi-term search uses AND logic")
    func searchANDLogic() throws {
        let container = try TestContainer.create()
        let item1 = makeItem(id: "1", summary: "Login", context: "Login form", patterns: ["Button"], container: container)
        let item2 = makeItem(id: "2", summary: "Dashboard", context: "Chart view", patterns: ["Button"], container: container)

        let service = SearchIndexService()
        service.buildIndex(items: [item1, item2])

        // "login button" should only match item1 (has both terms)
        let results = service.search(query: "login button")
        #expect(results.count == 1)
        #expect(results[0].itemId == "1")
    }

    @Test("Prefix matching finds partial terms")
    func searchPrefixMatch() throws {
        let container = try TestContainer.create()
        let item = makeItem(id: "1", summary: "Navigation", context: "Nav bar", patterns: ["Hamburger Menu"], container: container)

        let service = SearchIndexService()
        service.buildIndex(items: [item])

        let results = service.search(query: "nav")
        #expect(!results.isEmpty)
    }

    @Test("Remove from index makes item unsearchable")
    func removeFromIndex() throws {
        let container = try TestContainer.create()
        let item = makeItem(id: "1", summary: "Login", context: "Form", patterns: ["Button"], container: container)

        let service = SearchIndexService()
        service.buildIndex(items: [item])
        #expect(!service.search(query: "login").isEmpty)

        service.removeFromIndex(itemId: "1")
        #expect(service.search(query: "login").isEmpty)
    }

    @Test("Add to index makes new item searchable")
    func addToIndex() throws {
        let container = try TestContainer.create()
        let item1 = makeItem(id: "1", summary: "Login", context: "Form", patterns: ["Button"], container: container)
        let item2 = makeItem(id: "2", summary: "Settings", context: "Config", patterns: ["Toggle"], container: container)

        let service = SearchIndexService()
        service.buildIndex(items: [item1])
        #expect(service.search(query: "toggle").isEmpty)

        let previousGeneration = service.generation
        service.addToIndex(item: item2)
        #expect(service.generation > previousGeneration)
        #expect(!service.search(query: "toggle").isEmpty)
    }

    @Test("Items without analysis are not indexed")
    func noAnalysisSkipped() throws {
        let container = try TestContainer.create()
        let item = MediaItem(id: "1", mediaType: .image, filename: "test.png", width: 100, height: 100)
        container.mainContext.insert(item)

        let service = SearchIndexService()
        service.buildIndex(items: [item])

        let results = service.search(query: "test")
        #expect(results.isEmpty)
    }

    @Test("Pattern tokens have higher weight than context tokens")
    func fieldWeighting() throws {
        let container = try TestContainer.create()
        // item1: "button" in patterns (weight 3.0)
        let item1 = makeItem(id: "1", summary: "Form", context: "A form", patterns: ["Button"], container: container)
        // item2: "button" in context (weight 1.0)
        let item2 = makeItem(id: "2", summary: "Page", context: "Has a button", patterns: ["Image"], container: container)

        let service = SearchIndexService()
        service.buildIndex(items: [item1, item2])

        let results = service.search(query: "button")
        #expect(results.count == 2)
        #expect(results[0].itemId == "1") // Pattern match should rank higher
    }

    @Test("Similar items share distinctive traits, closest first")
    func similarItems() async throws {
        let container = try TestContainer.create()
        func add(_ id: String, _ summary: String, _ patterns: [String]) -> MediaItem {
            makeItem(id: id, summary: summary, context: "Shown on a page", patterns: patterns, container: container)
        }
        let house = add("house", "Modern Architecture", ["Glass Facade", "Wood Ceiling", "Dark Mode"])
        let twin = add("twin", "Modern Architecture", ["Glass Facades", "Wood Ceilings"])
        let courtyard = add("courtyard", "Courtyard", ["Glass Facade", "Wood Ceiling"])
        let others = ["Login Form", "Volume Slider", "Data Table", "Chat Bubble", "Line Chart"].enumerated().map {
            add("other-\($0.offset)", $0.element, ["Dark Mode", "Panel \($0.offset)0", "\($0.element) Control"])
        }
        let service = SearchIndexService()
        service.buildIndex(items: [house, twin, courtyard] + others)

        #expect(await service.traits.closest(to: "house") == ["twin", "courtyard"])
        #expect(await service.traits.closest(to: "missing").isEmpty)

        service.removeFromIndex(itemId: "twin")
        #expect(await service.traits.closest(to: "house").first == "courtyard")

        courtyard.analysisResult?.imageSummary = "Spreadsheet"
        courtyard.analysisResult?.patterns = [PatternTag(name: "Formula Bar", confidence: 0.9)]
        service.addToIndex(item: courtyard)
        #expect(await !service.traits.closest(to: "house").contains("courtyard"))
    }

    @Test("Finishing details alone don't make items similar")
    func similarItemsIgnoreIncidentalDetails() async throws {
        let container = try TestContainer.create()
        let details = ["Mouse Cursor", "Hover State", "Rounded Corners", "Drop Shadow"]
        let items = ["Volume Slider", "Calendar Grid", "Photo Gallery"].map {
            makeItem(id: $0, summary: $0, context: "", patterns: details, container: container)
        }
        let service = SearchIndexService()
        service.buildIndex(items: items)

        #expect(await service.traits.closest(to: "Volume Slider").isEmpty)
    }

    @Test("Similar items stay out of hidden Spaces unless the open item is in one of them")
    func similarItemsRespectHiddenSpaces() async throws {
        let container = try TestContainer.create()
        let items = ["open", "visible", "hidden"].map {
            makeItem(id: $0, summary: "Wooden Shelf", context: "", patterns: ["Slatted Wood"], container: container)
        }
        let space = Space(name: "Private", order: 0)
        space.hideFromAllMedia = true
        container.mainContext.insert(space)
        items[2].spaces = [space]
        try container.mainContext.save()
        let service = SearchIndexService()
        service.buildIndex(items: items)

        func similar(to item: MediaItem) async -> [String] {
            await SimilarItems.find(
                for: item, index: service, looks: ImageLooks(fileURL: nil), context: container.mainContext
            ).map(\.id).sorted()
        }
        #expect(await similar(to: items[0]) == ["visible"])
        items[0].spaces = [space]
        #expect(await similar(to: items[0]) == ["hidden", "visible"])
    }

    /// 60 pages about the same thing, so that only their looks tell them apart.
    private func landingPages(container: ModelContainer) -> SearchIndexService {
        let service = SearchIndexService()
        service.buildIndex(items: (0..<60).map {
            makeItem(id: "page-\($0)", summary: "Landing Page", context: "", patterns: ["Topic \($0)", "Name \($0 / 6)"],
                     container: container)
        })
        return service
    }

    private func look(_ color: CGColor, print: [Float]) throws -> ImageLook {
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(context.makeImage())
        return try #require(ImageLook(print: print, image: image, thumbnailDate: .distantPast))
    }

    @Test("Items about the same subject are related when they also look alike")
    func similarItemsMatchLooks() async throws {
        let service = landingPages(container: try TestContainer.create())
        let dark = CGColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1)
        let light = CGColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1)
        var looks: [String: ImageLook] = [:]
        for index in 0..<60 {
            // Pages 0 to 2 share a style. Page 2 is light, and so are most others.
            var print = [Float](repeating: 0.1, count: 60)
            print[index < 3 ? 0 : index] = 1
            looks["page-\(index)"] = try look(index < 2 ? dark : light, print: print)
        }

        #expect(await service.traits.closest(to: "page-0", looks: looks) == ["page-1"])

        // Too few measured items: the description decides, but clashing looks still stay apart.
        let some = looks.filter { ["page-0", "page-1", "page-2"].contains($0.key) }
        let related = await service.traits.closest(to: "page-0", looks: some)
        #expect(related.contains("page-1"))
        #expect(!related.contains("page-2"))
    }

    @Test("Looks are measured once, saved, and forgotten with their item")
    func imageLooksAreSaved() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        var thumbnails: [String: URL] = [:]
        for id in ["a", "b"] {
            let url = folder.appendingPathComponent("\(id).png")
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            thumbnails[id] = url
        }
        thumbnails["missing"] = folder.appendingPathComponent("missing.png")
        let saved = folder.appendingPathComponent("looks.plist")

        let first = ImageLooks(fileURL: saved) { _ in [3, 4] }
        await first.update(thumbnails: thumbnails)
        #expect(Set(first.byItem.keys) == ["a", "b"])
        #expect(first.byItem["a"]?.print == [0.6, 0.8])

        // Nothing is measured again, so a failing measurement changes nothing.
        let second = ImageLooks(fileURL: saved) { _ in throw CocoaError(.featureUnsupported) }
        await second.update(thumbnails: thumbnails)
        #expect(second.byItem == first.byItem)
        #expect(second.revision == 0)

        thumbnails["b"] = nil
        await second.update(thumbnails: thumbnails)
        #expect(Set(second.byItem.keys) == ["a"])
    }
}
