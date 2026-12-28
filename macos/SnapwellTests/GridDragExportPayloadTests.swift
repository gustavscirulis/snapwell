import Testing
import Foundation
import SwiftData
@testable import Snapwell

@Suite("Grid drag export payload")
@MainActor
struct GridDragExportPayloadTests {

    @Test("Multi-selection exports every selected file in grid order")
    func multiSelectionExportsEverySelectedFile() throws {
        let storage = MediaStorageService(baseURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let first = MediaItem(id: "a", mediaType: .image, filename: "a.png", width: 100, height: 100)
        let second = MediaItem(id: "b", mediaType: .image, filename: "b.png", width: 100, height: 100)
        let third = MediaItem(id: "c", mediaType: .video, filename: "c.mp4", width: 100, height: 100)
        // Items outside a library count as deleted.
        let context = ModelContext(try TestContainer.create())
        [first, second, third].forEach(context.insert)

        let payload = GridDragExportPayload(
            draggedItem: third,
            effectiveIds: ["c", "a"],
            orderedItems: [first, second, third],
            storage: storage
        )

        #expect(payload.orderedIds == ["a", "c"])
        #expect(payload.fileURLs == [
            storage.mediaURL(filename: "a.png"),
            storage.mediaURL(filename: "c.mp4"),
        ])
        #expect(payload.internalString == "snapwell:a,c")
    }

    @Test("Single unselected drag exports only the dragged item")
    func singleDragExportsOnlyDraggedItem() {
        let storage = MediaStorageService(baseURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let first = MediaItem(id: "a", mediaType: .image, filename: "a.png", width: 100, height: 100)
        let second = MediaItem(id: "b", mediaType: .image, filename: "b.png", width: 100, height: 100)
        let third = MediaItem(id: "c", mediaType: .image, filename: "c.png", width: 100, height: 100)

        let payload = GridDragExportPayload(
            draggedItem: second,
            effectiveIds: ["b"],
            orderedItems: [first, second, third],
            storage: storage
        )

        #expect(payload.orderedIds == ["b"])
        #expect(payload.fileURLs == [storage.mediaURL(filename: "b.png")])
        #expect(payload.internalString == "snapwell:b")
    }

    @Test("An online-only item can be dragged within Snapwell without exporting its original")
    func onlineOnlyDragUsesInternalIDs() throws {
        let root = try IntegrationTestSupport.makeTempRoot()
        defer { IntegrationTestSupport.cleanup(root) }
        let storage = MediaStorageService(baseURL: root, isUsingiCloud: true, keepFilesLocal: { false })
        let item = MediaItem(id: "online", mediaType: .image, filename: "online.png", width: 100, height: 100)
        try IntegrationTestSupport.writeMediaPlaceholder(id: item.id, ext: "png", to: root)

        let payload = GridDragExportPayload(
            draggedItem: item, effectiveIds: [item.id], orderedItems: [item], storage: storage
        )

        #expect(payload.orderedIds == ["online"])
        #expect(payload.internalString == "snapwell:online")
        #expect(payload.fileURLs.isEmpty)
    }
}
