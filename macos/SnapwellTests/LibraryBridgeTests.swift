import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import Snapwell

@Suite("AI app access")
@MainActor
struct LibraryBridgeTests {
    private struct Fixture {
        let root: URL
        let container: ModelContainer
        let storage: MediaStorageService
        let service: LibraryBridgeService

        @MainActor init(isUsingiCloud: Bool = false, thumbnailWait: Duration = .seconds(12), syncWait: Duration = .seconds(20),
                        sync: @escaping LibraryBridgeService.LibrarySync = {}, hasWindow: Bool = true) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-\(UUID().uuidString)")
            storage = MediaStorageService(baseURL: root, isUsingiCloud: isUsingiCloud)
            container = try ModelContainer(
                for: MediaItem.self, Space.self, AnalysisResult.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            service = LibraryBridgeService(
                context: container.mainContext, search: SearchIndexService(), storage: storage,
                thumbnailWait: thumbnailWait, syncWait: syncWait, librarySync: { hasWindow ? sync : nil }
            ) { [container] url, spaceId in
                guard url.lastPathComponent != "broken" else { throw RemoteMediaDownload.DownloadError.failed(404) }
                let item = MediaItem(mediaType: .image, filename: "added.png", width: 1, height: 1)
                container.mainContext.insert(item)
                item.sourceURL = url.absoluteString
                if let space = try container.mainContext.fetch(FetchDescriptor<Space>()).first(where: { $0.id == spaceId }) {
                    item.addSpace(space)
                }
                return item
            }
        }

        @MainActor @discardableResult
        func add(_ id: String, summary: String, type: MediaType = .image, space: Space? = nil) -> MediaItem {
            let item = MediaItem(id: id, mediaType: type, filename: "\(id).png", width: 100, height: 50)
            container.mainContext.insert(item)
            item.analysisResult = AnalysisResult(
                imageContext: "Context for \(id)", imageSummary: summary, patterns: [], provider: "test", model: "test")
            if let space { item.addSpace(space) }
            return item
        }

        @MainActor func ids(_ arguments: LibraryBridgeRequest.Arguments) async throws -> [String] {
            let response = await service.respond(to: .init(tool: .search, arguments: arguments))
            #expect(!response.isError)
            let object = try #require(JSONSerialization.jsonObject(with: Data(response.text.utf8)) as? [String: Any])
            return try #require(object["items"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        }
    }

    // MARK: - Library lookups

    @Test("Search matches every word first, then falls back to partial matches")
    func search() async throws {
        let fixture = try Fixture()
        fixture.add("checkout", summary: "Dark checkout form")
        fixture.add("forest", summary: "Forest at dawn")

        #expect(try await fixture.ids(.init(query: "dark checkout")) == ["checkout"])
        #expect(try await fixture.ids(.init(query: "checkout qqqqzzzz")) == ["checkout"])
        #expect(try await fixture.ids(.init(query: "")).count == 2)
        #expect(try await fixture.ids(.init(limit: 1)).count == 1)
    }

    @Test("Hidden Spaces are left out unless asked for by name")
    func hiddenSpaces() async throws {
        let fixture = try Fixture()
        let space = Space(name: "Private", order: 0)
        space.hideFromAllMedia = true
        fixture.container.mainContext.insert(space)
        fixture.add("hidden", summary: "Forest", space: space)
        fixture.add("visible", summary: "Forest")

        #expect(try await fixture.ids(.init(query: "forest")) == ["visible"])
        #expect(try await fixture.ids(.init(query: "forest", space: "private")) == ["hidden"])
    }

    @Test("Media type filter and unknown values")
    func filters() async throws {
        let fixture = try Fixture()
        fixture.add("still", summary: "Forest")
        fixture.add("clip", summary: "Forest", type: .video)

        #expect(try await fixture.ids(.init(type: "video")) == ["clip"])
        #expect(await fixture.service.respond(to: .init(tool: .search, arguments: .init(space: "missing"))).isError)
        #expect(await fixture.service.respond(to: .init(tool: .get, arguments: .init(id: "missing"))).isError)
    }

    // MARK: - Adding

    @Test("Adding saves a link once, in the named Space, and never touches existing items")
    func add() async throws {
        let fixture = try Fixture()
        let context = fixture.container.mainContext
        let space = Space(name: "Buttons", order: 0)
        context.insert(space)
        fixture.add("existing", summary: "Forest")
        func add(_ url: String?, space: String? = nil) async -> LibraryBridgeResponse {
            await fixture.service.respond(to: .init(tool: .add, arguments: .init(space: space, url: url)))
        }

        let link = "https://example.com/button.png"
        let added = await add(link, space: "buttons")
        #expect(!added.isError && added.text.contains("\"status\":\"added\""))
        #expect(space.items.map(\.sourceURL) == [link])

        let repeated = await add(link)
        #expect(!repeated.isError && repeated.text.contains("already_in_library"))
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 2)

        let folder = await add(nil)
        #expect(!folder.isError && folder.text.contains("/queue\"") && folder.text.contains("attached"))

        for url in ["file:///etc/hosts", "/tmp/secret.png", "http://example.com/a.png"] {
            #expect(await add(url).isError)
        }
        #expect(await add("https://example.com/other.png", space: "missing").isError)
        #expect(await add("https://example.com/broken").isError)
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 2)
    }

    // MARK: - Organising

    @Test("Items move between Spaces, and sidecars record it")
    func updateSpaces() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let context = fixture.container.mainContext
        let inbox = Space(name: "Inbox", order: 0), buttons = Space(name: "Buttons", order: 1)
        context.insert(inbox)
        context.insert(buttons)
        let first = fixture.add("first", summary: "Forest", space: inbox)
        let second = fixture.add("second", summary: "Forest")
        // Without its original, an item with no sidecar looks deleted on another device.
        try Data([1]).write(to: fixture.storage.mediaURL(filename: "first.png"))
        let sidecars = MetadataSidecarService(storage: fixture.storage)
        func update(_ ids: [String]?, add: String? = nil, remove: String? = nil) async -> LibraryBridgeResponse {
            await fixture.service.respond(to: .init(
                tool: .updateSpaces, arguments: .init(ids: ids, addTo: add, removeFrom: remove)))
        }

        #expect(try await fixture.ids(.init(unsorted: true)) == ["second"])
        #expect(await !update(["first", "second"], add: "buttons", remove: "Inbox").isError)
        #expect(first.orderedSpaceIDs == [buttons.id] && second.orderedSpaceIDs == [buttons.id])
        #expect(sidecars.readSidecar(id: "first")?.spaceIds == [buttons.id])
        #expect(try await fixture.ids(.init(unsorted: true)).isEmpty)

        // One bad value changes nothing.
        #expect(await update(["first", "missing"], remove: "Buttons").isError)
        #expect(await update(["first"], add: "missing", remove: "Buttons").isError)
        #expect(await update(["first"]).isError)
        #expect(await update(nil, add: "Inbox").isError)
        #expect(first.orderedSpaceIDs == [buttons.id])
    }

    @Test("Creating a Space saves it once and keeps the others")
    func createSpace() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.container.mainContext.insert(Space(name: "Inbox", order: 4))
        func create(_ name: String) async -> LibraryBridgeResponse {
            await fixture.service.respond(to: .init(tool: .createSpace, arguments: .init(name: name)))
        }

        #expect(await create(" Buttons ").text.contains("\"created\""))
        #expect(await create("buttons").text.contains("already_exists"))
        #expect(await create("  ").isError)
        let saved = MetadataSidecarService(storage: fixture.storage).readSpaces()
        #expect(saved.map(\.name) == ["Inbox", "Buttons"])
        #expect(saved.last?.order == 5)
    }

    @Test("Deleting a Space keeps its items, their other Spaces and the other Spaces")
    func deleteSpace() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let context = fixture.container.mainContext
        let inbox = Space(name: "Inbox", order: 0), buttons = Space(name: "Buttons", order: 1)
        context.insert(inbox)
        context.insert(buttons)
        let item = fixture.add("item", summary: "Forest", space: inbox)
        item.addSpace(buttons)
        let sidecars = MetadataSidecarService(storage: fixture.storage)
        sidecars.writeSidecar(for: item)
        sidecars.writeSpaces(from: context)
        let buttonsId = buttons.id
        func delete(_ space: String?) async -> LibraryBridgeResponse {
            await fixture.service.respond(to: .init(tool: .deleteSpace, arguments: .init(space: space)))
        }

        for name in [nil, "", "missing"] { #expect(await delete(name).isError) }
        #expect(sidecars.readSpaces().count == 2)

        let response = await delete("inbox")
        #expect(!response.isError && response.text.contains("\"items_kept\":1"))
        #expect(try context.fetch(FetchDescriptor<Space>()).map(\.id) == [buttonsId])
        #expect(try context.fetch(FetchDescriptor<MediaItem>()).map(\.orderedSpaceIDs) == [[buttonsId]])
        #expect(sidecars.readSpaces().map(\.id) == [buttonsId])
        #expect(sidecars.readSidecar(id: "item")?.spaceIds == [buttonsId])
        #expect(await delete("inbox").isError)
    }

    @Test("A Space isn't deleted without a window, or before iCloud's Spaces list has arrived and been read")
    func deleteSpaceNeedsSync() async throws {
        func refuses(isUsingiCloud: Bool = false, hasWindow: Bool = true, prepare: (Fixture) throws -> Void = { _ in }) async throws {
            let fixture = try Fixture(isUsingiCloud: isUsingiCloud, syncWait: .milliseconds(100), hasWindow: hasWindow)
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.container.mainContext.insert(Space(name: "Inbox", order: 0))
            try prepare(fixture)
            #expect(await fixture.service.respond(to: .init(tool: .deleteSpace, arguments: .init(space: "Inbox"))).isError)
            #expect(try fixture.container.mainContext.fetchCount(FetchDescriptor<Space>()) == 1)
        }

        try await refuses(hasWindow: false)
        try await refuses(isUsingiCloud: true)
        try await refuses(isUsingiCloud: true) {
            try Data().write(to: ICloudFile.placeholderURL(for: $0.root.appendingPathComponent("spaces.json")))
        }
        // The iPhone renamed the Space and this Mac hasn't read that yet.
        try await refuses {
            let sidecars = MetadataSidecarService(storage: $0.storage)
            sidecars.writeSpaces(from: $0.container.mainContext)
            sidecars.writeSpaceSidecars(sidecars.readSpaces().map {
                SidecarSpace(id: $0.id, name: "Renamed", order: 0, createdAt: $0.createdAt, customPrompt: nil, useCustomPrompt: false)
            })
        }
    }

    @Test("Nothing is overwritten while a sidecar is only in iCloud")
    func onlineOnlySidecar() async throws {
        let fixture = try Fixture(isUsingiCloud: true, syncWait: .milliseconds(300))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.container.mainContext.insert(Space(name: "Inbox", order: 0))
        let item = fixture.add("cloud", summary: "Forest")
        let sidecar = fixture.storage.metadataDir.appendingPathComponent("cloud.json")
        try Data().write(to: ICloudFile.placeholderURL(for: sidecar))

        let response = await fixture.service.respond(to: .init(
            tool: .updateSpaces, arguments: .init(ids: ["cloud"], addTo: "Inbox")))
        #expect(response.isError && response.text.contains("iCloud"))
        #expect(item.spaces.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: sidecar.path))
    }

    @Test("Nothing is saved until the store has read changes from another device")
    func unreadRemoteChanges() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let context = fixture.container.mainContext
        let sidecars = MetadataSidecarService(storage: fixture.storage)
        let inbox = Space(name: "Inbox", order: 0), buttons = Space(name: "Buttons", order: 1)
        context.insert(inbox)
        context.insert(buttons)
        let item = fixture.add("item", summary: "Forest", space: inbox)
        sidecars.writeSidecar(for: item)
        sidecars.writeSpaces(from: context)
        func addToButtons() async -> LibraryBridgeResponse {
            await fixture.service.respond(to: .init(tool: .updateSpaces, arguments: .init(ids: ["item"], addTo: "Buttons")))
        }

        // The sidecar now holds a Space the store doesn't, as after an edit on the iPhone.
        item.clearSpaces()
        #expect(await addToButtons().isError)
        #expect(sidecars.readSidecar(id: "item")?.spaceIds == [inbox.id])

        // The same for spaces.json.
        item.setMembership([inbox])
        let phoneSpace = SidecarSpace(id: "phone", name: "Phone", order: 2, createdAt: .now, customPrompt: nil, useCustomPrompt: false)
        sidecars.writeSpaceSidecars([phoneSpace])

        #expect(await addToButtons().isError)
        #expect(await fixture.service.respond(to: .init(tool: .createSpace, arguments: .init(name: "New"))).isError)
        #expect(sidecars.readSpaces().map(\.id) == ["phone"])
    }

    @Test("A file that arrives during the sync isn't overwritten, because the sync may have missed it")
    func arrivesDuringSync() async throws {
        @MainActor final class Arrival { var action: () -> Void = {} }
        let arrival = Arrival()
        let fixture = try Fixture(isUsingiCloud: true, syncWait: .milliseconds(300), sync: { arrival.action() })
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.container.mainContext.insert(Space(id: "inbox", name: "Inbox", order: 0))
        let sidecars = MetadataSidecarService(storage: fixture.storage)
        let spacesFile = fixture.root.appendingPathComponent("spaces.json")
        try Data().write(to: ICloudFile.placeholderURL(for: spacesFile))
        // Same Space, with guidance that the store hasn't read.
        let phoneSpace = SidecarSpace(
            id: "inbox", name: "Inbox", order: 0, createdAt: .now, customPrompt: "From iPhone", useCustomPrompt: true)
        arrival.action = { sidecars.writeSpaceSidecars([phoneSpace]) }

        #expect(await fixture.service.respond(to: .init(tool: .createSpace, arguments: .init(name: "New"))).isError)
        #expect(try fixture.container.mainContext.fetchCount(FetchDescriptor<Space>()) == 1)
        #expect(sidecars.readSpaces().allSatisfy { $0.customPrompt == "From iPhone" })
    }

    @Test("A Spaces list that iCloud hasn't listed yet is never replaced")
    func unlistedSpaces() async throws {
        let fixture = try Fixture(isUsingiCloud: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        #expect(await fixture.service.respond(to: .init(tool: .createSpace, arguments: .init(name: "New"))).isError)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("spaces.json").path))
    }

    @Test("Changes need an open library window, which keeps the store in sync")
    func noWindow() async throws {
        let fixture = try Fixture(syncWait: .milliseconds(100), hasWindow: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        #expect(await fixture.service.respond(to: .init(tool: .createSpace, arguments: .init(name: "New"))).isError)
        #expect(try fixture.container.mainContext.fetchCount(FetchDescriptor<Space>()) == 0)
    }

    @Test("Space arguments use the names in the tool schema")
    func spaceArgumentNames() throws {
        let arguments = try JSONDecoder().decode(
            LibraryBridgeRequest.Arguments.self, from: Data(#"{"ids":["a"],"add_to":"x","remove_from":"y"}"#.utf8))
        #expect(arguments == .init(ids: ["a"], addTo: "x", removeFrom: "y"))
    }

    @Test("Links to this Mac, its network or anything but HTTPS are refused", arguments: [
        "http://example.com/a.png", "file:///etc/hosts", "https://localhost/a.png", "https://127.0.0.1/a.png",
        "https://2130706433/a.png", "https://192.168.1.1/a.png", "https://169.254.169.254/a.png",
        "https://[::1]/a.png", "https://[::ffff:10.0.0.1]/a.png", "https://[fe80::1]/a.png",
        "https://user:pass@1.1.1.1/a.png", "https://1.1.1.1:8443/a.png"
    ])
    func refusedLinks(link: String) async throws {
        #expect(await RemoteMediaDownload.isPublic(try #require(URL(string: link))) == false)
    }

    @Test("Public addresses are allowed")
    func publicAddresses() async throws {
        #expect(await RemoteMediaDownload.isPublic(try #require(URL(string: "https://1.1.1.1/a.png"))))
        #expect(RemoteMediaDownload.isPublicAddress([0x26, 0x06, 0x47] + [UInt8](repeating: 0, count: 13)))
        #expect(!RemoteMediaDownload.isPublicAddress([0xFD] + [UInt8](repeating: 0, count: 15)))
    }

    @Test("Viewing returns a JPEG inside Claude's result limit, even for noisy originals")
    func viewImage() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.add("noise", summary: "Noise")
        try writeNoise(to: fixture.storage.mediaURL(filename: "noise.png"), width: 1800, height: 1400)

        let response = await fixture.service.respond(to: .init(tool: .view, arguments: .init(id: "noise")))
        let jpeg = try #require(response.jpeg)
        #expect(!response.isError)
        #expect(jpeg.count <= LibraryBridgeService.maxImageBytes)
        #expect(jpeg.prefix(2) == Data([0xFF, 0xD8]))
        #expect(response.text.utf8.count + jpeg.base64EncodedString().utf8.count < 150_000)
    }

    @Test("Search returns one sheet of thumbnails, numbered to match the results")
    func thumbnailSheet() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for index in 0..<14 {
            fixture.add("item\(index)", summary: "Forest", type: index == 0 ? .video : .image)
            // One item has no thumbnail and keeps an empty place.
            if index != 1 {
                try writeNoise(to: fixture.storage.thumbnailURL(id: "item\(index)"), width: 400, height: 300)
            }
        }

        let response = await fixture.service.respond(to: .init(tool: .search, arguments: .init(query: "forest", limit: 14)))
        let jpeg = try #require(response.jpeg)
        #expect(jpeg.count <= LibraryBridgeService.maxImageBytes)
        let object = try #require(JSONSerialization.jsonObject(with: Data(response.text.utf8)) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        #expect(items.map { $0["thumbnail_number"] as? Int } == Array(1...12).map(Optional.some) + [nil, nil])

        let textOnly = await fixture.service.respond(
            to: .init(tool: .search, arguments: .init(query: "forest", thumbnails: false)))
        #expect(textOnly.jpeg == nil && !textOnly.isError)
        #expect(!textOnly.text.contains("thumbnail_number"))

        let noImages = await fixture.service.respond(to: .init(tool: .search, arguments: .init(query: "missing")))
        #expect(noImages.jpeg == nil && !noImages.isError)
    }

    @Test("Search waits for an online-only thumbnail, and says so when it doesn't arrive")
    func onlineOnlyThumbnail() async throws {
        func search(arrives: Bool) async throws -> LibraryBridgeResponse {
            let fixture = try Fixture(isUsingiCloud: true, thumbnailWait: arrives ? .seconds(12) : .milliseconds(300))
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.add("cloud", summary: "Forest")
            let thumbnail = fixture.storage.thumbnailURL(id: "cloud")
            try Data().write(to: ICloudFile.placeholderURL(for: thumbnail))
            let ready = fixture.root.appendingPathComponent("ready.jpg")
            try writeNoise(to: ready, width: 40, height: 30)
            async let response = fixture.service.respond(to: .init(tool: .search, arguments: .init(query: "forest")))
            if arrives {
                try await Task.sleep(for: .milliseconds(400))
                try FileManager.default.moveItem(at: ready, to: thumbnail)
            }
            return await response
        }

        let arrived = try await search(arrives: true)
        #expect(arrived.jpeg != nil && !arrived.text.contains("iCloud"))
        let missing = try await search(arrives: false)
        #expect(missing.jpeg == nil && missing.text.contains("iCloud"))
    }

    @Test("The spare white edge on older cached thumbnails is removed")
    func thumbnailPadding() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let url = fixture.storage.thumbnailURL(id: "old")
        // The old renderer saved 800 x 365 points as 1600 x 731 pixels, with a white top row.
        let context = try #require(CGContext(
            data: nil, width: 1600, height: 731, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 731))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 730))
        let saved = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        saved.size = NSSize(width: 800, height: 365)
        try #require(saved.representation(using: .jpeg, properties: [.compressionFactor: 0.9])).write(to: url)

        let data = try #require(await LibraryBridgeService.encodedImage(at: .init(url: url, isThumbnail: true)))
        let result = try #require(NSBitmapImageRep(data: data))
        let top = try #require(result.colorAt(x: 400, y: 0)?.usingColorSpace(.deviceRGB))
        #expect(top.redComponent < 0.1)
    }

    @Test("Missing media is an error rather than an empty image")
    func viewMissing() async throws {
        let fixture = try Fixture()
        fixture.add("gone", summary: "Gone")
        let response = await fixture.service.respond(to: .init(tool: .view, arguments: .init(id: "gone")))
        #expect(response.isError)
        #expect(response.jpeg == nil)
    }

    private func writeNoise(to url: URL, width: Int, height: Int) throws {
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for index in pixels.indices { pixels[index] = UInt8.random(in: 0...255, using: &generator) }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    // MARK: - Channel

    @Test("A request crosses the socket, and switching off removes it")
    func channel() async throws {
        // Unix socket paths are limited to 103 bytes.
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString.prefix(6)).s")
        let server = LibraryBridgeServer(socketURL: socket) { request in
            LibraryBridgeResponse(text: request.arguments.query ?? "", jpeg: Data(repeating: 7, count: 300_000))
        }
        let client = LibraryBridgeClient(socketURL: socket, launchTimeout: 0) {}
        let request = LibraryBridgeRequest(tool: .search, arguments: .init(query: "héllo"))

        #expect(server.setEnabled(true))
        let response = await Task.detached { client.call(request) }.value
        #expect(response.text == "héllo")
        #expect(response.jpeg?.count == 300_000)

        server.setEnabled(false)
        let refused = await Task.detached { client.call(request) }.value
        #expect(refused == .failure(LibraryBridgeClient.accessOffMessage))
    }

    // MARK: - Protocol

    private func reply(_ json: String) throws -> [String: Any]? {
        let handler = MCPMessageHandler(version: "1.0") {
            LibraryBridgeResponse(text: $0.arguments.id ?? $0.tool.rawValue, jpeg: Data([1, 2, 3]))
        }
        return try handler.response(to: Data(json.utf8)).flatMap {
            try JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
    }

    @Test("Handshake echoes a known version and offers one otherwise", arguments: [
        ("2025-06-18", "2025-06-18"), ("2099-01-01", "2025-11-25")
    ])
    func handshake(requested: String, expected: String) throws {
        let message = try reply(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"\#(requested)"}}"#)
        let result = try #require(message?["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == expected)
        #expect(try reply(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test("Tools that write are listed as writing, and only changes to existing items as destructive")
    func toolList() throws {
        let result = try #require(try reply(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#)?["result"] as? [String: Any])
        let tools = try #require(result["tools"] as? [[String: Any]])
        #expect(Set(tools.compactMap { $0["name"] as? String }) == Set(LibraryBridgeRequest.Tool.allCases.map(\.rawValue)))
        for tool in tools {
            let annotations = try #require(tool["annotations"] as? [String: Any])
            #expect(annotations["readOnlyHint"] as? Bool == !["add_media", "create_space", "update_spaces", "delete_space"].contains(tool["name"] as? String))
            #expect(annotations["destructiveHint"] as? Bool == ["update_spaces", "delete_space"].contains(tool["name"] as? String))
        }
    }

    @Test("Tool calls return text and an image block; bad calls return errors")
    func toolCall() throws {
        let ok = try reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"view_reference","arguments":{"id":"x"}}}"#)
        let content = try #require((ok?["result"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == "x")
        #expect(content.last?["mimeType"] as? String == "image/jpeg")

        let unknown = try reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"delete"}}"#)
        #expect((unknown?["error"] as? [String: Any])?["code"] as? Int == -32602)
        let invalid = try reply(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_reference","arguments":{"id":5}}}"#)
        #expect((invalid?["result"] as? [String: Any])?["isError"] as? Bool == true)
        let discover = try reply(#"{"jsonrpc":"2.0","id":4,"method":"server/discover"}"#)
        #expect((discover?["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect((try reply("{")?["error"] as? [String: Any])?["code"] as? Int == -32700)
    }

    @Test("Connecting tells the helper which app it is")
    func clientName() {
        let names = Mutex<[String]>([])
        let handler = MCPMessageHandler(
            version: "1.0", onConnect: { name in names.withLock { $0.append(name) } },
            callTool: { _ in .failure("") })
        for client in [#","clientInfo":{"name":"claude-ai","version":"1"}"#, ""] {
            let message = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"\#(client)}}"#
            #expect(handler.response(to: Data(message.utf8)) != nil)
        }
        #expect(names.withLock { $0 } == ["claude-ai"])
        #expect(AIAppActivity.App(clientName: "claude-ai") == .claude)
        #expect(AIAppActivity.App(clientName: "local-agent-mode-Snapwell") == .claude)
        #expect(AIAppActivity.App(clientName: "codex-mcp-client") == .chatGPT)
        #expect(AIAppActivity.App(clientName: "claude-code") == nil)
    }

    @Test("Each app's connection and last use are remembered separately")
    func appActivity() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let activity = AIAppActivity(folder: folder)
        #expect(activity.date(of: .connected, by: .claude) == nil)

        activity.record(.connected, by: .claude)
        let first = try #require(activity.date(of: .connected, by: .claude))
        #expect(activity.date(of: .used, by: .claude) == nil)
        #expect(activity.date(of: .connected, by: .chatGPT) == nil)

        activity.record(.connected, by: .claude)
        #expect(try #require(activity.date(of: .connected, by: .claude)) >= first)
    }

    // MARK: - Setup

    @Test("ChatGPT settings keep every other line and stay stable when repeated")
    func codexConfiguration() throws {
        let original = "model = \"x\" # keep\n\n[mcp_servers.other]\ncommand = \"other\"\n"
        let added = try AIAppSetup.codexConfiguration(adding: "/A/snapwell-mcp", to: original)
        #expect(added == original + "\n[mcp_servers.snapwell]\ncommand = \"/A/snapwell-mcp\"\n")
        #expect(try AIAppSetup.codexConfiguration(adding: "/A/snapwell-mcp", to: added) == added)

        let customised = added + "enabled = false\n\n[features]\ncommand = \"untouched\"\n"
        let moved = try AIAppSetup.codexConfiguration(adding: "/B/snapwell-mcp", to: customised)
        #expect(moved == customised.replacingOccurrences(of: "/A/", with: "/B/"))
        #expect(throws: AIAppSetup.SetupError.unsupportedConfiguration) {
            try AIAppSetup.codexConfiguration(adding: "/A", to: "mcp_servers = { }\n")
        }
    }

    @Test("JSON for other apps starts the helper")
    func jsonConfiguration() throws {
        let json = try AIAppSetup.jsonConfiguration(helperPath: "/A B/snapwell-mcp")
        let servers = try JSONDecoder().decode([String: [String: [String: String]]].self, from: Data(json.utf8))
        #expect(servers == ["mcpServers": ["snapwell": ["command": "/A B/snapwell-mcp"]]])
    }

    @Test("Claude extension is a valid ZIP that points at the helper")
    func claudeExtension() throws {
        #expect(StoredZip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        let archive = try AIAppSetup.claudeExtension(helperPath: "/A/snapwell-mcp", version: "1.2.3")
        #expect(archive.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        #expect(archive.range(of: Data(#""command" : "/A/snapwell-mcp""#.utf8)) != nil)
    }
}
