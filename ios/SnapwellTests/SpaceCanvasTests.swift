import CoreGraphics
import Foundation
import Testing
@testable import Snapwell

/// The layout rules and most of the storage are shared, and tested with the Mac app.
@Suite(.tags(.integration, .sync))
@MainActor
struct SpaceCanvasTests {
    private final class Library {
        let root: URL
        let defaults: UserDefaults
        private let suite = "canvas-tests-\(UUID().uuidString)"

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defaults = UserDefaults(suiteName: suite)!
        }

        deinit {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        var file: URL { root.appendingPathComponent("canvas/space.json") }

        func write(_ json: String) throws {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data(json.utf8).write(to: file)
        }

        @MainActor func files(isUsingiCloud: Bool = false) -> CanvasFiles {
            SidecarWriteService.canvasFiles(rootURL: root, isUsingiCloud: isUsingiCloud)
        }
    }

    @Test("A layout made on the Mac opens here, and moving a picture keeps the rest of the file")
    func macLayout() throws {
        let library = try Library()
        try library.write("""
        {"version": 1, "theme": "dark", "items": {
            "a": {"x": 10, "y": 20, "width": 300, "z": 1, "editedAt": 10},
            "b": {"x": 77, "y": 1, "width": 120, "z": 4, "editedAt": 10, "note": "keep"}}}
        """)
        let store = SpaceCanvasStore(library: { library.files() }, defaults: library.defaults)
        store.load("space")
        #expect(store.layouts["space"]?["a"]?.x == 10)

        store.apply(["a": CanvasPlacement(x: 500, y: 20, width: 300, z: 5)], to: "space")
        let saved = try #require(CanvasFile.decode(Data(contentsOf: library.file)))
        #expect(saved["a"]?.x == 500)
        #expect(saved["b"]?.x == 77)
        let text = try String(contentsOf: library.file, encoding: .utf8)
        #expect(text.contains("theme") && text.contains("keep"))
    }

    @Test("Without a library nothing opens, and an edit waits for one")
    func waitsForLibrary() throws {
        let library = try Library()
        var isAvailable = false
        let store = SpaceCanvasStore(library: { isAvailable ? library.files() : nil }, defaults: library.defaults)
        store.load("space")
        #expect(store.state(of: "space") == .notLoaded)
        store.apply(["a": CanvasPlacement(x: 5, y: 6, width: 300, z: 1)], to: "space")
        #expect(store.hasUnsavedChanges("space"))

        isAvailable = true
        store.saveUnsavedEdits()
        #expect(!store.hasUnsavedChanges("space"))
        #expect(try CanvasFile.decode(Data(contentsOf: library.file))?["a"]?.x == 5)
    }

    @Test("Layouts made without iCloud move into the iCloud library when it becomes available")
    func movesToiCloud() throws {
        let local = try Library(), cloud = try Library()
        var isUsingiCloud = false
        let store = SpaceCanvasStore(
            library: { isUsingiCloud ? cloud.files(isUsingiCloud: true) : local.files() }, defaults: local.defaults
        )
        store.load("space")
        store.apply(["a": CanvasPlacement(x: 5, y: 6, width: 300, z: 1)], to: "space")
        try cloud.write(#"{"items": {"b": {"x": 77, "y": 1, "width": 120, "z": 4, "editedAt": 10}}}"#)

        isUsingiCloud = true
        store.adoptLayouts(from: local.root)
        store.load("space")
        #expect(store.layouts["space"]?["a"]?.x == 5)
        #expect(store.layouts["space"]?["b"]?.x == 77)
        #expect(!FileManager.default.fileExists(atPath: local.file.path))
    }

    @Test("Undo and Redo put positions back, and a new change ends Redo")
    func history() {
        var x = 0.0
        func move(to newX: Double) -> CanvasPlacements {
            defer { x = newX }
            return ["a": CanvasPlacement(x: x, y: 0, width: 9, z: 0)]
        }
        func apply(_ placements: CanvasPlacements) -> CanvasPlacements { move(to: placements["a"]?.x ?? -1) }

        var history = CanvasHistory()
        history.add(move(to: 1))
        history.add(move(to: 2))
        history.undo(apply)
        #expect(x == 1)
        history.undo(apply)
        #expect(x == 0 && history.undoSteps.isEmpty)
        history.redo(apply)
        #expect(x == 1)
        history.add(move(to: 5))
        #expect(history.redoSteps.isEmpty)
        history.undo(apply)
        #expect(x == 1)
    }
}
