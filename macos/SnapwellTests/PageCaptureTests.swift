import AppKit
import Foundation
import SwiftData
import Testing
@testable import Snapwell

@Suite("Page capture")
struct PageCaptureTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("PageCaptureTests-\(UUID().uuidString)", isDirectory: true)

    private var captures: URL { root.appendingPathComponent("captures", isDirectory: true) }

    /// Runs the helper on messages as Chrome sends them, and returns its replies.
    private func replies(
        to messages: [PageCaptureHost.Message], truncated: Bool = false, openApp: @escaping () -> Void = {}
    ) throws -> [PageCaptureHost.Reply.Status] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let input = root.appendingPathComponent("input")
        let output = root.appendingPathComponent("output")
        FileManager.default.createFile(atPath: input.path, contents: nil)
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let writer = try FileHandle(forWritingTo: input)
        for message in messages { try PageCaptureHost.write(message, to: writer) }
        if truncated { try writer.write(contentsOf: Data([9, 0, 0, 0, 1])) }
        try writer.close()

        let reader = try FileHandle(forReadingFrom: input)
        let result = try FileHandle(forWritingTo: output)
        PageCaptureHost(folder: captures, importTimeout: 0.2, openApp: openApp).run(input: reader, output: result)

        var data = try Data(contentsOf: output)
        var statuses: [PageCaptureHost.Reply.Status] = []
        while data.count >= 4 {
            let length = Int(data.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            let body = data.dropFirst(4).prefix(length)
            statuses.append(try JSONDecoder().decode(PageCaptureHost.Reply.self, from: Data(body)).status)
            data = Data(data.dropFirst(4 + length))
        }
        return statuses
    }

    private func files(_ fileExtension: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: captures, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == fileExtension }
    }

    private func png() throws -> Data {
        let image = try #require(try image(width: 20, height: 60).cgImage(forProposedRect: nil, context: nil, hints: nil))
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    @Test("A capture sent in parts is stored whole and imported with its link")
    @MainActor func capture() async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let image = try png()
        var opened = 0
        let messages: [PageCaptureHost.Message] = [
            .init(type: .start, url: "https://example.com/page?a=1", id: UUID()),
            .init(type: .data, data: image.prefix(20)),
            .init(type: .data, data: image.dropFirst(20)),
            .init(type: .finish)
        ]
        #expect(try replies(to: messages) { opened += 1 } == [.waiting])
        // Trying again while the first is still waiting changes nothing.
        #expect(try replies(to: messages) { opened += 1 } == [.waiting])
        #expect(opened == 2)
        #expect(files("png").count == 1)
        #expect(files("partial").isEmpty)
        #expect(try Data(contentsOf: #require(files("png").first)) == image)

        let context = ModelContext(try TestContainer.create())
        let storage = MediaStorageService(baseURL: root.appendingPathComponent("library", isDirectory: true))
        let sidecars = MetadataSidecarService(storage: storage)
        let inbox = PageCaptureInbox(
            folder: captures, importService: ImportService(storage: storage, sidecarService: sidecars))
        await inbox.importCaptures(context: context)
        // Trying again after it was imported doesn't add it twice.
        _ = try replies(to: messages)
        await inbox.importCaptures(context: context)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1)
        #expect(items.first?.sourceURL == "https://example.com/page?a=1")
        #expect(files("png").isEmpty)
        #expect(files("json").isEmpty)
    }

    /// A capture waiting in the folder, and an inbox that imports it into a new library.
    @MainActor private func waitingCapture(image: Data) throws -> (
        id: String, inbox: PageCaptureInbox, storage: MediaStorageService, context: ModelContext
    ) {
        let id = UUID().uuidString
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        try image.write(to: captures.appendingPathComponent("\(id).png"))
        try JSONEncoder().encode(PageCapture.Details(url: "https://example.com"))
            .write(to: captures.appendingPathComponent("\(id).json"))
        let storage = MediaStorageService(baseURL: root.appendingPathComponent("library", isDirectory: true))
        let inbox = PageCaptureInbox(folder: captures, importService: ImportService(
            storage: storage, sidecarService: MetadataSidecarService(storage: storage)))
        return (id, inbox, storage, ModelContext(try TestContainer.create()))
    }

    @Test("A capture that can't be imported stays in the folder and is tried again")
    @MainActor func brokenCapture() async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let (id, inbox, _, context) = try waitingCapture(image: Data("not an image".utf8))
        await inbox.importCaptures(context: context)
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 0)
        #expect(files("png").count == 1)
        #expect(files("json").count == 1)

        try png().write(to: captures.appendingPathComponent("\(id).png"))
        await inbox.importCaptures(context: context)
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
        #expect(files("json").isEmpty)
    }

    @Test("A capture is kept until its sidecar is saved, and never added twice")
    @MainActor func missingSidecar() async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let (id, inbox, storage, context) = try waitingCapture(image: png())
        // A file in place of the folder makes writing the sidecar fail, as a full disk would.
        try FileManager.default.removeItem(at: storage.metadataDir)
        try Data().write(to: storage.metadataDir)
        await inbox.importCaptures(context: context)
        #expect(files("png").count == 1)
        #expect(files("json").count == 1)

        try FileManager.default.removeItem(at: storage.metadataDir)
        try FileManager.default.createDirectory(at: storage.metadataDir, withIntermediateDirectories: true)
        await inbox.importCaptures(context: context)
        #expect(try context.fetch(FetchDescriptor<MediaItem>()).map(\.id) == [id])
        #expect(FileManager.default.fileExists(atPath: storage.metadataDir.appendingPathComponent("\(id).json").path))
        #expect(files("png").isEmpty)
        #expect(files("json").isEmpty)
    }

    @Test("An import that stopped after copying the original is finished later")
    @MainActor func interruptedImport() async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let (id, inbox, storage, context) = try waitingCapture(image: png())
        try Data("partial".utf8).write(to: storage.mediaURL(filename: "\(id).png"))
        await inbox.importCaptures(context: context)
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
        #expect(try Data(contentsOf: storage.mediaURL(filename: "\(id).png")) == png())
        #expect(files("json").isEmpty)
    }

    @Test("An interrupted or invalid capture leaves nothing behind")
    func interruptedCapture() throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let start = PageCaptureHost.Message(type: .start, url: "https://example.com", id: UUID())
        #expect(try replies(to: [start, .init(type: .data, data: png())]) == [])
        #expect(try replies(to: [start, .init(type: .data, data: Data("GIF89a".utf8))]) == [.failed])
        #expect(try replies(to: [start, .init(type: .finish)]) == [.failed])
        #expect(try replies(to: [.init(type: .data, data: png())]) == [.failed])
        #expect(try replies(to: [start], truncated: true) == [.failed])
        for fileExtension in ["partial", "png", "json"] { #expect(files(fileExtension).isEmpty) }
    }

    @Test("The extension's first message shows that it is connected")
    func hello() throws {
        defer { IntegrationTestSupport.cleanup(root) }
        #expect(try replies(to: [.init(type: .hello)]) == [.ready])
        #expect(FileManager.default.fileExists(atPath: PageCapture.extensionMarker(in: captures).path))
    }

    @Test("Only web links are kept", arguments: [
        ("https://example.com/a", true), ("http://example.com", true),
        ("file:///tmp/page.html", false), ("chrome-extension://abc/page.html", false)
    ])
    func links(url: String, isKept: Bool) {
        #expect(PageCapture.Details(url: url).link == (isKept ? url : nil))
    }

    @Test("Connecting adds only Snapwell's own file, and only to Chrome's folder")
    func chromeManifest() throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let chrome = root.appendingPathComponent("Google/Chrome", isDirectory: true)
        try FileManager.default.createDirectory(at: chrome, withIntermediateDirectories: true)
        try ChromeSetup.install(in: chrome, helperPath: "/Applications/Snapwell.app/Contents/MacOS/snapwell-mcp")

        let file = chrome.appendingPathComponent("NativeMessagingHosts/co.snapwell.capture.json")
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(manifest["name"] as? String == PageCapture.hostName)
        #expect(manifest["type"] as? String == "stdio")
        #expect(manifest["path"] as? String == "/Applications/Snapwell.app/Contents/MacOS/snapwell-mcp")
        #expect(manifest["allowed_origins"] as? [String] == PageCapture.extensionOrigins)
        #expect(throws: ChromeSetup.SetupError.wrongFolder) { try ChromeSetup.install(in: root, helperPath: "/x") }
    }

    private func image(width: Int, height: Int) throws -> NSImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return NSImage(cgImage: try #require(context.makeImage()), size: NSSize(width: width, height: height))
    }
}
