import Foundation
import Testing
import SwiftData
@testable import Snapwell

/// Integration tests for iOS SyncService: sidecar files on disk → SwiftData state.
/// Every test uses its own unique temp directory — safe for parallel execution.
@Suite(.tags(.integration, .sync))
struct SyncServiceIntegrationTests {
    let tempRoot: URL
    let container: ModelContainer
    let context: ModelContext

    init() throws {
        tempRoot = try IntegrationTestSupport.makeTempRoot()
        container = try TestContainer.create()
        context = ModelContext(container)
    }

    @Test("An unchanged sync leaves the search revision intact")
    @MainActor func unchangedSyncKeepsSearchRevision() async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        let service = SyncService(isUsingiCloud: false)
        let id = "warm-sync"
        try IntegrationTestSupport.createDummyMedia(id: id, in: tempRoot)
        try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: id), to: tempRoot)

        #expect(await service.sync(rootURL: tempRoot, context: context) == 0)
        let importedRevision = service.searchRevision
        #expect(importedRevision > 0)

        #expect(await service.sync(rootURL: tempRoot, context: context) == 0)
        #expect(service.searchRevision == importedRevision)

        try FileManager.default.removeItem(at: tempRoot.appendingPathComponent("metadata/\(id).json"))
        #expect(await service.sync(rootURL: tempRoot, context: context) == 0)
        #expect(service.searchRevision > importedRevision)
    }

    @Test("A link removed on another device is removed here, and a missing one changes nothing")
    @MainActor func syncsRemovedLink() async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        let id = "linked"
        let url = tempRoot.appendingPathComponent("metadata/\(id).json")
        func save(link: String?, removed: String? = nil) throws {
            try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: id), to: tempRoot)
            var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            raw["sourceURL"] = link
            raw["removedSourceURL"] = removed
            try JSONSerialization.data(withJSONObject: raw).write(to: url)
        }
        try IntegrationTestSupport.createDummyMedia(id: id, in: tempRoot)
        try save(link: "https://example.com/a")
        let service = SyncService(isUsingiCloud: false)
        #expect(await service.sync(rootURL: tempRoot, context: context) == 0)
        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)

        let (a, b) = ("https://example.com/a", "https://example.com/b")
        for (link, removed, expected) in [
            (nil, nil, a), (nil, b, a), (nil, a, nil), (a, nil, a), (b, a, b),
        ] as [(String?, String?, String?)] {
            try save(link: link, removed: removed)
            #expect(await service.sync(rootURL: tempRoot, context: context) == 0)
            #expect(item.sourceURL == expected)
        }
    }

    @Test("An unavailable folder preserves the local index and sync can retry", arguments: ["", "images", "metadata"])
    @MainActor func syncPreservesIndexWhenFolderIsMissing(directory: String) async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        let id = "library-recovery"
        let spaceId = "recovery-space"
        let space = SidecarSpace(
            id: spaceId, name: "References", order: 0, createdAt: .now,
            customPrompt: nil, useCustomPrompt: false
        )
        try IntegrationTestSupport.writeLegacySpacesJSON([space], to: tempRoot)
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: id, spaceIds: [spaceId]), to: tempRoot
        )
        try IntegrationTestSupport.createDummyMedia(id: id, in: tempRoot)
        let service = SyncService(isUsingiCloud: false)
        #expect(await service.sync(rootURL: tempRoot, context: context) == 0)
        #expect(try context.fetch(FetchDescriptor<MediaItem>()).first?.orderedSpaceIDs == [spaceId])

        let folder = directory.isEmpty ? tempRoot : tempRoot.appendingPathComponent(directory)
        let moved = folder.appendingPathExtension("unavailable")
        defer { IntegrationTestSupport.cleanup(moved) }
        try FileManager.default.moveItem(at: folder, to: moved)

        // Even a readable spaces.json must not reconcile the index during a failed scan.
        if !directory.isEmpty {
            try IntegrationTestSupport.writeLegacySpacesJSON([], to: tempRoot)
        }
        let retryService = SyncService(isUsingiCloud: false)
        #expect(await retryService.sync(rootURL: tempRoot, context: context) == nil)
        #expect(try context.fetch(FetchDescriptor<MediaItem>()).first?.orderedSpaceIDs == [spaceId])
        #expect(try context.fetchCount(FetchDescriptor<Space>()) == 1)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        try FileManager.default.moveItem(at: moved, to: folder)
        try IntegrationTestSupport.writeLegacySpacesJSON([space], to: tempRoot)
        #expect(await retryService.sync(rootURL: tempRoot, context: context) == 0)
        #expect(try context.fetch(FetchDescriptor<MediaItem>()).map(\.id) == [id])
        #expect(try context.fetchCount(FetchDescriptor<Space>()) == 1)
    }

    @Test("A new library can load before its first import, including a space-only library")
    @MainActor func syncUninitializedMediaDirectories() async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        let root = tempRoot.appendingPathComponent("new-library")
        let service = SyncService(isUsingiCloud: false)
        #expect(await service.sync(rootURL: root, context: context) == 0)

        let space = Space(id: "space-only", name: "References", order: 0)
        SidecarWriteService.upsertSpace(space, rootURL: root)
        #expect(await service.sync(rootURL: root, context: context) == 0)
        #expect(try context.fetch(FetchDescriptor<Space>()).map(\.id) == [space.id])
    }


    // MARK: - New Item Import

    @Test("Sidecar + media file creates MediaItem with correct fields")
    @MainActor func syncImportsNewItemFromSidecar() async throws {
        let sidecar = IntegrationTestSupport.makeSidecar(id: "test-1", width: 1920, height: 1080)
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "test-1", in: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.id == "test-1")
        #expect(item.width == 1920)
        #expect(item.height == 1080)
        #expect(item.mediaType == .image)
        #expect(item.filename == "test-1.png")
    }

    @Test("Sidecar without media file is skipped (orphan guard)")
    @MainActor func syncSkipsSidecarWithNoMediaFile() async throws {
        let sidecar = IntegrationTestSupport.makeSidecar(id: "orphan-1")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        // No media file created

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.isEmpty)
    }

    @Test("iCloud sidecars without an original are reported separately from pending downloads")
    @MainActor func syncReportsMissingMedia() async throws {
        defer { IntegrationTestSupport.cleanup(tempRoot) }
        try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: "left-over"), to: tempRoot)
        try IntegrationTestSupport.writeSidecarPlaceholder(id: "pending", to: tempRoot)
        let service = SyncService(isUsingiCloud: true, downloadRequester: SpyDownloadRequester())

        #expect(await service.sync(rootURL: tempRoot, context: context) == 2)
        #expect(service.missingMediaIDs == ["left-over"])
    }

    @Test("Sync honors independent preview and original retention", arguments: [false, true], [false, true])
    @MainActor func syncImportsMediaPlaceholder(keepOriginals: Bool, keepPreviews: Bool) async throws {
        let sidecar = IntegrationTestSupport.makeSidecar(id: "placeholder-media")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.writeMediaPlaceholder(id: "placeholder-media", ext: "webp", to: tempRoot)
        let thumbnail = tempRoot.appendingPathComponent("thumbnails/offscreen.jpg")
        try Data().write(to: ICloudFile.placeholderURL(for: thumbnail))
        let spy = SpyDownloadRequester()

        let service = SyncService(isUsingiCloud: true, downloadRequester: spy, keepsThumbnails: { keepPreviews }, keepsOriginals: { keepOriginals })
        let skipped = await service.sync(rootURL: tempRoot, context: context)

        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.filename == "placeholder-media.webp")
        #expect(skipped == (keepOriginals ? 1 : 0) + (keepPreviews ? 1 : 0))
        let original = tempRoot.appendingPathComponent("images/placeholder-media.webp").standardizedFileURL
        let expected = (keepPreviews ? [thumbnail.standardizedFileURL] : []) + (keepOriginals ? [original] : [])
        #expect(spy.requestedURLs == expected)
    }

    @Test("Sidecar placeholder is requested and imports after materialization")
    @MainActor func syncRetriesSidecarPlaceholder() async throws {
        try IntegrationTestSupport.writeSidecarPlaceholder(id: "placeholder-sidecar", to: tempRoot)
        let spy = SpyDownloadRequester()
        let service = SyncService(isUsingiCloud: true, downloadRequester: spy)

        #expect(await service.sync(rootURL: tempRoot, context: context) == 1)
        #expect(try context.fetch(FetchDescriptor<MediaItem>()).isEmpty)
        #expect(spy.requestedURLs.contains(
            tempRoot.appendingPathComponent("metadata/placeholder-sidecar.json").standardizedFileURL
        ))

        try FileManager.default.removeItem(
            at: tempRoot.appendingPathComponent("metadata/.placeholder-sidecar.json.icloud")
        )
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "placeholder-sidecar"),
            to: tempRoot
        )
        try IntegrationTestSupport.createDummyMedia(id: "placeholder-sidecar", ext: "gif", in: tempRoot)
        _ = await service.sync(rootURL: tempRoot, context: context)

        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.filename == "placeholder-sidecar.gif")
    }

    @Test(
        "Media extensions are resolved from the shared container scan",
        arguments: ["heic", "webp", "gif", "m4v", "mov"]
    )
    @MainActor func syncResolvesMediaExtension(ext: String) async throws {
        let id = "disk-extension-\(ext)"
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: id, type: ["m4v", "mov"].contains(ext) ? "video" : "image"),
            to: tempRoot
        )
        try IntegrationTestSupport.createDummyMedia(id: id, ext: ext, in: tempRoot)

        _ = await SyncService().sync(rootURL: tempRoot, context: context)

        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.filename == "\(id).\(ext)")
    }

    @Test("Sidecar with analysis fields creates AnalysisResult")
    @MainActor func syncImportsAnalysisResult() async throws {
        let sidecar = IntegrationTestSupport.makeSidecar(
            id: "analyzed-1",
            imageContext: "A dashboard showing metrics",
            imageSummary: "Metrics dashboard",
            patterns: [SidecarPattern(name: "dashboard", confidence: 0.95)],
            analyzedAt: Date()
        )
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "analyzed-1", in: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)
        let result = try #require(item.analysisResult)
        #expect(result.imageContext == "A dashboard showing metrics")
        #expect(result.imageSummary == "Metrics dashboard")
        #expect(result.patterns.count == 1)
        #expect(result.patterns.first?.name == "dashboard")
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

        await SyncService().sync(rootURL: tempRoot, context: context)

        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.analysisResult?.moments == moments)
        #expect(item.matchingMoments("checkout").map(\.seconds) == [4])
    }

    @Test("Sidecar with spaceIds assigns Spaces to new item")
    @MainActor func syncAssignsSpaceToNewItem() async throws {
        let space = Space(id: "sp-1", name: "Screenshots", order: 0)
        context.insert(space)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(id: "spaced-1", spaceIds: ["sp-1"])
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "spaced-1", in: tempRoot)

        // Write spaces.json so syncSpaces creates the space
        let spacesFile = SidecarSpacesFile(
            spaces: [SidecarSpace(id: "sp-1", name: "Screenshots", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false)],
            allSpaceGuidance: nil,
            useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first)
        #expect(item.belongs(to: "sp-1"))
    }

    // MARK: - Update Existing Items

    @Test("Updates space assignment on existing item")
    @MainActor func syncUpdatesSpaceOnExistingItem() async throws {
        // Create existing item with no space
        let item = MediaItem(id: "update-1", mediaType: .image, filename: "update-1.png", width: 800, height: 600)
        context.insert(item)

        let space = Space(id: "sp-2", name: "Designs", order: 1)
        context.insert(space)
        context.saveOrLog()

        // Write sidecar assigning it to space
        let sidecar = IntegrationTestSupport.makeSidecar(id: "update-1", spaceIds: ["sp-2"])
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "update-1", in: tempRoot)

        let spacesFile = SidecarSpacesFile(
            spaces: [SidecarSpace(id: "sp-2", name: "Designs", order: 1, createdAt: Date(), customPrompt: nil, useCustomPrompt: false)],
            allSpaceGuidance: nil,
            useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        #expect(item.belongs(to: "sp-2"))
    }

    @Test("Removes all spaces when sidecar has no memberships")
    @MainActor func syncRemovesSpaceWhenSidecarHasNilSpaceId() async throws {
        let space = Space(id: "sp-3", name: "Old Space", order: 0)
        context.insert(space)

        let item = MediaItem(id: "unspace-1", mediaType: .image, filename: "unspace-1.png", width: 800, height: 600)
        item.addSpace(space)
        context.insert(item)
        context.saveOrLog()

        // Sidecar with no memberships
        let sidecar = IntegrationTestSupport.makeSidecar(id: "unspace-1", spaceId: nil)
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "unspace-1", in: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        #expect(item.orderedSpaceIDs.isEmpty)
    }

    @Test("Sidecar with multiple spaceIds assigns all memberships")
    @MainActor func syncAssignsMultipleSpacesToItem() async throws {
        let firstSpace = Space(id: "sp-a", name: "Screenshots", order: 0)
        let secondSpace = Space(id: "sp-b", name: "Inspiration", order: 1)
        context.insert(firstSpace)
        context.insert(secondSpace)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(id: "multi-space-1", spaceIds: ["sp-b", "sp-a"])
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "multi-space-1", in: tempRoot)

        let spacesFile = SidecarSpacesFile(
            spaces: [
                SidecarSpace(id: "sp-a", name: "Screenshots", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false, symbolName: "photo", isSymbolManuallySelected: true),
                SidecarSpace(id: "sp-b", name: "Inspiration", order: 1, createdAt: Date(), customPrompt: nil, useCustomPrompt: false)
            ],
            allSpaceGuidance: nil,
            useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let item = try #require(try context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.orderedSpaceIDs == ["sp-a", "sp-b"])
    }

    @Test("Updates analysis when remote is newer")
    @MainActor func syncUpdatesAnalysisWhenRemoteIsNewer() async throws {
        let oldDate = Date(timeIntervalSinceNow: -3600) // 1 hour ago
        let newDate = Date()

        let item = MediaItem(id: "analysis-update-1", mediaType: .image, filename: "analysis-update-1.png", width: 800, height: 600)
        item.analysisResult = AnalysisResult(
            imageContext: "Old analysis",
            imageSummary: "Old summary",
            patterns: [],
            analyzedAt: oldDate,
            provider: "synced",
            model: "old"
        )
        context.insert(item)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(
            id: "analysis-update-1",
            imageContext: "New analysis from Mac",
            imageSummary: "New summary",
            patterns: [SidecarPattern(name: "updated", confidence: 0.9)],
            analyzedAt: newDate
        )
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "analysis-update-1", in: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        #expect(item.analysisResult?.imageContext == "New analysis from Mac")
        #expect(item.analysisResult?.patterns.count == 1)
    }

    @Test("Successful remote analysis clears stale local analysis error")
    @MainActor func syncClearsStaleErrorWhenRemoteAnalysisSucceeds() async throws {
        let analysisDate = Date()
        let item = MediaItem(id: "analysis-retry-sync", mediaType: .image, filename: "analysis-retry-sync.png", width: 800, height: 600)
        item.analysisResult = AnalysisResult(
            imageContext: "Analysis completed on Mac",
            imageSummary: "Successful retry",
            patterns: [],
            analyzedAt: analysisDate,
            provider: "synced",
            model: "icloud-sync"
        )
        item.analysisError = "Analysis failed on this device"
        context.insert(item)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(
            id: item.id,
            imageContext: "Analysis completed on Mac",
            imageSummary: "Successful retry",
            analyzedAt: analysisDate
        )
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: item.id, in: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        #expect(item.analysisResult?.imageContext == "Analysis completed on Mac")
        #expect(item.analysisError == nil)
    }

    @Test("Scenes without a description keep the error that says why", arguments: [true, false])
    @MainActor func syncKeepsErrorWithoutDescription(alreadySynced: Bool) async throws {
        let analysisDate = Date()
        let moments = [VideoMoment(seconds: 0, title: "Scene 1", detail: "", keywords: "")]
        let item = MediaItem(id: "undescribed", mediaType: .video, filename: "undescribed.mov", width: 800, height: 600, duration: 20)
        if alreadySynced {
            item.analysisResult = AnalysisResult(imageContext: "", imageSummary: "Scene 1", patterns: [], moments: moments,
                                                 analyzedAt: analysisDate, provider: "synced", model: "icloud-sync")
        }
        item.analysisError = "You appear to be offline."
        context.insert(item)
        context.saveOrLog()
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: item.id, type: "video", imageContext: "", moments: moments,
                                               imageSummary: "Scene 1", analyzedAt: analysisDate, duration: 20),
            to: tempRoot
        )
        try IntegrationTestSupport.createDummyMedia(id: item.id, ext: "mov", in: tempRoot)

        await SyncService().sync(rootURL: tempRoot, context: context)

        #expect(item.analysisError == "You appear to be offline.")
        #expect(item.analysisResult?.moments == moments)
        #expect(!item.awaitsDescription)
    }

    @Test("Keeps local analysis when it's newer than remote")
    @MainActor func syncKeepsLocalAnalysisWhenNewer() async throws {
        let newerDate = Date()
        let olderDate = Date(timeIntervalSinceNow: -3600)

        let item = MediaItem(id: "keep-local-1", mediaType: .image, filename: "keep-local-1.png", width: 800, height: 600)
        item.analysisResult = AnalysisResult(
            imageContext: "Local analysis (newer)",
            imageSummary: "Local summary",
            patterns: [],
            analyzedAt: newerDate,
            provider: "openai",
            model: "gpt-4o"
        )
        context.insert(item)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(
            id: "keep-local-1",
            imageContext: "Remote analysis (older)",
            imageSummary: "Remote summary",
            analyzedAt: olderDate
        )
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "keep-local-1", in: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        #expect(item.analysisResult?.imageContext == "Local analysis (newer)")
        #expect(item.analysisResult?.provider == "openai")
    }

    @Test("Sets sourceURL when item has nil")
    @MainActor func syncSetsSourceURLWhenNil() async throws {
        let item = MediaItem(id: "source-1", mediaType: .image, filename: "source-1.png", width: 800, height: 600)
        context.insert(item)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(id: "source-1", sourceURL: "https://x.com/user/status/123")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "source-1", in: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        #expect(item.sourceURL == "https://x.com/user/status/123")
    }

    @Test("Preserves existing sourceURL even when sidecar has different one")
    @MainActor func syncPreservesExistingSourceURL() async throws {
        let item = MediaItem(id: "source-2", mediaType: .image, filename: "source-2.png", width: 800, height: 600)
        item.sourceURL = "https://original.com/image.png"
        context.insert(item)
        context.saveOrLog()

        let sidecar = IntegrationTestSupport.makeSidecar(id: "source-2", sourceURL: "https://different.com/image.png")
        try IntegrationTestSupport.writeSidecarJSON(sidecar, to: tempRoot)
        try IntegrationTestSupport.createDummyMedia(id: "source-2", in: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        #expect(item.sourceURL == "https://original.com/image.png")
    }

    // MARK: - Deletion

    @Test("Deletes orphaned SwiftData items when sidecar is missing")
    @MainActor func syncDeletesOrphanedItems() async throws {
        let item = MediaItem(id: "orphan-db-1", mediaType: .image, filename: "orphan-db-1.png", width: 800, height: 600)
        context.insert(item)
        context.saveOrLog()

        // Don't write any sidecar — item should be removed as orphaned

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.isEmpty)
    }

    // MARK: - Spaces

    @Test("Imports spaces from spaces.json")
    @MainActor func syncImportsSpacesFromJSON() async throws {
        let spacesFile = SidecarSpacesFile(
            spaces: [
                SidecarSpace(id: "sp-a", name: "Screenshots", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false, symbolName: "photo", isSymbolManuallySelected: true),
                SidecarSpace(id: "sp-b", name: "Designs", order: 1, createdAt: Date(), customPrompt: "Focus on layout", useCustomPrompt: true)
            ],
            allSpaceGuidance: nil,
            useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let spaces = try context.fetch(FetchDescriptor<Space>(sortBy: [SortDescriptor(\.order)]))
        #expect(spaces.count == 2)
        #expect(spaces[0].name == "Screenshots")
        #expect(spaces[0].symbolName == "photo")
        #expect(spaces[0].isSymbolManuallySelected)
        #expect(spaces[1].name == "Designs")
        #expect(spaces[1].customPrompt == "Focus on layout")
        #expect(spaces[1].useCustomPrompt == true)
    }

    @Test("Deletes spaces not present in spaces.json")
    @MainActor func syncDeletesRemovedSpaces() async throws {
        let keep = Space(id: "sp-keep", name: "Keep Me", order: 0)
        let remove = Space(id: "sp-remove", name: "Remove Me", order: 1)
        context.insert(keep)
        context.insert(remove)
        context.saveOrLog()

        let spacesFile = SidecarSpacesFile(
            spaces: [SidecarSpace(id: "sp-keep", name: "Keep Me", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false)],
            allSpaceGuidance: nil,
            useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let spaces = try context.fetch(FetchDescriptor<Space>())
        #expect(spaces.count == 1)
        #expect(spaces.first?.id == "sp-keep")
    }

    @Test("Legacy space records do not erase an existing icon")
    @MainActor func legacySpacePreservesExistingIcon() async throws {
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

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        #expect(space.name == "After")
        #expect(space.symbolName == "star")
        #expect(space.isSymbolManuallySelected)
    }

    @Test("Imports all-space guidance from spaces.json to UserDefaults")
    @MainActor func syncImportsGuidanceFromSpacesJSON() async throws {
        defer {
            UserDefaults.standard.removeObject(forKey: "allSpacePrompt")
            UserDefaults.standard.removeObject(forKey: "useAllSpacePrompt")
        }

        let spacesFile = SidecarSpacesFile(
            spaces: [],
            allSpaceGuidance: "Focus on accessibility patterns",
            useAllSpaceGuidance: true
        )
        try IntegrationTestSupport.writeSpacesJSON(spacesFile, to: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        #expect(UserDefaults.standard.string(forKey: "allSpacePrompt") == "Focus on accessibility patterns")
        #expect(UserDefaults.standard.bool(forKey: "useAllSpacePrompt") == true)
    }

    @Test("Handles legacy bare-array spaces.json format")
    @MainActor func syncHandlesLegacyBareArrayFormat() async throws {
        let spaces = [
            SidecarSpace(id: "legacy-1", name: "Legacy Space", order: 0, createdAt: Date(), customPrompt: nil, useCustomPrompt: false)
        ]
        try IntegrationTestSupport.writeLegacySpacesJSON(spaces, to: tempRoot)

        let service = SyncService()
        await service.sync(rootURL: tempRoot, context: context)

        let result = try context.fetch(FetchDescriptor<Space>())
        #expect(result.count == 1)
        #expect(result.first?.name == "Legacy Space")
    }
}
