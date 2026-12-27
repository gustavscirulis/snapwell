import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import Testing
@testable import Snapwell

@Suite("Finding duplicates")
@MainActor
struct DuplicateTests {
    /// A picture with large shapes and fine detail, different for every seed.
    private func picture(_ seed: UInt64, width: Int = 480, height: Int = 360) -> GrayImage {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func random() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state % 10_000) / 10_000
        }
        var pixels = [Float](repeating: Float(80 + random() * 80), count: width * height)
        for index in 0..<90 {
            let size = index < 10 ? 0.4 : 0.08
            let x: Double = random() * Double(width), y: Double = random() * Double(height)
            let shapeWidth: Double = 6 + random() * size * Double(width)
            let shapeHeight: Double = 6 + random() * size * Double(height)
            let shape = CGRect(x: x, y: y, width: shapeWidth, height: shapeHeight)
            let value = Float(random() * 255)
            for y in Int(shape.minY)..<min(height, Int(shape.maxY)) {
                for x in Int(shape.minX)..<min(width, Int(shape.maxX)) { pixels[y * width + x] = value }
            }
        }
        return GrayImage(width: width, height: height, pixels: pixels)
    }

    private func crop(_ image: GrayImage, _ area: CGRect) -> GrayImage {
        let x = Int(area.minX * Double(image.width)), y = Int(area.minY * Double(image.height))
        let width = Int(area.width * Double(image.width)), height = Int(area.height * Double(image.height))
        var pixels: [Float] = []
        for row in 0..<height {
            let start = (y + row) * image.width + x
            pixels += image.pixels[start..<(start + width)]
        }
        return GrayImage(width: width, height: height, pixels: pixels)
    }

    @Test("Resized and recolored versions match whole")
    func resized() throws {
        for seed in 1...3 as ClosedRange<UInt64> {
            let original = picture(seed)
            let small = original.resized(width: 160, height: 120)
            #expect(DuplicateMatcher.match(original, small)?.part == .neither)
            let faded = GrayImage(width: 480, height: 360, pixels: original.pixels.map { $0 * 0.6 + 70 })
            #expect(DuplicateMatcher.match(faded, original)?.part == .neither)
        }
    }

    @Test("A cropped version matches, whichever comes first", arguments: [
        CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), CGRect(x: 0.35, y: 0.2, width: 0.6, height: 0.6),
        CGRect(x: 0, y: 0.25, width: 1, height: 0.5),
    ])
    func cropped(area: CGRect) throws {
        let original = picture(7)
        let part = crop(original, area)
        let match = try #require(DuplicateMatcher.match(original, part))
        #expect(match.part == .second)
        #expect(abs(match.area.minX - area.minX) < 0.02)
        #expect(abs(match.area.minY - area.minY) < 0.02)
        #expect(abs(match.area.width - area.width) < 0.03)
        #expect(abs(match.area.height - area.height) < 0.03)
        #expect(DuplicateMatcher.match(part, original)?.part == .first)
    }

    @Test("A border or a label on top still matches")
    func bordersAndLabels() throws {
        let dark = GrayImage(width: 480, height: 360, pixels: picture(9).pixels.map { $0 * 0.25 })
        var bordered = [Float](repeating: 255, count: 566 * 446)
        for y in 0..<360 { for x in 0..<480 { bordered[(y + 43) * 566 + x + 43] = dark.pixels[y * 480 + x] } }
        let match = try #require(DuplicateMatcher.match(GrayImage(width: 566, height: 446, pixels: bordered), dark))
        #expect(match.part == .second)
        #expect(abs(match.area.width - 480.0 / 566) < 0.03)

        let original = picture(8)
        var labelled = original.pixels
        for y in 270..<316 { for x in 48..<288 { labelled[y * 480 + x] = y % 14 < 5 && x > 60 ? 10 : 255 } }
        #expect(DuplicateMatcher.match(original, GrayImage(width: 480, height: 360, pixels: labelled))?.part == .neither)

        // A change this large makes it another picture.
        var half = original.pixels
        half.replaceSubrange(0..<(480 * 180), with: picture(12).pixels[0..<(480 * 180)])
        #expect(DuplicateMatcher.match(original, GrayImage(width: 480, height: 360, pixels: half))?.part != .neither)
    }

    @Test("Different pictures and plain areas don't match")
    func different() {
        #expect(DuplicateMatcher.match(picture(1), picture(2)) == nil)
        let plain = GrayImage(width: 100, height: 100, pixels: [Float](repeating: 250, count: 10_000))
        #expect(DuplicateMatcher.match(plain, plain) == nil)
        #expect(DuplicateMatcher.match(picture(1), plain) == nil)
    }

    @Test("Screens with the same layout but other content don't match")
    func sameLayout() {
        func screen(_ seed: UInt64) -> GrayImage {
            var pixels = [Float](repeating: 250, count: 300 * 600)
            func fill(_ rect: (x: Int, y: Int, width: Int, height: Int), _ value: Float) {
                for y in rect.y..<(rect.y + rect.height) {
                    for x in rect.x..<(rect.x + rect.width) { pixels[y * 300 + x] = value }
                }
            }
            fill((20, 520, 260, 40), 20)
            let content = picture(seed, width: 260, height: 400)
            for y in 0..<400 { for x in 0..<260 { pixels[(y + 60) * 300 + x + 20] = content.pixels[y * 260 + x] } }
            return GrayImage(width: 300, height: 600, pixels: pixels)
        }
        #expect(DuplicateMatcher.match(screen(4), screen(5)) == nil)
        #expect(DuplicateMatcher.match(screen(4), screen(4)) != nil)
    }

    // MARK: - Groups

    private let whole = DuplicateMatch(part: .neither, area: CGRect(x: 0, y: 0, width: 1, height: 1))

    private func groups(
        _ items: [DuplicateItem], _ matches: [DuplicatePair: DuplicateMatch], contents: [String: String] = [:],
        settled: Set<DuplicatePair> = []
    ) -> [DuplicateGroup] {
        DuplicateGroup.make(
            items: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }), matches: matches, contents: contents,
            settled: settled)
    }

    @Test("The largest version is suggested, and the others say how they differ")
    func suggestsLargest() throws {
        let part = DuplicateMatch(part: .first, area: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        let result = groups(
            [.init(id: "a", width: 100, height: 200), .init(id: "b", width: 200, height: 200),
             .init(id: "c", width: 50, height: 50), .init(id: "alone", width: 9, height: 9)],
            [DuplicatePair("a", "b"): part, DuplicatePair("c", "b"): whole])
        #expect(result.count == 1)
        let versions = try #require(result.first).versions
        #expect(versions.map(\.id) == ["b", "a", "c"])
        #expect(versions.map(\.difference) == [.suggested, .cropped, .smaller])
        #expect(result.first?.isExact == false)
    }

    @Test("Identical files are exact, and the oldest is suggested")
    func exactCopies() {
        let result = groups(
            [.init(id: "new", width: 10, height: 10, createdAt: .now), .init(id: "old", width: 10, height: 10)],
            [:], contents: ["new": "x", "old": "x"])
        #expect(result.first?.isExact == true)
        #expect(result.first?.versions.map(\.id) == ["old", "new"])
    }

    @Test("A decision isn't suggested again, but a new version is")
    func settledPairs() {
        let items = ["a", "b", "c"].map { DuplicateItem(id: $0, width: 10, height: 10) }
        let decision = DuplicateDecision(kept: ["a", "b"])
        let first = [DuplicatePair("a", "b"): whole]
        #expect(groups(items, first, settled: decision.settledPairs).isEmpty)
        #expect(groups(items, first, contents: ["a": "x", "b": "x"], settled: decision.settledPairs).isEmpty)
        let result = groups(items, first.merging([DuplicatePair("b", "c"): whole]) { $1 }, settled: decision.settledPairs)
        #expect(result.first?.versions.map(\.id) == ["b", "c"])
    }

    @Test("Hidden items, GIFs and videos of another length aren't mixed")
    func keepsApart() {
        let image = DuplicateItem(id: "a", width: 10, height: 10)
        let hidden = DuplicateItem(id: "b", width: 10, height: 10, hiddenSpaceIDs: ["private"])
        #expect(!image.canBeGrouped(with: hidden))
        #expect(hidden.canBeGrouped(with: .init(id: "c", width: 10, height: 10, hiddenSpaceIDs: ["private", "other"])))
        #expect(!hidden.canBeGrouped(with: .init(id: "c", width: 10, height: 10, hiddenSpaceIDs: ["other"])))
        #expect(!image.canBeGrouped(with: .init(id: "c", kind: .gif, width: 10, height: 10)))
        let video = DuplicateItem(id: "v", kind: .video, width: 10, height: 10, duration: 8)
        #expect(video.canBeGrouped(with: .init(id: "w", kind: .video, width: 5, height: 5, duration: 8.2)))
        #expect(!video.canBeGrouped(with: .init(id: "w", kind: .video, width: 5, height: 5, duration: 20)))
    }

    // MARK: - Files

    private func library() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SnapwellTests/\(UUID().uuidString)")
        for folder in ["images", "metadata", "thumbnails", ".trash/images"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        return root
    }

    private func save(_ image: GrayImage, to url: URL) throws {
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for (index, pixel) in image.pixels.enumerated() { bytes[index] = UInt8(max(0, min(255, pixel))) }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test("Finds copies and crops in a library, and remembers them")
    func finds() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = picture(3)
        let images = [
            "original": original, "crop": crop(original, CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)),
            "copy-1": picture(5), "copy-2": picture(5), "other": picture(6),
        ]
        var looks: [String: ImageLook] = [:]
        for (id, image) in images {
            try save(image, to: root.appendingPathComponent("images/\(id).png"))
            let thumbnail = root.appendingPathComponent("thumbnails/\(id).jpg")
            try save(image, to: thumbnail)
            let source = try #require(CGImageSourceCreateWithURL(thumbnail as CFURL, nil))
            looks[id] = ImageLook(
                print: [1, 0], image: try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)),
                thumbnailDate: try #require(ICloudFile.modificationDate(of: thumbnail)))
        }
        let items = images.map { DuplicateItem(id: $0, width: $1.width, height: $1.height) }
        let cache = root.appendingPathComponent("cache.plist")
        func update(_ finder: DuplicateFinder, thumbnails: String) async {
            await finder.update(
                items: items, looks: looks, thumbnails: root.appendingPathComponent(thumbnails),
                originals: root.appendingPathComponent("images"))
        }
        let expected: Set<Set<String>> = [["original", "crop"], ["copy-1", "copy-2"]]
        let finder = DuplicateFinder(fileURL: cache)
        await update(finder, thumbnails: "thumbnails")
        #expect(Set(finder.groups.map { Set($0.versions.map(\.id)) }) == expected)
        #expect(finder.groups.filter(\.isExact).count == 1)

        // Nothing is compared again, so it also works without the thumbnails.
        let next = DuplicateFinder(fileURL: cache)
        await update(next, thumbnails: "missing")
        #expect(Set(next.groups.map { Set($0.versions.map(\.id)) }) == expected)
    }

    @Test("Decisions are saved one by one, and wait for iCloud")
    func decisionFiles() throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let requests = DownloadRequests()
        let files = DuplicateDecisionFiles(root: root, isUsingiCloud: true, downloadRequester: requests)
        #expect(files.readAll() == [])
        let decision = DuplicateDecision(id: "one", decidedAt: Date(timeIntervalSince1970: 1_000), kept: ["a"], removed: ["b"])
        try DuplicateDecisionFiles(root: root, isUsingiCloud: false).write(decision)
        #expect(DuplicateDecisionFiles(root: root, isUsingiCloud: false).readAll() == [decision])

        try Data().write(to: root.appendingPathComponent("duplicates/.two.json.icloud"))
        _ = files.readAll()
        #expect(requests.names.contains("two.json"))

        try files.remove("two")
        try files.remove("one")
        #expect(files.readAll() == [])
        #expect(DuplicateDecisionFiles(root: root.appendingPathComponent("gone"), isUsingiCloud: false).readAll() == nil)
    }

    // MARK: - Removing

    private struct Library {
        let root: URL
        let context: ModelContext
        let items: [String: MediaItem]
        let group: DuplicateGroup

        func sidecar(_ id: String) throws -> [String: Any] {
            let data = try Data(contentsOf: root.appendingPathComponent("metadata/\(id).json"))
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        @MainActor
        func trash(_ item: MediaItem) throws {
            try FileManager.default.moveItem(
                at: root.appendingPathComponent("images/\(item.filename)"),
                to: root.appendingPathComponent(".trash/images/\(item.filename)"))
        }

        @MainActor
        func remove(keeping kept: Set<String>) throws -> DuplicateRemoval.Outcome {
            try DuplicateRemoval.remove(
                from: group, keeping: kept, items: items, context: context, rootURL: root, isUsingiCloud: false,
                trash: trash)
        }
    }

    /// `large` is in Rooms. `small` is in Rooms and Hallway and has a link.
    private func duplicates() throws -> Library {
        let root = try library()
        let schema = Schema([MediaItem.self, Space.self, AnalysisResult.self])
        let context = ModelContext(try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let rooms = Space(name: "Rooms", order: 0), hallway = Space(name: "Hallway", order: 1)
        context.insert(rooms)
        context.insert(hallway)
        var items: [String: MediaItem] = [:]
        for (id, side, spaces) in [("large", 200, [rooms]), ("small", 100, [rooms, hallway])] {
            let item = MediaItem(id: id, mediaType: .image, filename: "\(id).png", width: side, height: side)
            context.insert(item)
            item.setMembership(spaces)
            items[id] = item
            try Data("image".utf8).write(to: root.appendingPathComponent("images/\(id).png"))
        }
        items["small"]?.sourceURL = "https://example.com/picture"
        try context.save()
        for id in ["large", "small"] {
            // An unknown field from another version must stay.
            let json: [String: Any] = [
                "id": id, "type": "image", "width": 1, "height": 1, "createdAt": "2026-01-01T00:00:00Z", "future": "kept",
                "spaceIds": items[id]!.orderedSpaceIDs,
            ]
            try JSONSerialization.data(withJSONObject: json)
                .write(to: root.appendingPathComponent("metadata/\(id).json"))
        }
        let group = try #require(groups(
            items.values.map(DuplicateItem.init), [DuplicatePair("large", "small"): whole]).first)
        return Library(root: root, context: context, items: items, group: group)
    }

    @Test("The kept version takes over Spaces and the link, and Undo takes them back")
    func takesOver() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let large = try #require(library.items["large"])
        let hallway = try #require(library.items["small"]?.orderedSpaces.last?.id)

        let outcome = try library.remove(keeping: ["large"])
        #expect(outcome.addedSpaceIDs == [hallway])
        #expect(outcome.addedLink)
        #expect(outcome.removedIDs == ["small"])
        #expect(large.orderedSpaces.map(\.name) == ["Rooms", "Hallway"])
        #expect(try library.context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
        var json = try library.sidecar("large")
        #expect((json["spaceIds"] as? [String])?.contains(hallway) == true)
        #expect(json["sourceURL"] as? String == "https://example.com/picture")
        #expect(json["future"] as? String == "kept")
        #expect(FileManager.default.fileExists(atPath: library.root.appendingPathComponent(".trash/images/small.png").path))

        DuplicateRemoval.undoTakeover(
            outcome, receiver: large, context: library.context, rootURL: library.root, isUsingiCloud: false)
        #expect(large.orderedSpaces.map(\.name) == ["Rooms"])
        #expect(large.sourceURL == nil)
        json = try library.sidecar("large")
        #expect((json["spaceIds"] as? [String])?.contains(hallway) == false)
        #expect(json["sourceURL"] == nil)
    }

    @Test("Nothing is removed without a kept version whose original exists")
    func neverRemovesTheLast() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        #expect(throws: DuplicateRemoval.Failure.nothingKept) { try library.remove(keeping: []) }
        try FileManager.default.removeItem(at: library.root.appendingPathComponent("images/large.png"))
        #expect(throws: DuplicateRemoval.Failure.keptVersionMissing) { try library.remove(keeping: ["large"]) }
        #expect(try library.context.fetchCount(FetchDescriptor<MediaItem>()) == 2)
        #expect(FileManager.default.fileExists(atPath: library.root.appendingPathComponent("images/small.png").path))
    }

    @Test("A version that can't be moved stays in the library")
    func failedMove() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let outcome = try DuplicateRemoval.remove(
            from: library.group, keeping: ["large"], items: library.items, context: library.context, rootURL: library.root,
            isUsingiCloud: false, trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        #expect(outcome.removedIDs.isEmpty)
        #expect(outcome.failedIDs == ["small"])
        #expect(try library.context.fetchCount(FetchDescriptor<MediaItem>()) == 2)
    }
}

private final class DownloadRequests: DownloadRequesting, @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    var names: [String] { lock.withLock { urls.map(\.lastPathComponent) } }
    func requestDownload(for url: URL) { lock.withLock { urls.append(url) } }
}
