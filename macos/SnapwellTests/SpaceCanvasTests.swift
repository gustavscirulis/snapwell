import CoreGraphics
import Foundation
import Testing
@testable import Snapwell

struct SpaceCanvasGeometryTests {
    private func shapes(_ count: Int) -> [CanvasItemShape] {
        (0..<count).map { CanvasItemShape(id: "item-\($0)", aspectRatio: [0.5, 0.75, 1, 1.5, 1.8][$0 % 5]) }
    }

    private func overlaps(_ rects: [CGRect]) -> Bool {
        rects.indices.contains { first in
            rects.indices.contains { $0 > first && rects[$0].insetBy(dx: 0.01, dy: 0.01).intersects(rects[first]) }
        }
    }

    @Test("A first layout is always the same and never overlaps", arguments: [1, 2, 7, 60])
    func firstLayout(count: Int) {
        let shapes = shapes(count)
        let placed = CanvasGeometry.placing(shapes, in: [:])
        #expect(placed.count == count)
        #expect(placed == CanvasGeometry.placing(shapes, in: [:]))
        #expect(!overlaps(Array(CanvasGeometry.rects(placed, shapes: shapes).values)))
        #expect(placed.values.allSatisfy { $0.editedAt == 0 })
    }

    @Test("New items get a free spot and leave the others alone")
    func newItems() {
        let shapes = shapes(30)
        let before = CanvasGeometry.placing(Array(shapes.prefix(20)), in: [:])
        let after = CanvasGeometry.placing(shapes, in: before)
        #expect(before.allSatisfy { after[$0.key] == $0.value })
        #expect(after.count == 30)
        #expect(!overlaps(Array(CanvasGeometry.rects(after, shapes: shapes).values)))
    }

    @Test("An item that left the Space keeps its place for Undo without taking up room")
    func removedItemKeepsPlace() {
        let shapes = shapes(3)
        let placed = CanvasGeometry.placing(shapes, in: [:])
        let after = CanvasGeometry.placing(Array(shapes.dropLast()), in: placed)
        #expect(after == placed)
    }

    @Test("Only the picture in front of another one leans")
    func leans() {
        let rects = [
            "back": CGRect(x: 0, y: 0, width: 200, height: 200),
            "front": CGRect(x: 100, y: 100, width: 200, height: 200),
            "alone": CGRect(x: 900, y: 0, width: 200, height: 200),
        ]
        let leans = CanvasGeometry.leans(rects, order: ["back": 1, "front": 2, "alone": 3])
        #expect(Set(leans.keys) == ["front"])
    }

    @Test("A dropped picture settles against a near neighbour, not a far one")
    func settling() {
        let neighbour = CGRect(x: 0, y: 0, width: 100, height: 100)
        let near = CanvasGeometry.settle(
            CGRect(x: 126, y: 4, width: 100, height: 60), among: [neighbour], within: 11
        )
        #expect(near.dx == -6)
        #expect(near.dy == -4)
        let far = CanvasGeometry.settle(
            CGRect(x: 150, y: 40, width: 100, height: 100), among: [neighbour], within: 11
        )
        #expect(far.dx == nil)
        #expect(far.dy == nil)
    }

    @Test("Resizing keeps the shape and the opposite corner", arguments: CanvasCorner.allCases)
    func resizing(corner: CanvasCorner) {
        let rect = CGRect(x: 10, y: 20, width: 200, height: 100)
        let outward = CGSize(width: corner.isLeading ? -40 : 40, height: corner.isTop ? -20 : 20)
        let width = CanvasGeometry.resizedWidth(rect, corner: corner, by: outward)
        #expect(abs(width - 240) < 0.001)
        let resized = CanvasGeometry.resized(rect, corner: corner, width: width)
        #expect(abs(resized.width / resized.height - 2) < 0.001)
        #expect(corner.isLeading ? resized.maxX == rect.maxX : resized.minX == rect.minX)
        #expect(corner.isTop ? resized.maxY == rect.maxY : resized.minY == rect.minY)
    }

    @Test("A picture can't be left too small to grab")
    func minimumSize() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        let width = CanvasGeometry.resizedWidth(rect, corner: .bottomTrailing, by: CGSize(width: -500, height: -500))
        #expect(width > 0)
        #expect(width < CanvasGeometry.minimumWidth)
        let small = CanvasGeometry.resized(rect, corner: .bottomTrailing, width: width)
        #expect(CanvasGeometry.settledWidth(small, corner: .bottomTrailing, among: [], within: 11)
            == CanvasGeometry.minimumWidth)
    }

    @Test("Tidy Up fits one group into a block with straight sides", arguments: [1, 5, 12, 40])
    func tidyUp(count: Int) throws {
        let shapes = shapes(count)
        var messy = CanvasGeometry.placing(shapes, in: [:])
        for id in messy.keys { messy[id]?.x *= 0.6 }
        let tidied = CanvasGeometry.tidied(messy, shapes: shapes)
        let rects = Array(CanvasGeometry.rects(tidied, shapes: shapes).values)
        #expect(rects.count == count)
        #expect(!overlaps(rects))
        // Pictures and even gaps fill the block completely.
        let block = try #require(CanvasGeometry.bounds(rects))
        let gap = CanvasGeometry.gap
        let filled = rects.reduce(0) { $0 + ($1.width + gap) * ($1.height + gap) }
        #expect(abs(filled / ((block.width + gap) * (block.height + gap)) - 1) < 0.001)
        expectUnchanged(CanvasGeometry.tidied(tidied, shapes: shapes), tidied)
    }

    @Test("Tidy Up keeps the groups someone made, and where they are")
    func tidyUpGroups() throws {
        // Overlapping, loose and uneven groups, as arranged by hand.
        let groups: [[CGRect]] = [
            [CGRect(x: 0, y: 250, width: 247, height: 364), CGRect(x: 216, y: 192, width: 239, height: 416),
             CGRect(x: 473, y: 0, width: 252, height: 250), CGRect(x: 421, y: 330, width: 244, height: 369),
             CGRect(x: 590, y: 210, width: 221, height: 218)],
            [CGRect(x: 951, y: 470, width: 239, height: 340), CGRect(x: 1211, y: 470, width: 247, height: 372)],
            [CGRect(x: 1781, y: 70, width: 390, height: 257), CGRect(x: 2181, y: -68, width: 218, height: 120),
             CGRect(x: 2264, y: 73, width: 239, height: 135), CGRect(x: 2524, y: -101, width: 252, height: 143),
             CGRect(x: 2524, y: 112, width: 218, height: 169)],
            [CGRect(x: -198, y: 1060, width: 229, height: 333), CGRect(x: -26, y: 1003, width: 229, height: 296)],
            [CGRect(x: 330, y: 1323, width: 198, height: 395), CGRect(x: 548, y: 1274, width: 242, height: 161),
             CGRect(x: 569, y: 1453, width: 242, height: 364), CGRect(x: 829, y: 1287, width: 216, height: 213)],
        ]
        var shapes: [CanvasItemShape] = []
        var placements: CanvasPlacements = [:]
        for (group, rects) in groups.enumerated() {
            for (index, rect) in rects.enumerated() {
                let id = "\(group)-\(index)"
                shapes.append(CanvasItemShape(id: id, aspectRatio: rect.width / rect.height))
                placements[id] = CanvasPlacement(x: rect.minX, y: rect.minY, width: rect.width, z: shapes.count)
            }
        }
        #expect(CanvasGeometry.groups(groups.flatMap { $0 }).map(\.count) == groups.map(\.count))

        let tidied = CanvasGeometry.tidied(placements, shapes: shapes)
        let rects = CanvasGeometry.rects(tidied, shapes: shapes)
        #expect(!overlaps(Array(rects.values)))
        for (group, before) in groups.enumerated() {
            let after = rects.filter { $0.key.hasPrefix("\(group)-") }.map(\.value)
            let old = try #require(CanvasGeometry.bounds(before)), new = try #require(CanvasGeometry.bounds(after))
            #expect(hypot(old.midX - new.midX, old.midY - new.midY) < 150)
            for (index, rect) in before.enumerated() {
                let width = try #require(rects["\(group)-\(index)"]).width
                #expect(width > rect.width * 0.6 && width < rect.width * 1.6)
            }
        }
        expectUnchanged(CanvasGeometry.tidied(tidied, shapes: shapes), tidied)
    }

    private func expectUnchanged(_ placements: CanvasPlacements, _ expected: CanvasPlacements) {
        for (id, placement) in placements {
            guard let before = expected[id] else { Issue.record("Unexpected item"); continue }
            #expect(abs(placement.x - before.x) < 0.5 && abs(placement.y - before.y) < 0.5)
            #expect(abs(placement.width - before.width) < 0.5)
        }
    }

    @Test("The resize handle leaves small pictures and close neighbours usable")
    func resizeHandle() {
        func isOn(_ x: CGFloat, _ y: CGFloat, size: CGFloat, neighbours: [CGRect] = []) -> Bool {
            CanvasGeometry.isOnResizeHandle(
                CGPoint(x: x, y: y), picture: CGRect(x: 0, y: 0, width: size, height: size), neighbours: neighbours
            )
        }
        #expect(isOn(200, 200, size: 200) && isOn(182, 185, size: 200) && isOn(225, 225, size: 200))
        #expect(!isOn(100, 100, size: 200) && !isOn(200, 100, size: 200))
        // The middle of a picture that is small on screen selects, opens and moves it.
        #expect(!isOn(16, 16, size: 32) && isOn(34, 34, size: 32))
        let neighbour = CGRect(x: 208, y: 0, width: 200, height: 300)
        #expect(isOn(210, 205, size: 200, neighbours: [neighbour]))
        #expect(!isOn(225, 210, size: 200, neighbours: [neighbour]))
    }

    @Test("The picture on top is the one under the pointer, also just outside its corner")
    func hovering() {
        let rects = [
            "back": CGRect(x: 0, y: 0, width: 100, height: 100), "front": CGRect(x: 50, y: 50, width: 100, height: 100),
        ]
        func hovered(_ x: CGFloat, _ y: CGFloat, current: String? = nil) -> String? {
            CanvasGeometry.hovered(
                at: CGPoint(x: x, y: y), rects: rects, order: ["back": 1, "front": 2], current: current, margin: 18
            )
        }
        #expect(hovered(20, 20) == "back")
        #expect(hovered(75, 75, current: "back") == "front")
        #expect(hovered(160, 160) == "front")
        // The corner of a covered picture can still be reached from that picture.
        #expect(hovered(105, 105, current: "back") == "back")
        #expect(hovered(105, 105) == "front")
        #expect(hovered(110, 40) == "front")
        #expect(hovered(110, 40, current: "back") == "back")
        #expect(hovered(200, 200, current: "front") == nil)
    }
}

@Suite(.tags(.integration, .sync))
@MainActor
struct SpaceCanvasStorageTests {
    private final class Library {
        let root: URL
        let sidecars: MetadataSidecarService
        let defaults: UserDefaults
        private let suite = "canvas-tests-\(UUID().uuidString)"

        init(isUsingiCloud: Bool = false) throws {
            root = try IntegrationTestSupport.makeTempRoot()
            sidecars = MetadataSidecarService(storage: MediaStorageService(baseURL: root, isUsingiCloud: isUsingiCloud))
            defaults = UserDefaults(suiteName: suite)!
        }

        deinit {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        var file: URL { root.appendingPathComponent("canvas/space.json") }

        @MainActor func store() -> SpaceCanvasStore { SpaceCanvasStore(library: { [sidecars] in sidecars.canvasFiles }, defaults: defaults) }

        func write(_ json: String) throws {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data(json.utf8).write(to: file)
        }
    }

    private let shapes = ["a", "b"].map { CanvasItemShape(id: $0, aspectRatio: 1) }

    @Test("Opening a canvas writes nothing. Moving an item saves the whole layout")
    func savesOnlyEdits() throws {
        let library = try Library()
        let store = library.store()
        store.load("space")
        store.place(shapes, in: "space")
        #expect(!FileManager.default.fileExists(atPath: library.file.path))

        store.apply(["a": CanvasPlacement(x: 5, y: 6, width: 300, z: 9)], to: "space")
        let reopened = library.store()
        reopened.load("space")
        #expect(reopened.layouts["space"] == store.layouts["space"])
        #expect(reopened.layouts["space"]?["a"]?.x == 5)
        #expect(reopened.layouts["space"]?.count == 2)
    }

    @Test("An open canvas notices a change from another device after it was loaded")
    func noticesOtherDevice() throws {
        let library = try Library()
        let store = library.store()
        #expect(store.hasChanged("space"))
        store.load("space")
        #expect(!store.hasChanged("space"))
        try library.write(#"{"items": {"a": {"x": 5, "y": 1, "width": 100, "z": 1, "editedAt": 20}}}"#)
        #expect(store.hasChanged("space"))
        store.load("space")
        #expect(!store.hasChanged("space"))
        #expect(store.layouts["space"]?["a"]?.x == 5)
    }

    @Test("Moving to another library starts from its layouts")
    func otherLibrary() throws {
        let first = try Library(), second = try Library()
        try second.write(#"{"items": {"a": {"x": 7, "y": 1, "width": 100, "z": 1, "editedAt": 20}}}"#)
        var current = first
        let store = SpaceCanvasStore(library: { current.sidecars.canvasFiles }, defaults: first.defaults)
        store.load("space")
        store.apply(["a": CanvasPlacement(x: 5, y: 6, width: 300, z: 9)], to: "space")
        current = second
        store.load("space")
        #expect(store.layouts["space"]?["a"]?.x == 7)
    }

    @Test("Applying the replaced positions puts items back")
    func undo() throws {
        let library = try Library()
        let store = library.store()
        store.load("space")
        store.place(shapes, in: "space")
        let original = try #require(store.layouts["space"]?["a"])
        let previous = store.apply(["a": CanvasPlacement(x: 500, y: 500, width: 90, z: 9)], to: "space")
        store.apply(previous, to: "space")

        let reopened = library.store()
        reopened.load("space")
        let restored = try #require(reopened.layouts["space"]?["a"])
        #expect(restored.x == original.x && restored.y == original.y && restored.width == original.width)
    }

    @Test("Edits from two devices are merged, and unknown fields stay")
    func mergesOtherDevice() throws {
        let library = try Library()
        let store = library.store()
        store.load("space")
        store.place(shapes, in: "space")
        let future = Date.now.timeIntervalSince1970 + 60
        try library.write("""
        {"version": 1, "theme": "dark", "items": {
            "b": {"x": 77, "y": 1, "width": 120, "z": 4, "editedAt": \(future), "note": "keep"}}}
        """)

        store.apply(["a": CanvasPlacement(x: 5, y: 6, width: 300, z: 9)], to: "space")
        store.load("space")
        #expect(store.layouts["space"]?["a"]?.x == 5)
        #expect(store.layouts["space"]?["b"]?.x == 77)
        let text = try String(contentsOf: library.file, encoding: .utf8)
        #expect(text.contains("theme") && text.contains("keep"))
    }

    @Test("An edit replaces a newer one from a device whose clock is ahead")
    func clockAhead() throws {
        let library = try Library()
        let future = Date.now.timeIntervalSince1970 + 3600
        try library.write("""
        {"version": 1, "items": {"a": {"x": 1, "y": 1, "width": 100, "z": 1, "editedAt": \(future)}}}
        """)
        let store = library.store()
        store.load("space")
        store.apply(["a": CanvasPlacement(x: 50, y: 1, width: 100, z: 1)], to: "space")
        let reopened = library.store()
        reopened.load("space")
        #expect(reopened.layouts["space"]?["a"]?.x == 50)
    }

    @Test("A damaged file is never overwritten", arguments: ["{ not json", #"{"items": [1, 2]}"#])
    func damagedFile(contents: String) throws {
        let library = try Library()
        try library.write(contents)
        let store = library.store()
        store.load("space")
        #expect(store.state(of: "space") == .unreadable)
        store.place(shapes, in: "space")
        #expect(store.layouts["space"] == nil)
        store.apply(["a": CanvasPlacement(x: 5, y: 6, width: 300, z: 9)], to: "space")
        #expect(try String(contentsOf: library.file, encoding: .utf8) == contents)
    }

    @Test("A layout still in iCloud is waited for, and an edit made meanwhile is merged later")
    func placeholder() throws {
        let library = try Library(isUsingiCloud: true)
        let placeholder = ICloudFile.placeholderURL(for: library.file)
        try FileManager.default.createDirectory(
            at: placeholder.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data().write(to: placeholder)

        let store = library.store()
        store.load("space")
        #expect(store.state(of: "space") == .waitingForICloud)
        store.apply(["a": CanvasPlacement(x: 5, y: 6, width: 300, z: 9)], to: "space")
        #expect(store.hasUnsavedChanges("space"))
        #expect(!FileManager.default.fileExists(atPath: library.file.path))

        try FileManager.default.removeItem(at: placeholder)
        try library.write(#"{"version": 1, "items": {"b": {"x": 77, "y": 1, "width": 120, "z": 4, "editedAt": 10}}}"#)
        store.load("space")
        #expect(store.state(of: "space") == .ready)
        #expect(!store.hasUnsavedChanges("space"))
        let reopened = library.store()
        reopened.load("space")
        #expect(reopened.layouts["space"]?["a"]?.x == 5)
        #expect(reopened.layouts["space"]?["b"]?.x == 77)
    }

    @Test("Layouts made while iCloud was unavailable join the ones in iCloud")
    func adoptsLocalLayouts() throws {
        let local = try Library(), cloud = try Library()
        try local.write(#"{"items": {"a": {"x": 5, "y": 1, "width": 100, "z": 1, "editedAt": 20}, "b": {"x": 5, "y": 1, "width": 100, "z": 1, "editedAt": 20}}}"#)
        try cloud.write(#"{"items": {"a": {"x": 9, "y": 1, "width": 100, "z": 1, "editedAt": 30}}}"#)
        let store = cloud.store()
        store.adoptLayouts(from: local.root)
        store.load("space")
        #expect(store.layouts["space"]?["a"]?.x == 9)
        #expect(store.layouts["space"]?["b"]?.x == 5)
        #expect(!FileManager.default.fileExists(atPath: local.file.path))
    }

    @Test("A new layout waits until iCloud had time to list an existing one, even across launches")
    func unlistedFile() throws {
        let library = try Library(isUsingiCloud: true)
        let store = library.store()
        store.load("space")
        #expect(store.state(of: "space") == .ready)
        let start = Date.now
        store.apply(["a": CanvasPlacement(x: 5, y: 6, width: 300, z: 9)], to: "space", now: start)
        #expect(!FileManager.default.fileExists(atPath: library.file.path))

        let relaunched = library.store()
        #expect(relaunched.hasUnsavedChanges("space"))
        relaunched.load("space")
        #expect(relaunched.layouts["space"]?["a"]?.x == 5)
        #expect(!FileManager.default.fileExists(atPath: library.file.path))

        relaunched.saveUnsavedEdits(now: start.addingTimeInterval(61))
        #expect(!relaunched.hasUnsavedChanges("space"))
        let reopened = library.store()
        #expect(!reopened.hasUnsavedChanges("space"))
        reopened.load("space")
        #expect(reopened.layouts["space"]?["a"]?.x == 5)
    }

    @Test("A layout that iCloud lists late keeps its positions")
    func fileListedLate() throws {
        let library = try Library(isUsingiCloud: true)
        let store = library.store()
        store.load("space")
        store.place(shapes, in: "space")
        store.apply(["a": CanvasPlacement(x: 5, y: 6, width: 300, z: 9)], to: "space")
        #expect(store.hasUnsavedChanges("space"))
        #expect(!FileManager.default.fileExists(atPath: library.file.path))
        try library.write(#"{"items": {"b": {"x": 77, "y": 1, "width": 120, "z": 4, "editedAt": 10}}}"#)

        // The open canvas shows the late arrangement as soon as the edit is merged into it.
        store.saveUnsavedEdits()
        #expect(!store.hasUnsavedChanges("space"))
        #expect(store.layouts["space"]?["b"]?.x == 77)
        let reopened = library.store()
        reopened.load("space")
        #expect(reopened.layouts["space"]?["a"]?.x == 5)
        #expect(reopened.layouts["space"]?["b"]?.x == 77)
    }

    @Test("A local layout is kept while its iCloud copy downloads")
    func adoptsWhileDownloading() throws {
        let local = try Library(), cloud = try Library(isUsingiCloud: true)
        try local.write(#"{"items": {"a": {"x": 5, "y": 1, "width": 100, "z": 1, "editedAt": 20}}}"#)
        let placeholder = ICloudFile.placeholderURL(for: cloud.file)
        try FileManager.default.createDirectory(
            at: placeholder.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data().write(to: placeholder)
        cloud.store().adoptLayouts(from: local.root)

        try FileManager.default.removeItem(at: placeholder)
        try cloud.write(#"{"items": {"b": {"x": 77, "y": 1, "width": 120, "z": 4, "editedAt": 10}}}"#)
        let relaunched = cloud.store()
        relaunched.saveUnsavedEdits()
        relaunched.load("space")
        #expect(relaunched.layouts["space"]?["a"]?.x == 5)
        #expect(relaunched.layouts["space"]?["b"]?.x == 77)
    }

    @Test("Moving pictures doesn't use up the Undo of a deletion")
    func undoOfDeletionStays() {
        let state = AppState()
        state.pushDeleteBatch([])
        for index in 0..<30 {
            state.pushCanvasBatch(["a": CanvasPlacement(x: Double(index), y: 0, width: 9, z: 0)], spaceId: "space")
        }
        #expect(state.undoStack.count == 20)
        guard case .deletion? = state.undoStack.first, case .canvas(_, let last)? = state.undoStack.last else {
            Issue.record("Expected the deletion first and a move last")
            return
        }
        #expect(last["a"]?.x == 29)
    }

    @Test("Each Space remembers whether it opens as a canvas")
    func remembersView() throws {
        let library = try Library()
        library.store().setShowsCanvas(true, for: "space")
        #expect(library.store().showsCanvas("space"))
        #expect(!library.store().showsCanvas("other"))
    }
}
