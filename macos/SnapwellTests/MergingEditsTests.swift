import Foundation
import SwiftData
import Testing
@testable import Snapwell

/// Edits on this Mac must keep what another device saved in the same file.
@Suite(.tags(.integration, .sync))
@MainActor
struct MergingEditsTests {
    let root: URL
    let context: ModelContext

    init() throws {
        root = try IntegrationTestSupport.makeTempRoot()
        context = ModelContext(try TestContainer.create())
    }

    private func service(isUsingiCloud: Bool = false) -> MetadataSidecarService {
        MetadataSidecarService(storage: MediaStorageService(baseURL: root, isUsingiCloud: isUsingiCloud))
    }

    private func sidecarURL(_ id: String) -> URL { root.appendingPathComponent("metadata/\(id).json") }

    private func json(at url: URL) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func item(_ id: String, spaces: [Space]) -> MediaItem {
        let item = MediaItem(id: id, mediaType: .image, filename: "\(id).png", width: 10, height: 10)
        context.insert(item)
        item.setMembership(spaces)
        return item
    }

    private func space(_ id: String, order: Int = 0) -> Space {
        let space = Space(id: id, name: id, order: order)
        context.insert(space)
        return space
    }

    @Test("Changing Spaces keeps newer analysis, unknown Spaces and unknown fields")
    func membershipKeepsRemoteChanges() throws {
        let old = space("old"), new = space("new", order: 1)
        let item = item("item", spaces: [old])
        try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(
            id: "item", spaceIds: ["old", "phone-only"], imageContext: "From iPhone", analyzedAt: .now
        ), to: root)
        var raw = try json(at: sidecarURL("item"))
        raw["futureField"] = "kept"
        try JSONSerialization.data(withJSONObject: raw).write(to: sidecarURL("item"))

        item.setMembership([new])
        service().writeSpaceMembership(for: item, previous: ["old"])

        let saved = try json(at: sidecarURL("item"))
        #expect(Set(saved["spaceIds"] as? [String] ?? []) == ["new", "phone-only"])
        #expect(saved["imageContext"] as? String == "From iPhone")
        #expect(saved["futureField"] as? String == "kept")
    }

    @Test("Edits to a file that is still in iCloud wait for it and then combine")
    func pendingEditsCombine() throws {
        let first = space("first"), second = space("second", order: 1)
        let id = UUID().uuidString
        let item = item(id, spaces: [])
        let service = service(isUsingiCloud: true)
        try IntegrationTestSupport.writeSidecarPlaceholder(id: id, to: root)

        item.setMembership([first])
        service.writeSpaceMembership(for: item, previous: [])
        item.setMembership([second])
        service.writeSpaceMembership(for: item, previous: ["first"])
        item.analysisResult = AnalysisResult(
            imageContext: "Mac", imageSummary: "Mac", patterns: [], analyzedAt: .now, provider: "test", model: "test")
        service.writeAnalysis(for: item)
        #expect(service.hasPendingItemEdit(id: id))
        #expect(!FileManager.default.fileExists(atPath: sidecarURL(id).path))

        try FileManager.default.removeItem(at: ICloudFile.placeholderURL(for: sidecarURL(id)))
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: id, spaceIds: ["first", "phone-only"]), to: root)
        service.flushPendingEdits()

        let saved = try #require(service.readSidecar(id: id))
        #expect(Set(saved.normalizedSpaceIDs) == ["second", "phone-only"])
        #expect(saved.imageContext == "Mac")
        #expect(!service.hasPendingItemEdit(id: id))
    }

    @Test("An item deleted elsewhere isn't brought back by a waiting edit or a late analysis")
    func deletedElsewhere() throws {
        let id = UUID().uuidString
        let item = item(id, spaces: [space("space")])
        let service = service(isUsingiCloud: true)
        try IntegrationTestSupport.writeSidecarPlaceholder(id: id, to: root)
        service.writeSpaceMembership(for: item, previous: [])
        try FileManager.default.removeItem(at: ICloudFile.placeholderURL(for: sidecarURL(id)))

        service.flushPendingEdits()
        item.analysisResult = AnalysisResult(
            imageContext: "Late", imageSummary: "", patterns: [], analyzedAt: .now, provider: "test", model: "test")
        service.writeAnalysis(for: item)

        #expect(!service.hasPendingItemEdit(id: id))
        #expect(!FileManager.default.fileExists(atPath: sidecarURL(id).path))
    }

    @Test("Adding, changing and deleting a Space keeps Spaces and guidance from other devices")
    func spacesKeepRemoteChanges() throws {
        let phone = SidecarSpace(id: "phone", name: "Phone", order: 0, createdAt: .now, customPrompt: "Keep", useCustomPrompt: true)
        try IntegrationTestSupport.writeSpacesJSON(
            SidecarSpacesFile(spaces: [phone], allSpaceGuidance: "From iPhone", useAllSpaceGuidance: true), to: root)
        let service = service()
        let mac = space("mac", order: 1)

        service.upsertSpace(mac)
        mac.name = "Renamed"
        service.upsertSpace(mac)
        #expect(service.readSpaces().map(\.name) == ["Phone", "Renamed"])

        context.delete(mac)
        service.deleteSpace(id: "mac", from: context)
        let file = service.readSpacesFile()
        #expect(file.spaces.map(\.customPrompt) == ["Keep"])
        #expect(file.allSpaceGuidance == "From iPhone" && file.useAllSpaceGuidance)

        service.writeAllSpaceGuidance("From Mac", isEnabled: true, from: context)
        #expect(service.readSpacesFile().allSpaceGuidance == "From Mac")
        #expect(service.readSpaces().map(\.id) == ["phone"])
    }

    @Test("Editing one part of a Space keeps what another device changed in the rest")
    func spaceEditKeepsOtherFields() throws {
        let service = service(isUsingiCloud: true)
        let local = space("shared"), deleted = space("deleted", order: 1)
        try Data().write(to: root.appendingPathComponent(".spaces.json.icloud"))
        local.hideFromAllMedia = true
        service.upsertSpace(local, fields: [.visibility])
        local.order = 5
        service.writeSpaces([local, deleted], fields: [.order])

        try FileManager.default.removeItem(at: root.appendingPathComponent(".spaces.json.icloud"))
        let phone = SidecarSpace(
            id: "shared", name: "Renamed on iPhone", order: 0, createdAt: .now, customPrompt: "Keep", useCustomPrompt: true)
        try IntegrationTestSupport.writeSpacesJSON(
            SidecarSpacesFile(spaces: [phone], allSpaceGuidance: nil, useAllSpaceGuidance: false), to: root)
        service.flushPendingEdits()

        // The other Space was deleted on iPhone, and reordering doesn't bring it back.
        let saved = try #require(service.readSpaces().first)
        #expect(service.readSpaces().count == 1)
        #expect(saved.name == "Renamed on iPhone" && saved.customPrompt == "Keep")
        #expect(saved.hideFromAllMedia && saved.order == 5)
    }

    @Test("A waiting analysis doesn't replace a later one from another device")
    func laterAnalysisWins() throws {
        let id = UUID().uuidString
        let item = item(id, spaces: [])
        let service = service(isUsingiCloud: true)
        try IntegrationTestSupport.writeSidecarPlaceholder(id: id, to: root)
        item.analysisResult = AnalysisResult(
            imageContext: "Mac", imageSummary: "", patterns: [], analyzedAt: .now.addingTimeInterval(-60),
            provider: "test", model: "test")
        service.writeAnalysis(for: item)

        try FileManager.default.removeItem(at: ICloudFile.placeholderURL(for: sidecarURL(id)))
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: id, imageContext: "Later, on iPhone", analyzedAt: .now), to: root)
        service.flushPendingEdits()

        #expect(service.readSidecar(id: id)?.imageContext == "Later, on iPhone")
        #expect(!service.hasPendingItemEdit(id: id))
    }

    @Test("Changing the Spaces of an item deleted elsewhere doesn't bring back its sidecar")
    func membershipOfDeletedItem() {
        let item = item("gone", spaces: [space("space")])
        service().writeSpaceMembership(for: item, previous: [])
        #expect(!FileManager.default.fileExists(atPath: sidecarURL("gone").path))
    }

    @Test("The first spaces.json lists every Space, whichever edit creates it")
    func firstSpacesFileIsComplete() {
        let service = service()
        _ = space("first")
        let second = space("second", order: 1)
        service.upsertSpace(second)
        #expect(service.readSpaces().map(\.id) == ["first", "second"])
    }

    @Test("A Spaces list that iCloud hasn't listed yet isn't replaced")
    func unlistedSpacesFile() throws {
        let service = service(isUsingiCloud: true)
        let renamedOnPhone = space("phone")
        context.saveOrLog()
        service.upsertSpace(space("mac", order: 1))
        #expect(service.hasPendingSpaceEdits)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("spaces.json").path))

        let phone = SidecarSpace(id: "phone", name: "Phone", order: 0, createdAt: .now, customPrompt: nil, useCustomPrompt: false)
        try IntegrationTestSupport.writeSpacesJSON(
            SidecarSpacesFile(spaces: [phone], allSpaceGuidance: nil, useAllSpaceGuidance: false), to: root)
        service.flushPendingEdits()
        #expect(service.readSpaces().map(\.id) == ["phone", "mac"])
        // The unedited Space was only for a new file, so it doesn't replace the name in this one.
        #expect(service.readSpaces().first?.name == "Phone" && renamedOnPhone.name == "phone")
        #expect(!service.hasPendingSpaceEdits)
    }

    // MARK: - Sync

    private func watcher(_ service: MetadataSidecarService) -> SyncWatcher {
        SyncWatcher(storage: service.storage, sidecarService: service, downloadRequester: SpyDownloadRequester())
    }

    @Test("A sync doesn't undo edits that are waiting for iCloud")
    func syncKeepsWaitingEdits() async throws {
        let service = service(isUsingiCloud: true)
        let local = space("local")
        let id = UUID().uuidString
        let item = item(id, spaces: [])
        context.saveOrLog()
        try IntegrationTestSupport.createDummyMedia(id: id, in: root)
        try IntegrationTestSupport.writeSidecarPlaceholder(id: id, to: root)
        try Data().write(to: root.appendingPathComponent(".spaces.json.icloud"))
        service.upsertSpace(local)
        item.setMembership([local])
        service.writeSpaceMembership(for: item, previous: [])

        let watcher = watcher(service)
        defer { watcher.stopWatching() }
        await watcher.initialSync(context: context)

        #expect(item.orderedSpaceIDs == ["local"])
        #expect(try context.fetchCount(FetchDescriptor<Space>()) == 1)
    }

    @Test("A link removed on another device is removed here, and a missing one changes nothing")
    func syncsRemovedLink() async throws {
        let service = service()
        let id = "linked"
        func save(link: String?, removed: String? = nil) throws {
            try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: id), to: root)
            var raw = try json(at: sidecarURL(id))
            raw["sourceURL"] = link
            raw["removedSourceURL"] = removed
            try JSONSerialization.data(withJSONObject: raw).write(to: sidecarURL(id))
        }
        try IntegrationTestSupport.createDummyMedia(id: id, in: root)
        try save(link: "https://example.com/a")
        let watcher = watcher(service)
        defer { watcher.stopWatching() }
        await watcher.initialSync(context: context)
        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)

        let (a, b) = ("https://example.com/a", "https://example.com/b")
        for (link, removed, expected) in [
            (nil, nil, a), (nil, b, a), (nil, a, nil), (a, nil, a), (b, a, b),
        ] as [(String?, String?, String?)] {
            try save(link: link, removed: removed)
            await watcher.resyncFromDisk()
            #expect(item.sourceURL == expected)
        }
    }

    @Test("A change from another device that lands during a local change is still read")
    func remoteChangeDuringLocalChange() async throws {
        let service = service()
        let id = "during"
        try IntegrationTestSupport.createDummyMedia(id: id, in: root)
        try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: id), to: root)
        let watcher = watcher(service)
        await watcher.initialSync(context: context)
        watcher.startWatching(context: context)
        defer { watcher.stopWatching() }

        watcher.beginLocalChange()
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: id, imageContext: "From iPhone", analyzedAt: .now), to: root)
        watcher.endLocalChange()

        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)
        let deadline = ContinuousClock.now + .seconds(6)
        while item.analysisResult == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(item.analysisResult?.imageContext == "From iPhone")
    }

    @Test("A change with an older modification date is still read")
    func olderModificationDate() async throws {
        let service = service()
        let id = "older"
        try IntegrationTestSupport.createDummyMedia(id: id, in: root)
        try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: id), to: root)
        let watcher = watcher(service)
        await watcher.initialSync(context: context)

        // iCloud keeps the date from the device that wrote the file.
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: id, imageContext: "Written earlier", analyzedAt: .now), to: root)
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-3600)], ofItemAtPath: sidecarURL(id).path)
        await watcher.syncMetadata()

        #expect(try context.fetch(FetchDescriptor<MediaItem>()).first?.analysisResult?.imageContext == "Written earlier")
    }

    @Test("Items join a Space whose file arrives after theirs")
    func spaceArrivesAfterItem() async throws {
        let service = service()
        try IntegrationTestSupport.createDummyMedia(id: "member", in: root)
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "member", spaceIds: ["late"]), to: root)
        let watcher = watcher(service)
        await watcher.initialSync(context: context)
        let late = SidecarSpace(id: "late", name: "Late", order: 0, createdAt: .now, customPrompt: nil, useCustomPrompt: false)
        try IntegrationTestSupport.writeSpacesJSON(
            SidecarSpacesFile(spaces: [late], allSpaceGuidance: nil, useAllSpaceGuidance: false), to: root)

        await watcher.resyncFromDisk()

        #expect(try context.fetch(FetchDescriptor<MediaItem>()).first?.orderedSpaceIDs == ["late"])
    }

    @Test("A Space listed twice doesn't stop the app")
    func duplicateSpaces() async throws {
        let twice = SidecarSpace(id: "twice", name: "Twice", order: 0, createdAt: .now, customPrompt: nil, useCustomPrompt: false)
        try IntegrationTestSupport.writeSpacesJSON(
            SidecarSpacesFile(spaces: [twice, twice], allSpaceGuidance: nil, useAllSpaceGuidance: false), to: root)
        await watcher(service()).initialSync(context: context)
        #expect(try context.fetchCount(FetchDescriptor<Space>()) == 1)
    }

    @Test("Analysis from another device clears a failed one here")
    func syncedAnalysisClearsError() async throws {
        let item = item("failed", spaces: [])
        item.analysisError = "No connection"
        context.saveOrLog()
        try IntegrationTestSupport.createDummyMedia(id: "failed", in: root)
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "failed", imageContext: "Done", analyzedAt: .now), to: root)
        await watcher(service()).initialSync(context: context)
        #expect(item.analysisResult?.imageContext == "Done")
        #expect(item.analysisError == nil)
    }
}
