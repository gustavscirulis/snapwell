import Testing
import Foundation
import SwiftData
@testable import Snapwell

/// Integration tests for Mac SyncWatcher: sidecar files on disk → SwiftData state.
/// Tests the full flow through initialSync() and resyncFromDisk().
@Suite(.tags(.integration, .sync))
struct SyncWatcherIntegrationTests {
    let tempRoot: URL
    let storage: MediaStorageService
    let sidecarService: MetadataSidecarService
    let container: ModelContainer
    let context: ModelContext

    init() throws {
        tempRoot = try IntegrationTestSupport.makeTempRoot()
        storage = MediaStorageService(baseURL: tempRoot)
        sidecarService = MetadataSidecarService(storage: storage)
        container = try TestContainer.create()
        context = ModelContext(container)
    }


    @MainActor private func makeWatcher() -> SyncWatcher {
        SyncWatcher(storage: storage, sidecarService: sidecarService)
    }

    // MARK: - Initial Sync: New Item Import

    @Test("initialSync imports new item from sidecar + media file")
    @MainActor func initialSyncImportsNewItem() async throws {
        let sidecar = IntegrationTestSupport.makeSidecar(id: "mac-1", width: 1920, height: 1080)
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "mac-1", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.id == "mac-1")
        #expect(item.width == 1920)
        #expect(item.height == 1080)
        #expect(item.mediaType == .image)
    }

    @Test("initialSync skips sidecar without media file")
    @MainActor func initialSyncSkipsOrphanedSidecar() async throws {
        let sidecar = IntegrationTestSupport.makeSidecar(id: "orphan-mac-1")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.isEmpty)
    }

    @Test("initialSync imports analysis result from sidecar")
    @MainActor func initialSyncImportsAnalysis() async throws {
        let sidecar = IntegrationTestSupport.makeSidecar(
            id: "analyzed-mac-1",
            imageContext: "A login screen with dark mode",
            imageSummary: "Login screen",
            patterns: [SidecarPattern(name: "dark-mode", confidence: 0.92)],
            analyzedAt: Date()
        )
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "analyzed-mac-1", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)
        let result = try #require(item.analysisResult)
        #expect(result.imageContext == "A login screen with dark mode")
        #expect(result.patterns.count == 1)
        #expect(result.provider == "synced")
    }

    @Test("Chapters found on device sync without a description", arguments: [false, true])
    @MainActor func syncImportsLocalVideoMoments(existingItem: Bool) async throws {
        let id = "local-moments"
        if existingItem {
            context.insert(MediaItem(id: id, mediaType: .video, filename: "\(id).mov", width: 800, height: 600, duration: 20))
            context.saveOrLog()
        }
        let moments = [VideoMoment(seconds: 4, title: "Scene 1", detail: "", keywords: "checkout")]
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: id, type: "video", imageContext: "", moments: moments,
                                               imageSummary: "Scene 1", analyzedAt: .now, duration: 20),
            to: tempRoot
        )
        try IntegrationTestSupport.createDummyMedia(id: id, ext: "mov", in: tempRoot)

        await makeWatcher().initialSync(context: context)

        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.analysisResult?.moments == moments)
        #expect(item.matchingMoments("checkout").map(\.seconds) == [4])
    }

    @Test("A known video that gets chapters without a description is offered for analysis")
    @MainActor func syncOffersUndescribedVideo() async throws {
        let id = "undescribed"
        func write(_ moments: [VideoMoment]?) throws {
            try IntegrationTestSupport.writeSidecarJSON(
                IntegrationTestSupport.makeSidecar(id: id, type: "video", imageContext: "", moments: moments,
                                                   imageSummary: "Scene 1", analyzedAt: .now, duration: 20),
                to: tempRoot
            )
        }
        try write(nil)
        try IntegrationTestSupport.createDummyMedia(id: id, ext: "mov", in: tempRoot)
        let watcher = makeWatcher()
        await watcher.initialSync(context: context)
        watcher.startWatching(context: context)
        defer { watcher.stopWatching() }
        var offered: [String] = []
        watcher.onNewUnanalyzedItems = { offered += $0 }

        try write([VideoMoment(seconds: 0, title: "Scene 1", detail: "", keywords: "")])
        await watcher.syncMetadata()

        #expect(Set(offered) == [id])
    }

    @Test("initialSync assigns spaces when spaceIds match")
    @MainActor func initialSyncAssignsSpace() async throws {
        let space = Space(id: "sp-mac-1", name: "Designs", order: 0)
        context.insert(space)
        context.saveOrLog()

        // Write spaces.json so syncSpaces finds the space
        let spacesFile = SidecarSpacesFile(
            spaces: [SidecarSpace(id: "sp-mac-1", name: "Designs", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false)],
            allSpaceGuidance: nil, useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let sidecar = IntegrationTestSupport.makeSidecar(id: "spaced-mac-1", spaceIds: ["sp-mac-1"])
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "spaced-mac-1", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)
        #expect(item.belongs(to: "sp-mac-1"))
    }

    @Test("initialSync handles batch of 25+ items")
    @MainActor func initialSyncBatches20Items() async throws {
        for i in 0..<25 {
            let id = "batch-\(i)"
            let sidecar = IntegrationTestSupport.makeSidecar(id: id)
            try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
            try IntegrationTestSupport.createDummyMedia(id: id, in: tempRoot)
        }

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 25)
    }

    // MARK: - Resync: Updates

    @Test("resync detects new sidecar added after initial sync")
    @MainActor func resyncDetectsNewSidecar() async throws {
        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        // Now add a new sidecar
        let sidecar = IntegrationTestSupport.makeSidecar(id: "new-after-init")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "new-after-init", in: tempRoot)

        await watcher.resyncFromDisk()

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1)
        #expect(items.first?.id == "new-after-init")
    }

    @Test("An item that is deleted and put back between two syncs returns")
    @MainActor func syncNoticesReturnedItem() async throws {
        let sidecar = IntegrationTestSupport.makeSidecar(id: "returned")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "returned", in: tempRoot)
        let watcher = makeWatcher()
        await watcher.initialSync(context: context)
        watcher.startWatching(context: context)
        defer { watcher.stopWatching() }

        context.delete(try #require(try context.fetch(FetchDescriptor<MediaItem>()).first))
        context.saveOrLog()
        let url = tempRoot.appendingPathComponent("metadata/returned.json")
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(5)], ofItemAtPath: url.path)
        await watcher.syncMetadata()

        #expect(try context.fetch(FetchDescriptor<MediaItem>()).map(\.id) == ["returned"])
    }

    @Test("initialSync imports newer analysis from sidecar for existing item without analysis")
    @MainActor func syncImportsAnalysisForExistingItemWithoutAnalysis() async throws {
        // Pre-insert an item in SwiftData without analysis
        let item = MediaItem(id: "no-analysis-1", mediaType: .image, filename: "no-analysis-1.png", width: 800, height: 600)
        context.insert(item)
        context.saveOrLog()

        // Write sidecar WITH analysis — simulates iOS having analyzed the item
        let sidecar = IntegrationTestSupport.makeSidecar(
            id: "no-analysis-1",
            imageContext: "Analyzed on iOS",
            imageSummary: "From iOS",
            patterns: [SidecarPattern(name: "ios-pattern", confidence: 0.88)],
            analyzedAt: Date()
        )
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "no-analysis-1", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        #expect(item.analysisResult?.imageContext == "Analyzed on iOS")
        #expect(item.analysisResult?.imageSummary == "From iOS")
        #expect(item.analysisResult?.patterns.map(\.name) == ["ios-pattern"])
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
    }

    @Test("All sync paths reconcile analysis and notify search only when it changes",
          arguments: ["initial", "foreground", "incremental"], ["missing", "older", "equal", "newer"])
    @MainActor func reconcileAnalysisAndSearch(pass: String, localVersion: String) async throws {
        let id = UUID().uuidString
        let remoteDate = Date(timeIntervalSince1970: 1_700_000_000)
        let item = MediaItem(id: id, mediaType: .image, filename: "\(id).png", width: 800, height: 600)
        if localVersion != "missing" {
            let offset: TimeInterval = localVersion == "older" ? -60 : localVersion == "newer" ? 60 : 0
            item.analysisResult = AnalysisResult(
                imageContext: "Original local description", imageSummary: "Original", patterns: [],
                analyzedAt: remoteDate.addingTimeInterval(offset), provider: "local", model: "local"
            )
        }
        context.insert(item)
        context.saveOrLog()
        try IntegrationTestSupport.createDummyMedia(id: id, in: tempRoot)

        let watcher = makeWatcher()
        if pass != "initial" {
            let baseline = IntegrationTestSupport.makeSidecar(
                id: id, imageContext: item.analysisResult?.imageContext,
                analyzedAt: item.analysisResult?.analyzedAt
            )
            try IntegrationTestSupport.writeSidecarJSON(baseline, to: tempRoot)
            try FileManager.default.setAttributes(
                [.modificationDate: remoteDate],
                ofItemAtPath: tempRoot.appendingPathComponent("metadata/\(id).json").path
            )
            await watcher.initialSync(context: context)
        }

        let observer = AnalysisSearchObserver(item: item)
        defer { observer.stop() }
        let sidecar = IntegrationTestSupport.makeSidecar(
            id: id, imageContext: "Remote kaleidoscope description", imageSummary: "Kaleidoscope",
            patterns: [SidecarPattern(name: "Prismatic", confidence: 0.95)], analyzedAt: remoteDate
        )
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try FileManager.default.setAttributes(
            [.modificationDate: remoteDate.addingTimeInterval(120)],
            ofItemAtPath: tempRoot.appendingPathComponent("metadata/\(id).json").path
        )

        if pass == "initial" {
            await watcher.initialSync(context: context)
        } else if pass == "foreground" {
            await watcher.resyncFromDisk()
        } else {
            await watcher.syncMetadata()
        }

        let acceptsRemote = localVersion == "missing" || localVersion == "older"
        #expect(item.analysisResult?.imageContext == (acceptsRemote ? "Remote kaleidoscope description" : "Original local description"))
        #expect(observer.notificationCount == (acceptsRemote ? 1 : 0))
        #expect(observer.search.search(query: "kaleidoscope").map(\.itemId) == (acceptsRemote ? [id] : []))
        if acceptsRemote {
            #expect(item.analysisResult?.analyzedAt == remoteDate)
            #expect(item.analysisResult?.patterns.map(\.name) == ["Prismatic"])
            #expect(observer.search.search(query: "original").isEmpty)
        }

        let resultID = item.analysisResult?.persistentModelID
        await watcher.resyncFromDisk()
        #expect(observer.notificationCount == (acceptsRemote ? 1 : 0))
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
        #expect(item.analysisResult?.persistentModelID == resultID)
    }

    @Test("resync keeps local analysis when it's newer")
    @MainActor func resyncKeepsLocalAnalysisWhenNewer() async throws {
        let newerDate = Date()
        let item = MediaItem(id: "keep-local-mac-1", mediaType: .image, filename: "keep-local-mac-1.png", width: 800, height: 600)
        item.analysisResult = AnalysisResult(
            imageContext: "Local newer analysis", imageSummary: "Local", patterns: [],
            analyzedAt: newerDate, provider: "openai", model: "gpt-4o"
        )
        context.insert(item)
        context.saveOrLog()

        let olderDate = Date(timeIntervalSinceNow: -3600)
        let sidecar = IntegrationTestSupport.makeSidecar(
            id: "keep-local-mac-1",
            imageContext: "Remote older analysis",
            analyzedAt: olderDate
        )
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "keep-local-mac-1", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        #expect(item.analysisResult?.imageContext == "Local newer analysis")
        #expect(item.analysisResult?.provider == "openai")
    }

    @Test("Synced video tags refresh existing search results independently of analysis")
    @MainActor func syncedVideoTagsRefreshSearch() async throws {
        let id = "synced-video-tags"
        let item = MediaItem(id: id, mediaType: .video, filename: "\(id).mp4", width: 64, height: 64)
        context.insert(item)
        context.saveOrLog()
        try IntegrationTestSupport.createDummyMedia(id: id, ext: "mp4", in: tempRoot)
        try IntegrationTestSupport.createDummyThumbnail(id: id, in: tempRoot)
        let tags = ["keywords": ["leveling foot, threaded stud"]]
        let sidecar = SidecarMetadata(
            id: id, type: "video", width: 64, height: 64, createdAt: .now, duration: 1,
            imageContext: nil, imageSummary: nil, patterns: nil, sourceURL: nil, analyzedAt: nil,
            embeddedVideoMetadata: tags
        )
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        let observer = AnalysisSearchObserver(item: item)
        defer { observer.stop() }

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)
        #expect(observer.notificationCount == 1)
        #expect(observer.search.search(query: "threaded stud").map(\.itemId) == [id])
        #expect(item.analysisResult == nil)

        let legacy = SidecarMetadata(
            id: id, type: "video", width: 64, height: 64, createdAt: .now, duration: 1,
            imageContext: nil, imageSummary: nil, patterns: nil, sourceURL: nil, analyzedAt: nil
        )
        try IntegrationTestSupport.writeSidecarJSON(legacy, to: tempRoot)
        await watcher.resyncFromDisk()
        #expect(observer.notificationCount == 1)
        #expect(item.embeddedVideoMetadata == tags)
    }

    @Test("resync sets sourceURL when item has nil")
    @MainActor func resyncSetsSourceURLWhenNil() async throws {
        let item = MediaItem(id: "source-mac-1", mediaType: .image, filename: "source-mac-1.png", width: 800, height: 600)
        context.insert(item)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(id: "source-mac-1", sourceURL: "https://x.com/post/456")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "source-mac-1", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        #expect(item.sourceURL == "https://x.com/post/456")
    }

    @Test("resync preserves existing sourceURL")
    @MainActor func resyncPreservesExistingSourceURL() async throws {
        let item = MediaItem(id: "source-mac-2", mediaType: .image, filename: "source-mac-2.png", width: 800, height: 600)
        item.sourceURL = "https://original.com/img.png"
        context.insert(item)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(id: "source-mac-2", sourceURL: "https://different.com/img.png")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "source-mac-2", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        #expect(item.sourceURL == "https://original.com/img.png")
    }

    @Test("resync removes all spaces when sidecar has no memberships")
    @MainActor func resyncRemovesSpaceWhenNil() async throws {
        let space = Space(id: "sp-remove", name: "Remove Me", order: 0)
        context.insert(space)

        let item = MediaItem(id: "unspace-mac-1", mediaType: .image, filename: "unspace-mac-1.png", width: 800, height: 600)
        item.addSpace(space)
        context.insert(item)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(id: "unspace-mac-1", spaceId: nil)
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "unspace-mac-1", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        #expect(item.orderedSpaceIDs.isEmpty)
    }

    @Test("initialSync imports multiple memberships from spaceIds")
    @MainActor func initialSyncAssignsMultipleSpaces() async throws {
        let firstSpace = Space(id: "sp-mac-a", name: "Designs", order: 0)
        let secondSpace = Space(id: "sp-mac-b", name: "Research", order: 1)
        context.insert(firstSpace)
        context.insert(secondSpace)
        context.saveOrLog()

        let spacesFile = SidecarSpacesFile(
            spaces: [
                SidecarSpace(id: "sp-mac-a", name: "Designs", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false),
                SidecarSpace(id: "sp-mac-b", name: "Research", order: 1, createdAt: Date(), customPrompt: nil, useCustomPrompt: false)
            ],
            allSpaceGuidance: nil, useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let sidecar = IntegrationTestSupport.makeSidecar(id: "spaced-mac-many", spaceIds: ["sp-mac-b", "sp-mac-a"])
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "spaced-mac-many", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first(where: { $0.id == "spaced-mac-many" }))
        #expect(item.orderedSpaceIDs == ["sp-mac-a", "sp-mac-b"])
    }

    // MARK: - Resync: Deletion

    @Test("resyncFromDisk with missing sidecar does not reimport deleted item")
    @MainActor func resyncWithMissingSidecarDoesNotReimport() async throws {
        // Import an item
        let sidecar = IntegrationTestSupport.makeSidecar(id: "delete-mac-1")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "delete-mac-1", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        var items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1)

        // Remove the sidecar, simulating a remote delete
        try FileManager.default.removeItem(
            at: tempRoot.appendingPathComponent("metadata/delete-mac-1.json"))

        // resyncFromDisk re-evaluates all disk files — without sidecar,
        // the item won't be "found" as new. It stays in SwiftData but has
        // no matching sidecar. The Mac watcher's deletion detection requires
        // the ongoing DispatchSource path (knownSidecarIds populated).
        // Here we verify the item is NOT duplicated and no crash occurs.
        await watcher.resyncFromDisk()

        items = try context.fetch(FetchDescriptor<MediaItem>())
        // Item should still be 1 (not duplicated), or 0 if resync treats it as an orphan
        #expect(items.count <= 1)
    }

    @Test("resync deletes item when sidecar is in .trash/")
    @MainActor func resyncRemovesTrashedSidecar() async throws {
        let sidecar = IntegrationTestSupport.makeSidecar(id: "trash-mac-1")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "trash-mac-1", in: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        // `.trash/` lives inside the shared container, so a sidecar landing there was
        // trashed by some device — including iOS — and must be removed here too. A
        // local delete already removes its own record before the watcher ever sees this.
        let src = tempRoot.appendingPathComponent("metadata/trash-mac-1.json")
        let dst = tempRoot.appendingPathComponent(".trash/metadata/trash-mac-1.json")
        try FileManager.default.moveItem(at: src, to: dst)

        await watcher.resyncFromDisk()

        #expect(try context.fetch(FetchDescriptor<MediaItem>()).isEmpty)
    }

    // MARK: - Spaces Sync

    @Test("Malformed Spaces metadata preserves hidden memberships")
    @MainActor func malformedSpacesPreservesMembership() async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        let space = Space(id: "hidden", name: "Hidden", order: 0)
        space.hideFromAllMedia = true
        context.insert(space)
        try context.save()
        let id = "hidden-item"
        try IntegrationTestSupport.createDummyMedia(id: id, in: tempRoot)
        let sidecar = IntegrationTestSupport.makeSidecar(id: id, spaceIds: [space.id])
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try Data("{".utf8).write(to: tempRoot.appendingPathComponent("spaces.json"))

        await makeWatcher().initialSync(context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)
        #expect(item.spaces.contains { $0.id == "hidden" && $0.hideFromAllMedia })
    }

    @Test("syncSpaces creates spaces from spaces.json")
    @MainActor func syncSpacesCreatesFromJSON() async throws {
        let spacesFile = SidecarSpacesFile(
            spaces: [
                SidecarSpace(id: "sp-a", name: "Screenshots", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false, symbolName: "photo", isSymbolManuallySelected: true),
                SidecarSpace(id: "sp-b", name: "Designs", order: 1, createdAt: Date(), customPrompt: "Focus on layout", useCustomPrompt: true)
            ],
            allSpaceGuidance: nil, useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let spaces = try context.fetch(FetchDescriptor<Space>(sortBy: [SortDescriptor(\.order)]))
        #expect(spaces.count == 2)
        #expect(spaces[0].name == "Screenshots")
        #expect(spaces[0].symbolName == "photo")
        #expect(spaces[0].isSymbolManuallySelected)
        #expect(spaces[1].customPrompt == "Focus on layout")
    }

    @Test("syncSpaces syncs hideFromAllMedia from spaces.json")
    @MainActor func syncSpacesSyncsHideFromAllMedia() async throws {
        let spacesFile = SidecarSpacesFile(
            spaces: [
                SidecarSpace(id: "sp-hidden", name: "Private", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false, hideFromAllMedia: true),
                SidecarSpace(id: "sp-visible", name: "Public", order: 1, createdAt: Date(), customPrompt: nil, useCustomPrompt: false, hideFromAllMedia: false)
            ],
            allSpaceGuidance: nil, useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let spaces = try context.fetch(FetchDescriptor<Space>(sortBy: [SortDescriptor(\.order)]))
        #expect(spaces.count == 2)
        #expect(spaces[0].hideFromAllMedia == true)
        #expect(spaces[1].hideFromAllMedia == false)
    }

    @Test("Legacy space records do not erase an existing icon")
    @MainActor func syncSpacesPreservesExistingIconFromLegacyRecord() async throws {
        let space = Space(id: "sp-legacy-icon", name: "Before", order: 0)
        space.symbolName = "star"
        space.isSymbolManuallySelected = true
        context.insert(space)
        context.saveOrLog()

        let spacesFile = SidecarSpacesFile(
            spaces: [
                SidecarSpace(
                    id: space.id, name: "After", order: 0, createdAt: Date(),
                    customPrompt: nil, useCustomPrompt: false
                )
            ],
            allSpaceGuidance: nil,
            useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        #expect(space.name == "After")
        #expect(space.symbolName == "star")
        #expect(space.isSymbolManuallySelected)
    }

    @Test("syncSpaces deletes spaces not in spaces.json")
    @MainActor func syncSpacesDeletesRemoved() async throws {
        let keep = Space(id: "sp-keep", name: "Keep", order: 0)
        let remove = Space(id: "sp-remove-2", name: "Remove", order: 1)
        context.insert(keep)
        context.insert(remove)
        context.saveOrLog()

        let spacesFile = SidecarSpacesFile(
            spaces: [SidecarSpace(id: "sp-keep", name: "Keep", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false)],
            allSpaceGuidance: nil, useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let spaces = try context.fetch(FetchDescriptor<Space>())
        #expect(spaces.count == 1)
        #expect(spaces.first?.id == "sp-keep")
    }

    @Test("syncSpaces with empty array deletes all spaces")
    @MainActor func syncSpacesEmptyArrayDeletesAll() async throws {
        context.insert(Space(id: "sp-gone-1", name: "Gone 1", order: 0))
        context.insert(Space(id: "sp-gone-2", name: "Gone 2", order: 1))
        context.saveOrLog()

        let spacesFile = SidecarSpacesFile(spaces: [], allSpaceGuidance: nil, useAllSpaceGuidance: false)
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let spaces = try context.fetch(FetchDescriptor<Space>())
        #expect(spaces.isEmpty)
    }

    @Test("syncSpaces imports guidance — sidecarService reads correct guidance")
    @MainActor func syncSpacesImportsGuidance() async throws {
        let spacesFile = SidecarSpacesFile(
            spaces: [SidecarSpace(id: "sp-guidance", name: "G", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false)],
            allSpaceGuidance: "Focus on accessibility",
            useAllSpaceGuidance: true
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        // Verify the sidecar service reads the guidance correctly
        let readFile = sidecarService.readSpacesFile()
        #expect(readFile.allSpaceGuidance == "Focus on accessibility")
        #expect(readFile.useAllSpaceGuidance == true)

        // Verify spaces are synced into SwiftData
        let watcher = makeWatcher()
        await watcher.initialSync(context: context)

        let spaces = try context.fetch(FetchDescriptor<Space>())
        #expect(spaces.count == 1)
        #expect(spaces.first?.name == "G")
    }
}

@MainActor
final class AnalysisSearchObserver {
    let search = SearchIndexService()
    private(set) var notificationCount = 0
    private let item: MediaItem
    private var token: NSObjectProtocol?

    init(item: MediaItem) {
        self.item = item
        search.buildIndex(items: [item])
        token = NotificationCenter.default.addObserver(forName: .searchIndexItemChanged, object: nil, queue: nil) { [weak self] notification in
            let id = notification.userInfo?["itemId"] as? String
            MainActor.assumeIsolated {
                guard let self, id == self.item.id else { return }
                self.notificationCount += 1
                self.search.addToIndex(item: self.item)
            }
        }
    }

    func stop() {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}
