import CoreGraphics
import Foundation
import SwiftData
import Testing
@testable import Snapwell

@MainActor
@Suite("Comments on images")
struct ImageCommentTests {
    private final class Library {
        let root: URL

        init() throws { root = try IntegrationTestSupport.makeTempRoot() }
        deinit { try? FileManager.default.removeItem(at: root) }

        var files: ImageCommentFiles { ImageCommentFiles(root: root, isUsingiCloud: false) }
        var names: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("comments").path)) ?? []).sorted()
        }

        @MainActor func store() -> ImageCommentStore {
            let files = files
            return ImageCommentStore(library: { files })
        }

        func url(of comment: ImageComment) -> URL {
            root.appendingPathComponent("comments/\(ImageCommentFiles.name(of: comment)).json")
        }
    }

    private func comment(_ text: String = "Love this type", on itemId: String = "item-1", id: String = UUID().uuidString) -> ImageComment {
        ImageComment(id: id, itemId: itemId, x: 0.25, y: 0.75, text: text, createdAt: Date(timeIntervalSince1970: 1000))
    }

    // MARK: - Files

    @Test("A saved comment is read again by another device")
    func roundTrip() async throws {
        let library = try Library()
        try library.store().apply(.save(comment()))
        let other = library.store()
        await other.refresh()
        let read = try #require(other.comments(on: "item-1").first)
        #expect(read.text == "Love this type")
        #expect(read.x == 0.25)
        #expect(read.y == 0.75)
        #expect(read.createdAt == Date(timeIntervalSince1970: 1000))
    }

    @Test("Item IDs with underscores and spots outside the image are handled")
    func namesAndSpots() {
        let comment = ImageComment(id: "c", itemId: "img_2024_01", x: -3, y: 7)
        #expect(comment.x == 0)
        #expect(comment.y == 1)
        #expect(ImageCommentFiles.itemId(fromName: ImageCommentFiles.name(of: comment)) == "img_2024_01")
    }

    @Test("Two devices can comment on the same image without losing either comment")
    func separateDevices() async throws {
        let library = try Library()
        let mac = library.store(), phone = library.store()
        try mac.apply(.save(comment("From the Mac")))
        try phone.apply(.save(comment("From the iPhone")))
        await mac.refresh()
        await phone.refresh()
        #expect(Set(mac.comments(on: "item-1").map(\.text)) == ["From the Mac", "From the iPhone"])
        #expect(mac.comments == phone.comments)
    }

    @Test("Edits and deletions on another device arrive")
    func remoteChanges() async throws {
        let library = try Library()
        let mac = library.store(), phone = library.store()
        var first = comment("Before")
        let second = comment("Stays")
        try mac.apply(.save(first))
        try mac.apply(.save(second))
        await phone.refresh()

        first.text = "After, and longer"
        try mac.apply(.save(first))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: library.url(of: first).path
        )
        await phone.refresh()
        #expect(phone.comments(on: "item-1").contains { $0.text == "After, and longer" })

        try mac.apply(.remove(first))
        await phone.refresh()
        #expect(phone.comments(on: "item-1").map(\.text) == ["Stays"])
    }

    @Test("Fields from a later version stay when a comment is edited")
    func keepsUnknownFields() throws {
        let library = try Library()
        let comment = comment()
        try library.files.write(comment)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: library.url(of: comment))) as? [String: Any])
        json["color"] = "yellow"
        try JSONSerialization.data(withJSONObject: json).write(to: library.url(of: comment))
        try library.files.write(comment)
        json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: library.url(of: comment))) as? [String: Any])
        #expect(json["color"] as? String == "yellow")
    }

    @Test("An unreadable library doesn't clear the comments on screen")
    func unreadableLibrary() async throws {
        let library = try Library()
        let store = library.store()
        try store.apply(.save(comment()))
        try FileManager.default.removeItem(at: library.root)
        await store.refresh()
        #expect(store.comments(on: "item-1").count == 1)
    }

    @Test("Saving doesn't make a library that disappeared again")
    func vanishedLibrary() throws {
        let library = try Library()
        let store = library.store()
        try FileManager.default.removeItem(at: library.root)
        #expect(throws: Error.self) { try store.apply(.save(comment())) }
        #expect(!FileManager.default.fileExists(atPath: library.root.path))
    }

    @Test("A comment that is only in iCloud is waited for and never replaced")
    func placeholder() throws {
        let library = try Library()
        let comment = comment(id: "c")
        let folder = library.root.appendingPathComponent("comments")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(".item-1_c.json.icloud"))
        let files = ImageCommentFiles(root: library.root, isUsingiCloud: true)
        let scan = try #require(files.scan())
        #expect(scan.read.isEmpty)
        #expect(scan.waiting.map(\.lastPathComponent) == ["item-1_c.json"])
        #expect(throws: Error.self) { try files.write(comment) }
        #expect(library.names == [".item-1_c.json.icloud"])
    }

    @Test("A damaged file is left alone")
    func damagedFile() async throws {
        let library = try Library()
        let broken = comment(id: "broken")
        try library.files.write(broken)
        try Data("{".utf8).write(to: library.url(of: broken))
        let store = library.store()
        await store.refresh()
        #expect(store.comments.isEmpty)
        #expect(library.names == ["item-1_broken.json"])
    }

    @Test("A comment that can't be saved isn't shown as saved")
    func failedSave() {
        let store = ImageCommentStore(library: { nil })
        #expect(throws: Error.self) { try store.apply(.save(comment())) }
        #expect(store.comments.isEmpty)
    }

    @Test("Comments made before iCloud was available move into the iCloud library")
    func adoption() async throws {
        let local = try Library(), cloud = try Library()
        let shared = comment("Old", id: "shared")
        try cloud.files.write(shared)
        var newer = shared
        newer.text = "Newer"
        newer.editedAt = shared.editedAt.addingTimeInterval(10)
        try local.files.write(newer)
        try local.files.write(comment("Only here", id: "local"))

        let store = cloud.store()
        store.adoptComments(from: local.root)
        await store.refresh()
        #expect(Set(store.comments(on: "item-1").map(\.text)) == ["Newer", "Only here"])
        #expect(local.names.isEmpty)
    }

    // MARK: - Trash

    @Test("Comments stay while an item is in the trash, and go when it's removed for good")
    func trash() throws {
        let library = try Library()
        for id in ["gone", "kept"] {
            try IntegrationTestSupport.createDummyMedia(id: id, in: library.root)
            try library.files.write(comment(on: id, id: "c"))
        }
        #if os(macOS)
        let storage = MediaStorageService(baseURL: library.root)
        try storage.moveToTrash(filename: "gone.png", id: "gone")
        storage.emptyOldTrash()
        #expect(library.names.count == 2)
        storage.emptyOldTrash(olderThan: -60)
        #else
        try MediaDeleteService.moveToTrash(filename: "gone.png", id: "gone", rootURL: library.root)
        MediaDeleteService.emptyOldTrash(rootURL: library.root)
        #expect(library.names.count == 2)
        MediaDeleteService.emptyOldTrash(rootURL: library.root, olderThan: -60)
        #endif
        #expect(library.names == ["kept_c.json"])
    }

    @Test("An item that is back in the library keeps its comments")
    func purgeKeepsRestoredItems() throws {
        let library = try Library()
        try IntegrationTestSupport.createDummyMedia(id: "back", in: library.root)
        try library.files.write(comment(on: "back"))
        library.files.removeComments(ofItems: ["back"])
        #expect(library.names.count == 1)
    }

    // MARK: - Undo

    @Test("Every change can be taken back")
    func undo() throws {
        let library = try Library()
        let store = library.store()
        var comment = comment("First")
        let undoAdd = try store.apply(.save(comment))
        comment.text = "Second"
        let undoEdit = try store.apply(.save(comment))
        let undoRemove = try store.apply(.remove(comment))
        #expect(library.names.isEmpty)

        try store.apply(undoRemove)
        #expect(store.comments(on: "item-1").map(\.text) == ["Second"])
        try store.apply(undoEdit)
        #expect(store.comments(on: "item-1").map(\.text) == ["First"])
        try store.apply(undoAdd)
        #expect(store.comments.isEmpty)
        #expect(library.names.isEmpty)
    }

    // MARK: - Writing

    @Test("Moving on keeps what was typed, and Escape doesn't")
    func drafts() throws {
        let library = try Library()
        let session = ImageCommentSession(store: library.store())
        var undoSteps = 0
        session.onChange = { _ in undoSteps += 1 }

        session.startPlacing()
        session.add(at: CGPoint(x: 0.5, y: 0.5), itemId: "item-1")
        #expect(!session.isPlacing)
        session.draft?.text = "  Nice spacing\n"
        session.reset()
        #expect(session.store.comments(on: "item-1").map(\.text) == ["Nice spacing"])
        #expect(!session.isActive)

        session.add(at: .zero, itemId: "item-1")
        session.draft?.text = "Never mind"
        session.cancelDraft()
        session.add(at: .zero, itemId: "item-1")
        #expect(session.dismiss())
        #expect(!session.dismiss())
        #expect(session.store.comments(on: "item-1").count == 1)
        #expect(undoSteps == 1)
    }

    @Test("Clearing the text of a saved comment doesn't delete it")
    func emptyEdit() throws {
        let library = try Library()
        let session = ImageCommentSession(store: library.store())
        let saved = comment()
        try session.store.apply(.save(saved))
        session.edit(saved)
        session.draft?.text = " "
        session.save()
        #expect(session.store.comments(on: "item-1").map(\.text) == ["Love this type"])
    }

    @Test("Opening the editor without typing keeps what another device wrote or deleted")
    func unchangedEdit() async throws {
        let library = try Library()
        let session = ImageCommentSession(store: library.store())
        var saved = comment()
        try session.store.apply(.save(saved))

        session.edit(saved)
        saved.text = "Changed on the iPhone"
        try session.store.apply(.save(saved))
        session.dismiss()
        #expect(session.store.comments(on: "item-1").map(\.text) == ["Changed on the iPhone"])

        session.edit(saved)
        try session.store.apply(.remove(saved))
        session.dismiss()
        #expect(session.store.comments.isEmpty)
    }

    @Test("A comment that couldn't be saved is saved once the library is back")
    func retriesUnsaved() throws {
        let library = try Library()
        let session = ImageCommentSession(store: library.store())
        let metadata = library.root.appendingPathComponent("metadata")
        try FileManager.default.removeItem(at: metadata)
        session.add(at: .zero, itemId: "item-1")
        session.draft?.text = "Keep me"
        session.reset()
        #expect(session.draft == nil)
        #expect(library.names.isEmpty)

        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        session.retryUnsaved()
        #expect(session.store.comments(on: "item-1").map(\.text) == ["Keep me"])
    }

    @Test("A late save doesn't replace what was written meanwhile")
    func retryKeepsNewerWords() throws {
        let library = try Library()
        let session = ImageCommentSession(store: library.store())
        var saved = comment()
        try session.store.apply(.save(saved))
        let metadata = library.root.appendingPathComponent("metadata")
        try FileManager.default.removeItem(at: metadata)
        session.edit(saved)
        session.draft?.text = "Typed offline"
        session.reset()

        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        saved.text = "From the iPhone"
        try session.store.apply(.save(saved))
        session.retryUnsaved()
        #expect(Set(session.store.comments(on: "item-1").map(\.text)) == ["From the iPhone", "Typed offline"])
    }

    @Test("A draft that can't be saved stays open")
    func failedDraft() {
        let session = ImageCommentSession(store: ImageCommentStore(library: { nil }))
        session.add(at: .zero, itemId: "item-1")
        session.draft?.text = "Keep me"
        session.dismiss()
        #expect(session.draft?.text == "Keep me")
        #expect(session.saveFailed)
    }

    // MARK: - Search

    @Test("Search finds an item by its comment, also without analysis")
    func search() throws {
        let container = try TestContainer.create()
        let item = MediaItem(id: "item-1", mediaType: .image, filename: "item-1.png", width: 10, height: 10)
        container.mainContext.insert(item)
        var texts = ["The hallway ceiling lights"]
        let search = SearchIndexService()
        search.commentTexts = { $0 == "item-1" ? texts : [] }
        search.buildIndex(items: [item])
        #expect(search.search(query: "hallway light").map(\.itemId) == ["item-1"])

        texts = ["Serif numerals"]
        search.buildIndex(items: [item])
        #expect(search.search(query: "hallway").isEmpty)
        #expect(search.search(query: "numeral").map(\.itemId) == ["item-1"])
    }

    @Test("The matching comment is the one with every word")
    func match() throws {
        let library = try Library()
        let store = library.store()
        try store.apply(.save(comment("Warm ceiling")))
        try store.apply(.save(comment("Warm lights in the hallway")))
        #expect(store.match(on: "item-1", query: "light warm")?.text == "Warm lights in the hallway")
        #expect(store.match(on: "item-1", query: "warm sofa") == nil)
        #expect(store.match(on: "item-1", query: "") == nil)
    }

    // MARK: - Backup

    @Test("A restored image has its comments again")
    func comesBackFromBackup() async throws {
        let library = try Library()
        for id in ["item_1", "item_2"] {
            try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: id), to: library.root)
            try IntegrationTestSupport.createDummyMedia(id: id, in: library.root)
        }
        let store = library.store()
        let saved = [comment(on: "item_1"), comment("Second", on: "item_1"), comment("Other", on: "item_2")]
        for comment in saved { try store.apply(.save(comment)) }
        let drive = FileManager.default.temporaryDirectory.appendingPathComponent("backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: drive) }
        let backup = BackupFolder(root: drive)
        let summary = try await LibraryBackup(
            library: library.root, isUsingiCloud: false, destination: backup, device: "Test", owner: "this").run()

        for path in ["images/item_1.png", "metadata/item_1.json", "comments"] {
            try FileManager.default.removeItem(at: library.root.appendingPathComponent(path))
        }
        await store.refresh()
        #expect(store.comments.isEmpty)
        let restore = LibraryRestore(library: library.root, isUsingiCloud: false, source: backup)
        let plan = try await restore.plan(for: summary)
        _ = try await restore.restore(plan, itemIDs: ["item_1"], spaceIDs: [], includesDetails: false)

        await store.refresh()
        #expect(Set(store.comments(on: "item_1").map(\.text)) == ["Love this type", "Second"])
        #expect(store.comments(on: "item_2").isEmpty)
    }

    @Test("Matched words are bold and the text is unchanged")
    func highlighting() {
        let text = "Hallway: 2 ceiling-lights!"
        let highlighted = SearchIndexService.highlighting("hallway light", in: text)
        #expect(String(highlighted.characters) == text)
        let bold = highlighted.runs
            .filter { $0.inlinePresentationIntent == .stronglyEmphasized }
            .map { String(highlighted[$0.range].characters) }
        #expect(bold == ["Hallway", "lights"])
    }
}
