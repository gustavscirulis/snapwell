import Testing
import Foundation
@testable import Snapwell

@Suite("MediaDeleteService", .tags(.filesystem))
struct MediaDeleteServiceTests {

    private func makeTempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapwellTest-\(UUID().uuidString)")
        let fm = FileManager.default

        let dirs = ["images", "metadata", "thumbnails", ".trash/images", ".trash/metadata", ".trash/thumbnails"]
        for dir in dirs {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        return root
    }

    private func createDummyFile(at url: URL) throws {
        try Data("test".utf8).write(to: url)
    }

    private func cleanup(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
    }

    @Test("Moves image, metadata, and thumbnail to trash")
    func moveAllToTrash() throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let fm = FileManager.default

        try createDummyFile(at: root.appendingPathComponent("images/photo.png"))
        try createDummyFile(at: root.appendingPathComponent("metadata/item1.json"))
        try createDummyFile(at: root.appendingPathComponent("thumbnails/item1.jpg"))

        try MediaDeleteService.moveToTrash(filename: "photo.png", id: "item1", rootURL: root)

        #expect(!fm.fileExists(atPath: root.appendingPathComponent("images/photo.png").path))
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("metadata/item1.json").path))
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("thumbnails/item1.jpg").path))

        #expect(fm.fileExists(atPath: root.appendingPathComponent(".trash/images/photo.png").path))
        #expect(fm.fileExists(atPath: root.appendingPathComponent(".trash/metadata/item1.json").path))
        #expect(fm.fileExists(atPath: root.appendingPathComponent(".trash/thumbnails/item1.jpg").path))
    }

    @Test("Missing source files do not report a successful deletion")
    func missingSourceFiles() throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }

        #expect(throws: MediaDeleteService.DeleteError.self) {
            try MediaDeleteService.moveToTrash(filename: "missing.png", id: "missing", rootURL: root)
        }
    }

    @Test("A sidecar alone cannot make deletion succeed")
    func missingMediaKeepsSidecar() throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let sidecar = root.appendingPathComponent("metadata/orphan.json")
        try Data("{}".utf8).write(to: sidecar)
        #expect(throws: MediaDeleteService.DeleteError.self) {
            try MediaDeleteService.moveToTrash(filename: "orphan.png", id: "orphan", rootURL: root)
        }
        #expect(FileManager.default.fileExists(atPath: sidecar.path))
    }

    @Test("An online-only item moves to trash without downloading")
    func onlineOnlyItemMovesToTrash() throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let fm = FileManager.default
        let paths = ["images/.photo.png.icloud", "metadata/item1.json", "thumbnails/.item1.jpg.icloud"]
        for path in paths { try createDummyFile(at: root.appendingPathComponent(path)) }

        try MediaDeleteService.moveToTrash(filename: "photo.png", id: "item1", rootURL: root)

        for path in paths {
            #expect(!fm.fileExists(atPath: root.appendingPathComponent(path).path))
            #expect(fm.fileExists(atPath: root.appendingPathComponent(".trash/\(path)").path))
        }
    }

    @Test("Handles only image file existing")
    func onlyImageExists() throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let fm = FileManager.default

        try createDummyFile(at: root.appendingPathComponent("images/photo.png"))

        try MediaDeleteService.moveToTrash(filename: "photo.png", id: "item1", rootURL: root)

        #expect(fm.fileExists(atPath: root.appendingPathComponent(".trash/images/photo.png").path))
        #expect(!fm.fileExists(atPath: root.appendingPathComponent(".trash/metadata/item1.json").path))
    }

    @Test("Replaces existing file in trash")
    func replacesExistingInTrash() throws {
        let root = try makeTempRoot()
        defer { cleanup(root) }
        let fm = FileManager.default

        // Pre-existing file in trash
        try Data("old".utf8).write(to: root.appendingPathComponent(".trash/images/photo.png"))
        try createDummyFile(at: root.appendingPathComponent("images/photo.png"))

        try MediaDeleteService.moveToTrash(filename: "photo.png", id: "item1", rootURL: root)

        let data = try Data(contentsOf: root.appendingPathComponent(".trash/images/photo.png"))
        #expect(String(data: data, encoding: .utf8) == "test")
    }
}
