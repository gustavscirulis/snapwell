import Foundation
import SwiftData
import Testing
@testable import Snapwell

@Suite(.tags(.integration, .sync))
struct SyncWatcherPlaceholderTests {
    @Test("A sidecar seen before its media is retried")
    @MainActor func sidecarBeforeMediaIsRetried() async throws {
        let fixture = try Fixture(isUsingiCloud: false)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "late-media"),
            to: fixture.root
        )

        await fixture.watcher.initialSync(context: fixture.context)
        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).isEmpty)

        try IntegrationTestSupport.createDummyMedia(id: "late-media", in: fixture.root)
        await fixture.watcher.initialSync(context: fixture.context)

        let items = try fixture.context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.map(\.id) == ["late-media"])
    }

    @Test("A media placeholder imports without downloading the original on launch or focus")
    @MainActor func mediaPlaceholderStillImports() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "media-placeholder"),
            to: fixture.root
        )
        try IntegrationTestSupport.writeMediaPlaceholder(
            id: "media-placeholder",
            ext: "png",
            to: fixture.root
        )
        try IntegrationTestSupport.createDummyThumbnail(id: "media-placeholder", in: fixture.root)

        await fixture.watcher.initialSync(context: fixture.context)

        let item = try #require(try fixture.context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.filename == "media-placeholder.png")
        #expect(fixture.spy.requestedURLs.isEmpty)

        await fixture.watcher.resyncFromDisk()

        #expect(try fixture.context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
        #expect(fixture.spy.requestedURLs.isEmpty)
    }

    @Test("Keep files downloaded requests originals from background sync")
    @MainActor func keepFilesLocalDownloadsMedia() async throws {
        let fixture = try Fixture(isUsingiCloud: true, keepFilesLocal: true)
        defer { fixture.cleanup() }
        await fixture.watcher.initialSync(context: fixture.context)

        let id = "offline-copy"
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: id, type: "video"), to: fixture.root
        )
        try IntegrationTestSupport.writeMediaPlaceholder(id: id, ext: "mp4", to: fixture.root)

        await fixture.watcher.syncMetadata()

        let url = fixture.storage.mediaURL(filename: "\(id).mp4")
        #expect(fixture.spy.requestedURLs == [url.standardizedFileURL])
        #expect(try fixture.context.fetchCount(FetchDescriptor<MediaItem>()) == 1)

        await fixture.watcher.syncMetadata()

        #expect(fixture.spy.requestedURLs == [url.standardizedFileURL, url.standardizedFileURL])
    }

    @Test("Launch and foreground sync request thumbnails across the whole library")
    @MainActor func syncPrefetchesLibraryThumbnails() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        let first = fixture.storage.thumbnailURL(id: "offscreen-1")
        let second = fixture.storage.thumbnailURL(id: "offscreen-2")
        try Data().write(to: ICloudFile.placeholderURL(for: first))
        try Data().write(to: ICloudFile.placeholderURL(for: second))
        try IntegrationTestSupport.writeMediaPlaceholder(id: "offscreen-1", ext: "png", to: fixture.root)
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "offscreen-1"), to: fixture.root
        )

        await fixture.watcher.initialSync(context: fixture.context)

        #expect(Set(fixture.spy.requestedURLs) == Set([first, second].map(\.standardizedFileURL)))

        let later = fixture.storage.thumbnailURL(id: "arrived-while-inactive")
        try Data().write(to: ICloudFile.placeholderURL(for: later))
        await fixture.watcher.resyncFromDisk()

        #expect(Set(fixture.spy.requestedURLs) == Set([first, second, later].map(\.standardizedFileURL)))
        #expect(try fixture.context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
    }

    @Test("A thumbnail arriving while the Mac app is open is requested")
    @MainActor func watcherPrefetchesLateThumbnail() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        await fixture.watcher.initialSync(context: fixture.context)
        let thumbnails = ["before-watch", "late"].map(fixture.storage.thumbnailURL(id:))
        for (index, thumbnailURL) in thumbnails.enumerated() {
            try Data().write(to: ICloudFile.placeholderURL(for: thumbnailURL), options: .atomic)
            if index == 0 { fixture.watcher.startWatching(context: fixture.context) }
            let deadline = ContinuousClock.now + .seconds(5)
            while !fixture.spy.requestedURLs.contains(thumbnailURL.standardizedFileURL),
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        #expect(Set(fixture.spy.requestedURLs) == Set(thumbnails.map(\.standardizedFileURL)))

        let availability = AsyncStream<Set<String>>.makeStream()
        let token = NotificationCenter.default.addObserver(forName: .thumbnailsRegenerated, object: nil, queue: nil) {
            if let ids = $0.object as? Set<String>, ids.contains("late") {
                availability.continuation.yield(ids)
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let lateThumbnail = fixture.storage.thumbnailURL(id: "late")
        try Data().write(to: lateThumbnail, options: .atomic)
        try FileManager.default.removeItem(at: ICloudFile.placeholderURL(for: lateThumbnail))
        await fixture.watcher.resyncFromDisk()

        availability.continuation.finish()
        var updates = availability.stream.makeAsyncIterator()
        #expect(await updates.next() == ["late"])
    }

    @Test("An online-only original is only requested for fullscreen when file retention is off")
    @MainActor func onlyFullscreenRequestsOriginal() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        let id = "online-only"
        let filename = "\(id).png"
        try IntegrationTestSupport.writeMediaPlaceholder(id: id, ext: "png", to: fixture.root)
        let url = fixture.storage.mediaURL(filename: filename)

        #expect(await fixture.storage.localMediaURL(filename: filename, timeout: .zero, downloadRequester: fixture.spy) == nil)
        #expect(throws: MediaStorageService.TrashError.onlineOnlyOriginal) {
            try fixture.storage.moveToTrash(filename: filename, id: id)
        }
        #expect(fixture.spy.requestedURLs.isEmpty)

        _ = await fixture.storage.localMediaURL(
            filename: filename, access: .fullscreen, timeout: .zero, downloadRequester: fixture.spy
        )
        #expect(fixture.spy.requestedURLs == [url.standardizedFileURL])
    }

    @Test("An on-demand download makes an online-only item available for analysis")
    @MainActor func onDemandDownloadMakesMediaAvailable() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        let id = "on-demand"
        let filename = "\(id).png"
        let canonicalURL = fixture.storage.mediaURL(filename: filename)
        try IntegrationTestSupport.writeSidecarJSON(IntegrationTestSupport.makeSidecar(id: id), to: fixture.root)
        try IntegrationTestSupport.writeMediaPlaceholder(id: id, ext: "png", to: fixture.root)
        try IntegrationTestSupport.createDummyThumbnail(id: id, in: fixture.root)
        var readyForAnalysis: [String] = []
        fixture.watcher.onNewUnanalyzedItems = { readyForAnalysis += $0 }

        await fixture.watcher.initialSync(context: fixture.context)
        fixture.watcher.startWatching(context: fixture.context)
        await fixture.watcher.syncMetadata()

        #expect(fixture.spy.requestedURLs.isEmpty)
        #expect(readyForAnalysis.isEmpty)

        let spy = fixture.spy
        let requester = DownloadRequester(request: { url in
            spy.requestDownload(for: url)
            try? FileManager.default.moveItem(at: ICloudFile.placeholderURL(for: url), to: url)
        })
        let localURL = await fixture.storage.localMediaURL(
            filename: filename, access: .fullscreen, downloadRequester: requester
        )

        #expect(localURL == canonicalURL)
        #expect(fixture.spy.requestedURLs == [canonicalURL.standardizedFileURL])

        let deadline = ContinuousClock.now + .seconds(5)
        while readyForAnalysis.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(readyForAnalysis == [id])

        await fixture.watcher.syncMetadata()

        #expect(readyForAnalysis == [id])
        #expect(try fixture.context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
    }

    @Test("An unfinished original download times out without returning a file")
    @MainActor func originalDownloadTimesOut() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeMediaPlaceholder(id: "waiting", ext: "mov", to: fixture.root)
        let url = fixture.storage.mediaURL(filename: "waiting.mov")

        let localURL = await fixture.storage.localMediaURL(
            filename: "waiting.mov", access: .fullscreen, timeout: .zero, downloadRequester: fixture.spy
        )

        #expect(localURL == nil)
        #expect(fixture.spy.requestedURLs == [url.standardizedFileURL])
    }

    @Test("Thumbnail browsing requests previews but leaves originals online")
    @MainActor func thumbnailBrowsingOnlyDownloadsPreviews() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        let id = "preview"
        let filename = "\(id).mov"
        let cache = ImageCacheService(storage: fixture.storage, downloadRequester: fixture.spy)
        try IntegrationTestSupport.writeMediaPlaceholder(id: id, ext: "mov", to: fixture.root)

        guard case .onlineOnly = await cache.loadThumbnailState(id: id, filename: filename) else {
            Issue.record("Expected an online-only original with no preview")
            return
        }
        #expect(fixture.spy.requestedURLs.isEmpty)

        let thumbnailURL = fixture.storage.thumbnailURL(id: id)
        try Data().write(to: ICloudFile.placeholderURL(for: thumbnailURL))

        #expect(await cache.loadLocalThumbnail(id: id, filename: filename) == nil)
        #expect(fixture.spy.requestedURLs.isEmpty)

        guard case .downloading = await cache.loadThumbnailState(id: id, filename: filename) else {
            Issue.record("Expected the remote preview to download")
            return
        }
        #expect(fixture.spy.requestedURLs == [thumbnailURL.standardizedFileURL])
    }

    @Test("Detail can show a downloaded thumbnail while its original is still online")
    @MainActor func detailPreviewArrivesBeforeOriginal() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        let id = "detail-preview"
        let filename = "\(id).png"
        let thumbnailURL = fixture.storage.thumbnailURL(id: id)
        try Data().write(to: ICloudFile.placeholderURL(for: thumbnailURL))
        try IntegrationTestSupport.writeMediaPlaceholder(id: id, ext: "png", to: fixture.root)

        let bytes = try AutomationFixtures.imageData(red: 220, green: 85, blue: 40).jpeg
        let spy = fixture.spy
        let cache = ImageCacheService(storage: fixture.storage, downloadRequester: DownloadRequester(request: { url in
            spy.requestDownload(for: url)
            try? bytes.write(to: url, options: .atomic)
        }))

        guard case .loaded = await cache.waitForThumbnail(
            id: id, filename: filename, timeout: .milliseconds(300), pollInterval: .milliseconds(100)
        ) else {
            Issue.record("Expected the thumbnail to load during its head start")
            return
        }
        #expect(spy.requestedURLs == [thumbnailURL.standardizedFileURL])
        #expect(fixture.storage.mediaDownloadState(filename: filename) == .downloading)
    }

    @Test("A slow preview leaves the original eligible to download")
    @MainActor func slowPreviewDoesNotBlockOriginal() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        let id = "slow-preview"
        let filename = "\(id).png"
        let thumbnailURL = fixture.storage.thumbnailURL(id: id)
        try Data().write(to: ICloudFile.placeholderURL(for: thumbnailURL))
        try IntegrationTestSupport.writeMediaPlaceholder(id: id, ext: "png", to: fixture.root)
        let cache = ImageCacheService(storage: fixture.storage, downloadRequester: fixture.spy)

        guard case .downloading = await cache.waitForThumbnail(id: id, filename: filename, timeout: .zero) else {
            Issue.record("Expected a pending thumbnail at the end of the preview wait")
            return
        }
        let originalURL = await fixture.storage.localMediaURL(
            filename: filename, access: .fullscreen, timeout: .zero, downloadRequester: fixture.spy
        )

        #expect(originalURL == nil)
        #expect(fixture.spy.requestedURLs == [
            thumbnailURL.standardizedFileURL,
            fixture.storage.mediaURL(filename: filename).standardizedFileURL,
        ])
    }

    @Test("A sidecar placeholder stays pending until it materializes")
    @MainActor func sidecarPlaceholderIsNotMarkedKnown() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeSidecarPlaceholder(id: "sidecar-placeholder", to: fixture.root)

        await fixture.watcher.initialSync(context: fixture.context)
        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).isEmpty)
        #expect(fixture.spy.requestedURLs.contains(
            fixture.storage.metadataDir.appendingPathComponent("sidecar-placeholder.json").standardizedFileURL
        ))

        try FileManager.default.removeItem(
            at: fixture.storage.metadataDir.appendingPathComponent(".sidecar-placeholder.json.icloud")
        )
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "sidecar-placeholder"),
            to: fixture.root
        )
        try IntegrationTestSupport.createDummyMedia(id: "sidecar-placeholder", in: fixture.root)
        await fixture.watcher.initialSync(context: fixture.context)

        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).count == 1)
    }

    @Test(
        "Media extension is resolved from disk",
        arguments: ["heic", "webp", "gif", "m4v", "mov"]
    )
    @MainActor func mediaExtensionResolvedFromDisk(ext: String) async throws {
        let fixture = try Fixture(isUsingiCloud: false)
        defer { fixture.cleanup() }
        let id = "extension-\(ext)"
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: id, type: ["m4v", "mov"].contains(ext) ? "video" : "image"),
            to: fixture.root
        )
        try IntegrationTestSupport.createDummyMedia(id: id, ext: ext, in: fixture.root)

        await fixture.watcher.initialSync(context: fixture.context)

        let item = try #require(try fixture.context.fetch(FetchDescriptor<MediaItem>()).first)
        #expect(item.filename == "\(id).\(ext)")
    }

    @Test("resyncFromDisk imports newly arrived spaces")
    @MainActor func resyncPicksUpNewSpace() async throws {
        let fixture = try Fixture(isUsingiCloud: false)
        defer { fixture.cleanup() }
        await fixture.watcher.initialSync(context: fixture.context)

        let spaces = SidecarSpacesFile(
            spaces: [SidecarSpace(
                id: "late-space",
                name: "Late Space",
                order: 0,
                createdAt: .now,
                customPrompt: nil,
                useCustomPrompt: false
            )],
            allSpaceGuidance: nil,
            useAllSpaceGuidance: false
        )
        try IntegrationTestSupport.writeSpacesJSON(spaces, to: fixture.root)

        await fixture.watcher.resyncFromDisk()

        #expect(try fixture.context.fetch(FetchDescriptor<Space>()).map(\.id) == ["late-space"])
    }

    @Test("A spaces placeholder preserves existing spaces and requests the index")
    @MainActor func spacesPlaceholderDoesNotDeleteExistingSpaces() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        fixture.context.insert(Space(id: "existing-space", name: "Existing", order: 0))
        fixture.context.saveOrLog()
        try Data().write(to: fixture.root.appendingPathComponent(".spaces.json.icloud"))

        await fixture.watcher.initialSync(context: fixture.context)

        #expect(try fixture.context.fetch(FetchDescriptor<Space>()).map(\.id) == ["existing-space"])
        #expect(fixture.spy.requestedURLs.contains(
            fixture.root.appendingPathComponent("spaces.json").standardizedFileURL
        ))
    }

    @Test("endLocalChange does not mark pending sidecars as known")
    @MainActor func endLocalChangeDoesNotSwallowPendingIds() async throws {
        let fixture = try Fixture(isUsingiCloud: false)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "pending-local-change"),
            to: fixture.root
        )
        await fixture.watcher.initialSync(context: fixture.context)

        fixture.watcher.beginLocalChange()
        fixture.watcher.endLocalChange()
        try IntegrationTestSupport.createDummyMedia(id: "pending-local-change", in: fixture.root)
        await fixture.watcher.initialSync(context: fixture.context)

        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).count == 1)
    }

    @Test("Local mode ignores files that merely look like iCloud placeholders")
    @MainActor func localModeIgnoresICloudLookingFiles() async throws {
        let fixture = try Fixture(isUsingiCloud: false)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeSidecarPlaceholder(id: "stray", to: fixture.root)

        await fixture.watcher.initialSync(context: fixture.context)

        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).isEmpty)
        #expect(fixture.spy.requestedURLs.isEmpty)
    }

    @Test("An item trashed on another device is removed on next launch")
    @MainActor func remoteTrashIsRemovedOnLaunch() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "deleted-elsewhere"),
            to: fixture.root
        )
        try IntegrationTestSupport.createDummyMedia(id: "deleted-elsewhere", in: fixture.root)
        await fixture.watcher.initialSync(context: fixture.context)
        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).count == 1)

        // iOS moves deletions into the shared .trash/, which syncs down to the Mac.
        try IntegrationTestSupport.trashItem(id: "deleted-elsewhere", in: fixture.root)

        // A fresh launch: knownSidecarIds is empty, so only a SwiftData diff can catch this.
        await fixture.watcher.initialSync(context: fixture.context)

        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).isEmpty)
    }

    @Test("A hard delete on another device is removed on resync")
    @MainActor func remoteHardDeleteIsRemovedOnResync() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "hard-deleted"),
            to: fixture.root
        )
        try IntegrationTestSupport.createDummyMedia(id: "hard-deleted", in: fixture.root)
        await fixture.watcher.initialSync(context: fixture.context)

        try FileManager.default.removeItem(
            at: fixture.storage.metadataDir.appendingPathComponent("hard-deleted.json")
        )
        await fixture.watcher.resyncFromDisk()

        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).isEmpty)
    }

    @Test("A still-downloading sidecar placeholder protects its record")
    @MainActor func pendingSidecarDoesNotDeleteItsRecord() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "evicted-later"),
            to: fixture.root
        )
        try IntegrationTestSupport.createDummyMedia(id: "evicted-later", in: fixture.root)
        await fixture.watcher.initialSync(context: fixture.context)

        // The sidecar gets evicted to a placeholder — present, just not downloaded.
        try FileManager.default.removeItem(
            at: fixture.storage.metadataDir.appendingPathComponent("evicted-later.json")
        )
        try IntegrationTestSupport.writeSidecarPlaceholder(id: "evicted-later", to: fixture.root)
        await fixture.watcher.resyncFromDisk()

        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).count == 1)
    }

    @Test("An unreadable metadata directory never wipes the library")
    @MainActor func unreadableMetadataDirDoesNotDeleteEverything() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { fixture.cleanup() }
        try IntegrationTestSupport.writeSidecarJSON(
            IntegrationTestSupport.makeSidecar(id: "survivor"),
            to: fixture.root
        )
        try IntegrationTestSupport.createDummyMedia(id: "survivor", in: fixture.root)
        await fixture.watcher.initialSync(context: fixture.context)

        try FileManager.default.removeItem(at: fixture.storage.metadataDir)
        await fixture.watcher.resyncFromDisk()

        #expect(try fixture.context.fetch(FetchDescriptor<MediaItem>()).count == 1)
    }

    @Test("Fullscreen takes priority over queued thumbnails and originals")
    func fullscreenPausesBackgroundSubmissions() async throws {
        let recorder = SpyDownloadRequester()
        let requester = DownloadRequester(
            cloudState: { recorder.requestedURLs.contains($0) ? .downloaded : .downloading },
            keepsOriginals: { true },
            request: recorder.requestDownload
        )
        let root = URL(fileURLWithPath: "/tmp/SnapwellTests", isDirectory: true)
        let thumbnail = root.appendingPathComponent("thumbnails/grid.jpg").standardizedFileURL
        let original = root.appendingPathComponent("images/other.png").standardizedFileURL
        let fullscreen = root.appendingPathComponent("images/fullscreen.png").standardizedFileURL

        requester.beginForegroundTransfer()
        requester.enqueueDownloads([original], kind: .original)
        requester.enqueueDownloads([thumbnail], kind: .thumbnail)
        requester.requestDownload(for: fullscreen)
        try? await Task.sleep(for: .milliseconds(350))
        #expect(recorder.requestedURLs == [fullscreen])
        requester.endForegroundTransfer()

        let deadline = ContinuousClock.now + .seconds(3)
        while recorder.requestedURLs.count < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(recorder.requestedURLs == [fullscreen, thumbnail, original])
    }

    @Test("Slow background originals leave a slot for a newly queued thumbnail")
    func originalTransfersLeaveRoomForThumbnails() async throws {
        let recorder = SpyDownloadRequester()
        let root = URL(fileURLWithPath: "/tmp/SnapwellTests", isDirectory: true)
        let thumbnail = root.appendingPathComponent("thumbnails/new.jpg").standardizedFileURL
        let originals = (1...4).map { root.appendingPathComponent("images/\($0).png") }
        let requester = DownloadRequester(
            cloudState: { _ in recorder.requestedURLs.contains(thumbnail) ? .downloaded : .downloading },
            keepsOriginals: { true },
            request: recorder.requestDownload
        )
        requester.enqueueDownloads(originals, kind: .original)
        let deadline = ContinuousClock.now + .seconds(3)
        while recorder.requestedURLs.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(recorder.requestedURLs.count == 2)

        requester.enqueueDownloads([thumbnail], kind: .thumbnail)
        let thumbnailDeadline = ContinuousClock.now + .seconds(3)
        while !recorder.requestedURLs.contains(thumbnail), ContinuousClock.now < thumbnailDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(recorder.requestedURLs.last == thumbnail)
    }

    @Test("Download requests respect the per-URL cooldown")
    func downloadRequestsRespectCooldown() {
        let recorder = SpyDownloadRequester()
        let requester = DownloadRequester(request: recorder.requestDownload)
        let url = URL(fileURLWithPath: "/tmp/SnapwellTests/pending.json")

        requester.requestDownload(for: url)
        requester.requestDownload(for: url)
        requester.requestDownload(for: url)

        #expect(recorder.requestedURLs == [url.standardizedFileURL])
    }
}

@MainActor
private struct Fixture {
    let root: URL
    let storage: MediaStorageService
    let context: ModelContext
    let watcher: SyncWatcher
    let spy: SpyDownloadRequester

    init(isUsingiCloud: Bool, keepFilesLocal: Bool = false) throws {
        root = try IntegrationTestSupport.makeTempRoot()
        storage = MediaStorageService(baseURL: root, isUsingiCloud: isUsingiCloud, keepFilesLocal: { keepFilesLocal })
        let sidecarService = MetadataSidecarService(storage: storage)
        context = ModelContext(try TestContainer.create())
        spy = SpyDownloadRequester()
        watcher = SyncWatcher(
            storage: storage,
            sidecarService: sidecarService,
            downloadRequester: spy
        )
    }

    func cleanup() {
        watcher.stopWatching()
        IntegrationTestSupport.cleanup(root)
    }
}
