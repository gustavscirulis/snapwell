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

    @Test("Hidden items, GIFs and videos of another length don't stand for each other")
    func keepsApart() {
        let image = DuplicateItem(id: "a")
        let hidden = DuplicateItem(id: "b", hiddenSpaceIDs: ["private"])
        #expect(!image.canReplace(hidden))
        #expect(!hidden.canReplace(image))
        #expect(hidden.canReplace(.init(id: "c", hiddenSpaceIDs: ["private", "other"])))
        #expect(!hidden.canReplace(.init(id: "c", hiddenSpaceIDs: ["other"])))
        #expect(!image.canReplace(.init(id: "c", kind: .gif)))
        let video = DuplicateItem(id: "v", kind: .video, duration: 8)
        #expect(video.canReplace(.init(id: "w", kind: .video, duration: 8.2)))
        #expect(!video.canReplace(.init(id: "w", kind: .video, duration: 20)))
    }

    // MARK: - Files

    private func folder() throws -> URL {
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

    private struct Library {
        let root: URL
        let context: ModelContext

        var folders: DuplicateCheck.Folders {
            .init(originals: root.appendingPathComponent("images"), thumbnails: root.appendingPathComponent("thumbnails"))
        }

        func sidecar(_ id: String) throws -> [String: Any] {
            let data = try Data(contentsOf: root.appendingPathComponent("metadata/\(id).json"))
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        @MainActor
        func item(_ id: String) throws -> MediaItem {
            try #require(try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })).first)
        }
    }

    private func makeLibrary(_ images: [(String, GrayImage)] = []) throws -> Library {
        let schema = Schema([MediaItem.self, Space.self, AnalysisResult.self])
        let context = ModelContext(try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let root = try folder()
        for (id, image) in images {
            try save(image, to: root.appendingPathComponent("images/\(id).png"))
            try save(image, to: root.appendingPathComponent("thumbnails/\(id).jpg"))
            context.insert(MediaItem(
                id: id, mediaType: .image, filename: "\(id).png", width: image.width, height: image.height))
        }
        try context.save()
        return Library(root: root, context: context)
    }

    @Test("Added copies and crops are found, and other pictures aren't")
    func findsAdded() async throws {
        let original = picture(3)
        let library = try makeLibrary([
            ("original", original), ("other", picture(5)), ("new-copy", original),
            ("new-crop", crop(original, CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))),
            ("new-other", picture(6)), ("new-other-copy", picture(6)),
        ])
        defer { try? FileManager.default.removeItem(at: library.root) }
        let check = DuplicateCheck(looks: ImageLooks(fileURL: nil, makePrint: { _ in [1, 0] }))
        let added = ["new-copy", "new-crop", "new-other", "new-other-copy"]
        check.check(added, in: library.context, folders: library.folders)
        await check.finish()

        let found = Dictionary(uniqueKeysWithValues: check.matches.map { ($0.newID, $0) })
        #expect(found["new-copy"] == .init(newID: "new-copy", existingID: "original", isExact: true))
        #expect(found["new-crop"] == .init(newID: "new-crop", existingID: "original", isExact: false))
        // Two copies that were added together, of which the first is new to the library.
        #expect(found["new-other"] == nil)
        #expect(found["new-other-copy"] == .init(newID: "new-other-copy", existingID: "new-other", isExact: true))

        check.dismiss()
        check.check(["other"], in: library.context, folders: library.folders)
        await check.finish()
        #expect(check.matches.isEmpty)
    }

    @Test("Exact copies are found when the look can't be measured")
    func findsWithoutVision() async throws {
        let library = try makeLibrary([("original", picture(3)), ("new", picture(3))])
        defer { try? FileManager.default.removeItem(at: library.root) }
        let check = DuplicateCheck(looks: ImageLooks(fileURL: nil, makePrint: { _ in throw CocoaError(.featureUnsupported) }))
        check.check(["new"], in: library.context, folders: library.folders)
        await check.finish()
        #expect(check.matches == [.init(newID: "new", existingID: "original", isExact: true)])
    }

    @Test("The notice says how many, and only calls identical files the same")
    func noticeTitles() {
        let exact = DuplicateCheck.Match(newID: "a", existingID: "b", isExact: true)
        let similar = DuplicateCheck.Match(newID: "c", existingID: "d", isExact: false)
        #expect(DuplicateNotice.title(for: [exact]) == "Already in your library")
        #expect(DuplicateNotice.title(for: [similar]) == "Similar to one in your library")
        #expect(DuplicateNotice.title(for: [exact, exact]) == "2 already in your library")
    }

    @Test("Similar pictures are told one at a time, after identical files")
    func tellsInTurn() async throws {
        let first = picture(3), second = picture(5)
        let part = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        let library = try makeLibrary([
            ("first", first), ("second", second), ("crop-1", crop(first, part)), ("crop-2", crop(second, part)),
            ("copy", first),
        ])
        defer { try? FileManager.default.removeItem(at: library.root) }
        let check = DuplicateCheck(looks: ImageLooks(fileURL: nil, makePrint: { _ in [1, 0] }))
        check.check(["crop-1", "crop-2", "copy"], in: library.context, folders: library.folders)
        await check.finish()
        let all: Set = ["first", "second", "crop-1", "crop-2", "copy"]
        #expect(check.current(in: all).map(\.newID) == ["copy"])
        // One that was deleted by hand doesn't hold up the next.
        #expect(check.current(in: all.subtracting(["copy"])).map(\.newID) == ["crop-1"])
        #expect(check.current(in: all.subtracting(["copy", "first"])).map(\.newID) == ["crop-2"])
        check.dismiss(check.current(in: all))
        #expect(check.current(in: all).map(\.newID) == ["crop-1"])
        check.dismiss(check.current(in: all))
        #expect(check.current(in: all).map(\.newID) == ["crop-2"])
    }

    @Test("One that was kept counts as part of the library the next time")
    func matchesKept() async throws {
        let original = picture(3)
        let part = crop(original, CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        let library = try makeLibrary([("original", original), ("kept", part)])
        defer { try? FileManager.default.removeItem(at: library.root) }
        let check = DuplicateCheck(looks: ImageLooks(fileURL: nil, makePrint: { _ in [1, 0] }))
        check.check(["kept"], in: library.context, folders: library.folders)
        await check.finish()
        #expect(check.matches.map(\.existingID) == ["original"])
        check.dismiss()

        try save(part, to: library.root.appendingPathComponent("images/again.png"))
        try save(part, to: library.root.appendingPathComponent("thumbnails/again.jpg"))
        library.context.insert(MediaItem(
            id: "again", mediaType: .image, filename: "again.png", width: part.width, height: part.height))
        try library.context.save()
        check.check(["again"], in: library.context, folders: library.folders)
        await check.finish()
        #expect(check.matches == [.init(newID: "again", existingID: "kept", isExact: true)])
    }

    @Test("A dismissed copy isn't told again when its picture is compared")
    func tellsOnce() async throws {
        let library = try makeLibrary([("original", picture(3)), ("new", picture(3))])
        defer { try? FileManager.default.removeItem(at: library.root) }
        let (measuring, started) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let check = DuplicateCheck(looks: ImageLooks(fileURL: nil, makePrint: { _ in
            started.yield()
            release.wait()
            return [1, 0]
        }))
        check.check(["new"], in: library.context, folders: library.folders)
        for await _ in measuring { break }
        #expect(check.matches.map(\.newID) == ["new"])
        check.dismiss()
        release.signal()
        release.signal()
        await check.finish()
        #expect(check.matches.isEmpty)
    }

    @Test("When a new one matches another new one, the one the library had stays for both")
    func keptForChains() {
        let matches: [DuplicateCheck.Match] = [
            .init(newID: "b", existingID: "a", isExact: true), .init(newID: "a", existingID: "old", isExact: false),
        ]
        #expect(DuplicateCheck.kept(for: matches) == ["a": "old", "b": "old"])
    }

    // MARK: - Removing

    /// `old` is in Rooms. `new` is in Rooms and Hallway and has a link.
    private func duplicates() throws -> Library {
        let library = try makeLibrary([("old", picture(1)), ("new", picture(1))])
        let rooms = Space(name: "Rooms", order: 0), hallway = Space(name: "Hallway", order: 1)
        library.context.insert(rooms)
        library.context.insert(hallway)
        try library.item("old").setMembership([rooms])
        try library.item("new").setMembership([rooms, hallway])
        try library.item("new").sourceURL = "https://example.com/picture"
        try library.context.save()
        for id in ["old", "new"] {
            // An unknown field from another version must stay.
            let json: [String: Any] = [
                "id": id, "type": "image", "width": 1, "height": 1, "createdAt": "2026-01-01T00:00:00Z", "future": "kept",
                "spaceIds": try library.item(id).orderedSpaceIDs,
            ]
            try JSONSerialization.data(withJSONObject: json)
                .write(to: library.root.appendingPathComponent("metadata/\(id).json"))
        }
        return library
    }

    private func comments(in library: Library) -> ImageCommentStore {
        let files = ImageCommentFiles(root: library.root, isUsingiCloud: false)
        return ImageCommentStore(library: { files })
    }

    private func takeOver(in library: Library, comments: ImageCommentStore? = nil) throws -> DuplicateRemoval.Takeover {
        try DuplicateRemoval.takeOver(
            from: library.item("new"), by: library.item("old"), comments: comments ?? self.comments(in: library),
            context: library.context, rootURL: library.root, isUsingiCloud: false)
    }

    @Test("The old one takes over Spaces and the link, and Undo takes them back")
    func takesOver() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let old = try library.item("old")
        let hallway = try #require(library.item("new").orderedSpaces.last?.id)

        let takeover = try takeOver(in: library)
        #expect(takeover == .init(existingID: "old", addedSpaceIDs: [hallway], addedLink: "https://example.com/picture"))
        #expect(old.orderedSpaces.map(\.name) == ["Rooms", "Hallway"])
        #expect(try library.item("new").orderedSpaces.map(\.name) == ["Rooms", "Hallway"])
        var json = try library.sidecar("old")
        #expect((json["spaceIds"] as? [String])?.contains(hallway) == true)
        #expect(json["sourceURL"] as? String == "https://example.com/picture")
        #expect(json["future"] as? String == "kept")

        try DuplicateRemoval.undo(
            takeover, on: old, comments: comments(in: library), context: library.context, rootURL: library.root, isUsingiCloud: false)
        #expect(old.orderedSpaces.map(\.name) == ["Rooms"])
        #expect(old.sourceURL == nil)
        json = try library.sidecar("old")
        #expect((json["spaceIds"] as? [String])?.contains(hallway) == false)
        #expect(json["sourceURL"] == nil)
        #expect(json["removedSourceURL"] as? String == "https://example.com/picture")

        _ = try takeOver(in: library)
        json = try library.sidecar("old")
        #expect(json["sourceURL"] as? String == "https://example.com/picture")
        #expect(json["removedSourceURL"] == nil)
    }

    @Test("A link that another device saved in the meantime stays")
    func keepsNewerLink() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        var json = try library.sidecar("old")
        json["sourceURL"] = "https://example.com/newer"
        try JSONSerialization.data(withJSONObject: json).write(to: library.root.appendingPathComponent("metadata/old.json"))

        let takeover = try takeOver(in: library)
        #expect(try library.sidecar("old")["sourceURL"] as? String == "https://example.com/newer")
        try DuplicateRemoval.undo(
            takeover, on: try library.item("old"), comments: comments(in: library), context: library.context,
            rootURL: library.root, isUsingiCloud: false)
        #expect(try library.sidecar("old")["sourceURL"] as? String == "https://example.com/newer")
    }

    @Test("Comments on the new one move to the same detail of the old one, and Undo moves them back")
    func movesComments() throws {
        let original = picture(3)
        let library = try makeLibrary([
            ("old", original), ("new", crop(original, CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))),
        ])
        defer { try? FileManager.default.removeItem(at: library.root) }
        let store = comments(in: library)
        try store.apply(.save(ImageComment(id: "own", itemId: "old", x: 0.5, y: 0.5, text: "Already there")))
        try store.apply(.save(ImageComment(id: "edited", itemId: "new", x: 0, y: 1, text: "Corner")))
        try store.apply(.save(ImageComment(id: "removed", itemId: "new", x: 0.5, y: 0.5, text: "Middle")))

        let takeover = try takeOver(in: library, comments: store)
        #expect(store.comments(on: "new").isEmpty)
        #expect(Set(store.comments(on: "old").map(\.id)) == ["own", "edited", "removed"])
        var moved = try #require(store.comments(on: "old").first { $0.id == "edited" })
        #expect(abs(moved.x - 0.1) < 0.02)
        #expect(abs(moved.y - 0.9) < 0.02)

        moved.text = "Lower corner"
        try store.apply(.save(moved))
        try store.apply(.remove(try #require(store.comments(on: "old").first { $0.id == "removed" })))
        try DuplicateRemoval.undo(
            takeover, on: nil, comments: store, context: library.context, rootURL: library.root, isUsingiCloud: false)
        #expect(store.comments(on: "old").map(\.id) == ["own"])
        let restored = try #require(store.comments(on: "new").first)
        #expect(store.comments(on: "new").count == 1)
        #expect(restored.text == "Lower corner")
        #expect(restored.x == 0)
        #expect(restored.y == 1)
        let names = try FileManager.default.contentsOfDirectory(
            atPath: library.root.appendingPathComponent("comments").path)
        #expect(names.sorted() == ["new_edited.json", "old_own.json"])
    }

    @Test("Nothing changes when a comment can't be saved with the old one")
    func keepsWhenCommentsCantMove() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let store = comments(in: library)
        for id in ["a", "b"] { try store.apply(.save(ImageComment(id: id, itemId: "new", x: 0.5, y: 0.5, text: id))) }
        // A folder in place of the second file.
        try FileManager.default.createDirectory(
            at: library.root.appendingPathComponent("comments/old_b.json/x"), withIntermediateDirectories: true)

        #expect(throws: DuplicateRemoval.Failure.commentsUnavailable) { try takeOver(in: library, comments: store) }
        #expect(store.comments(on: "old").isEmpty)
        #expect(Set(store.comments(on: "new").map(\.id)) == ["a", "b"])
        #expect(try library.item("old").orderedSpaces.map(\.name) == ["Rooms"])
    }

    @Test("Words that another device changed since the last look move, with fields of a later version")
    func movesNewestWords() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let store = comments(in: library)
        try store.apply(.save(ImageComment(id: "a", itemId: "new", x: 0.5, y: 0.5, text: "Before")))
        let folder = library.root.appendingPathComponent("comments")
        func json(_ name: String) throws -> [String: Any] {
            let data = try Data(contentsOf: folder.appendingPathComponent(name))
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var changed = try json("new_a.json")
        changed["text"] = "After"
        changed["color"] = "yellow"
        try JSONSerialization.data(withJSONObject: changed).write(to: folder.appendingPathComponent("new_a.json"))
        // This one was never read here.
        try comments(in: library).apply(.save(ImageComment(id: "b", itemId: "new", x: 0.5, y: 0.5, text: "Unread")))

        let takeover = try takeOver(in: library, comments: store)
        #expect(Set(store.comments(on: "old").map(\.text)) == ["After", "Unread"])
        #expect(try json("old_a.json")["color"] as? String == "yellow")

        // Removed on another device, so Undo must not bring it back.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("old_b.json"))
        try DuplicateRemoval.undo(
            takeover, on: library.item("old"), comments: store, context: library.context, rootURL: library.root,
            isUsingiCloud: false)
        #expect(store.comments(on: "new").map(\.text) == ["After"])
        #expect(try json("new_a.json")["color"] as? String == "yellow")
    }

    @Test("Undo keeps a newer edit that another device made on the new one")
    func undoKeepsNewerEdit() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let store = comments(in: library)
        let comment = ImageComment(id: "a", itemId: "new", x: 0.5, y: 0.5, text: "Before")
        try store.apply(.save(comment))
        let takeover = try takeOver(in: library, comments: store)

        var edited = comment
        edited.text = "After"
        try comments(in: library).apply(.save(edited), now: .now.addingTimeInterval(60))
        try DuplicateRemoval.undo(
            takeover, on: library.item("old"), comments: store, context: library.context, rootURL: library.root,
            isUsingiCloud: false)
        #expect(store.comments(on: "new").map(\.text) == ["After"])
        #expect(try store.savedComments(on: "new").map(\.text) == ["After"])
        #expect(try store.savedComments(on: "old").isEmpty)
    }

    @Test("The new one stays while a comment on it is only in iCloud")
    func waitsForComments() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        let folder = library.root.appendingPathComponent("comments")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(".new_a.json.icloud"))
        let files = ImageCommentFiles(root: library.root, isUsingiCloud: true)
        let store = ImageCommentStore(library: { files })

        #expect(throws: DuplicateRemoval.Failure.commentsUnavailable) {
            try DuplicateRemoval.checkComments(on: ["new"], in: store)
        }
        #expect(throws: DuplicateRemoval.Failure.commentsUnavailable) { try takeOver(in: library, comments: store) }
        #expect(try library.item("old").orderedSpaces.map(\.name) == ["Rooms"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [".new_a.json.icloud"])
    }

    @Test("A spot keeps its detail between a picture and its crop")
    func mapsSpots() {
        let area = CGRect(x: 0.2, y: 0.4, width: 0.5, height: 0.5), spot = CGPoint(x: 0.5, y: 0.5)
        let wider = DuplicateMatch(part: .first, area: area).spotInSecond(of: spot)
        #expect(abs(wider.x - 0.45) < 0.001 && abs(wider.y - 0.65) < 0.001)
        let back = DuplicateMatch(part: .second, area: area).spotInSecond(of: wider)
        #expect(abs(back.x - 0.5) < 0.001 && abs(back.y - 0.5) < 0.001)
    }

    @Test("The new one can't be replaced when the old one is gone or was hidden")
    func refusesWithoutOld() throws {
        let library = try duplicates()
        defer { try? FileManager.default.removeItem(at: library.root) }
        #expect(throws: DuplicateRemoval.Failure.existingMissing) {
            try DuplicateRemoval.takeOver(
                from: library.item("new"), by: nil, comments: comments(in: library), context: library.context,
                rootURL: library.root, isUsingiCloud: false)
        }

        let secret = Space(name: "Secret", order: 2)
        secret.hideFromAllMedia = true
        library.context.insert(secret)
        try library.item("old").addSpace(secret)
        #expect(throws: DuplicateRemoval.Failure.existingMissing) { try takeOver(in: library) }
        try library.item("old").removeSpace(id: secret.id)

        try FileManager.default.removeItem(at: library.root.appendingPathComponent("images/old.png"))
        #expect(throws: DuplicateRemoval.Failure.existingMissing) { try takeOver(in: library) }
        #expect(try library.item("old").orderedSpaces.map(\.name) == ["Rooms"])
    }
}
