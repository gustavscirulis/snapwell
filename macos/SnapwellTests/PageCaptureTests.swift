import AppKit
import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import Snapwell

@Suite("Page capture")
struct PageCaptureTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("PageCaptureTests-\(UUID().uuidString)", isDirectory: true)

    private var captures: URL { root.appendingPathComponent("captures", isDirectory: true) }

    private static let origin = "chrome-extension://abcdefghijklmnopabcdefghijklmnop"
    private static let token = String(repeating: "a", count: 64)

    /// A request as the browser sends it, and what the server wrote back.
    private actor Stream: PageCaptureStream {
        private var parts: [Data]
        private(set) var response = Data()

        init(_ parts: [Data]) { self.parts = parts }
        func receive() -> Data? { parts.isEmpty ? nil : parts.removeFirst() }
        func send(_ data: Data) { response += data }
    }

    private struct Answer {
        var status: Int
        var body: Data
    }

    @MainActor private func makeAccess() throws -> PageCaptureAccess {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return PageCaptureAccess(file: root.appendingPathComponent("page-capture.json"))
    }

    @MainActor private func makeServer(
        _ access: PageCaptureAccess, importTimeout: TimeInterval = 0.2, importCapture: @escaping @MainActor () -> Void = {}
    ) -> PageCaptureServer {
        PageCaptureServer(
            folder: captures, access: access, origins: [Self.origin], importTimeout: importTimeout,
            importCapture: importCapture)
    }

    /// Sends a request in two parts. A header set to nil is left out.
    @MainActor private func send(
        _ path: String, to server: PageCaptureServer, method: String = "POST", body: Data = Data(),
        headers changes: [String: String?] = [:], cutAt end: Int? = nil
    ) async throws -> Answer {
        var headers: [String: String?] = [
            "Host": "127.0.0.1:47561", "Origin": Self.origin, "Authorization": "Bearer \(Self.token)",
            "Content-Length": "\(body.count)", "X-Page-URL": "https%3A%2F%2Fexample.com%2Fpage%3Fa%3D1"
        ]
        headers.merge(changes) { $1 }
        let lines = ["\(method) \(path) HTTP/1.1"] + headers.compactMap { name, value in value.map { "\(name): \($0)" } }
        let request = (Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body).prefix(end ?? .max)
        let stream = Stream([Data(request.prefix(request.count - 5)), Data(request.suffix(5))])
        await server.serve(stream, port: 47_561)

        let response = await stream.response
        let separator = try #require(response.range(of: Data("\r\n\r\n".utf8)))
        let head = String(decoding: response[..<separator.lowerBound], as: UTF8.self)
        #expect(!head.lowercased().contains("access-control"))
        return Answer(
            status: try #require(Int(head.split(separator: " ")[1])), body: Data(response[separator.upperBound...]))
    }

    private func reply(_ answer: Answer) throws -> PageCaptureServer.CaptureReply.Status {
        #expect(answer.status == 200)
        return try JSONDecoder().decode(PageCaptureServer.CaptureReply.self, from: answer.body).status
    }

    private func files(_ fileExtension: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: captures, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == fileExtension }
    }

    private func png() throws -> Data {
        let image = try #require(try image(width: 20, height: 60).cgImage(forProposedRect: nil, context: nil, hints: nil))
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    @Test("A capture is stored whole and imported once with its link")
    @MainActor func capture() async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let access = try makeAccess()
        try access.startAdding("dia")
        #expect(try access.connect(token: Self.token))
        let image = try png()
        let path = "/captures/\(UUID().uuidString)"
        let server = makeServer(access)
        #expect(try reply(await send(path, to: server, body: image)) == .waiting)
        // Trying again while the first is still waiting changes nothing.
        #expect(try reply(await send(path, to: server, body: image)) == .waiting)
        #expect(files("png").count == 1)
        #expect(files("partial").isEmpty)
        #expect(try Data(contentsOf: #require(files("png").first)) == image)

        let context = ModelContext(try TestContainer.create())
        let storage = MediaStorageService(baseURL: root.appendingPathComponent("library", isDirectory: true))
        let inbox = PageCaptureInbox(folder: captures, importService: ImportService(
            storage: storage, sidecarService: MetadataSidecarService(storage: storage)))
        inbox.start(context: context)
        // Trying again after it was imported doesn't add it twice, and says that it's saved.
        let importingServer = makeServer(access, importTimeout: 20) { inbox.scan() }
        #expect(try reply(await send(path, to: importingServer, body: image)) == .saved)

        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1)
        #expect(items.first?.sourceURL == "https://example.com/page?a=1")
        #expect(files("png").isEmpty)
        #expect(files("json").isEmpty)
    }

    @Test("A capture that arrives before the library is available waits without touching it")
    @MainActor func unavailableLibrary() async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let access = try makeAccess()
        try access.startAdding("dia")
        #expect(try access.connect(token: Self.token))
        let library = root.appendingPathComponent("library", isDirectory: true)
        func importService() -> ImportService {
            let storage = MediaStorageService(baseURL: library)
            return ImportService(storage: storage, sidecarService: MetadataSidecarService(storage: storage))
        }
        let inbox = PageCaptureInbox(folder: captures, importService: importService())
        let server = makeServer(access) { inbox.scan() }
        #expect(try reply(await send("/captures/\(UUID().uuidString)", to: server, body: png())) == .waiting)
        #expect(!FileManager.default.fileExists(atPath: library.path))
        #expect(files("json").count == 1)

        let context = ModelContext(try TestContainer.create())
        await inbox.importCaptures(context: context)
        #expect(try context.fetchCount(FetchDescriptor<MediaItem>()) == 1)
    }

    @Test("Websites, other extensions and unknown browsers can't save or learn anything", arguments: [
        ["Origin": "https://example.com"], ["Origin": nil], ["Origin": "null"],
        ["Origin": "chrome-extension://ponmlkjihgfedcbaponmlkjihgfedcba"], ["Host": "example.com:47561"], ["Host": nil]
    ] as [[String: String?]])
    @MainActor func otherSenders(headers: [String: String?]) async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let access = try makeAccess()
        try access.startAdding("dia")
        let server = makeServer(access)
        let challenge = Data(Self.token.utf8)
        for path in ["/hello", "/connect", "/captures/\(UUID().uuidString)"] {
            let answer = try await send(path, to: server, body: challenge, headers: headers)
            #expect(answer.status == 403)
            #expect(answer.body.isEmpty)
        }
        #expect(access.addedBrowsers.isEmpty)
        for method in ["GET", "OPTIONS"] {
            #expect(try await send("/hello", to: server, method: method).status == 403)
        }
    }

    @Test("Adding lets in one new browser, and others only when allowed")
    @MainActor func access() async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let access = try makeAccess()
        let server = makeServer(access)
        let path = "/captures/\(UUID().uuidString)"
        let other: [String: String?] = ["Authorization": "Bearer \(String(repeating: "b", count: 64))"]
        #expect(try await send("/connect", to: server).status == 403)

        try access.startAdding("dia")
        #expect(try await send(path, to: server, body: png()).status == 403)
        #expect(try await send("/connect", to: server).status == 200)
        #expect(try await send("/connect", to: server).status == 200)
        #expect(access.addedBrowsers == ["dia"])
        #expect(!access.isAdding("dia"))
        #expect(access.waitingBrowser == nil)
        #expect(try await send("/connect", to: server, headers: other).status == 403)
        #expect(try await send(path, to: server, body: png(), headers: other).status == 403)
        #expect(files("png").isEmpty)

        try access.allowWaitingBrowser()
        #expect(access.waitingBrowser == nil)
        #expect(try await send(path, to: server, body: png(), headers: other).status == 200)

        // The browser that was added first doesn't end the wait for the next one.
        try access.startAdding("chrome")
        #expect(try await send("/connect", to: server).status == 200)
        #expect(access.isAdding("chrome"))
        #expect(try await send("/connect", to: server, headers: other).status == 200)
        #expect(access.addedBrowsers == ["dia", "chrome"])

        try access.turnOff()
        #expect(try await send("/connect", to: server).status == 403)
        #expect(try await send(path, to: server, body: png()).status == 403)
        // Too late after clicking Add.
        try access.startAdding("dia", now: .now.addingTimeInterval(-PageCaptureAccess.addingPeriod - 1))
        #expect(try !access.connect(token: Self.token))
        #expect(access.waitingBrowser != nil)
    }

    @Test("Snapwell proves who it is, for one port and one question")
    @MainActor func proof() async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let access = try makeAccess()
        let answer = try await send("/hello", to: makeServer(access), body: Data(Self.token.utf8))
        let proof = try JSONDecoder().decode(PageCaptureAccess.Proof.self, from: answer.body)
        let key = try P256.Signing.PublicKey(x963Representation: proof.key)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: proof.signature)
        #expect(key.isValidSignature(signature, for: Data("snapwell-capture|47561|\(Self.token)".utf8)))
        #expect(!key.isValidSignature(signature, for: Data("snapwell-capture|47562|\(Self.token)".utf8)))
        // The extension remembers the key.
        #expect(try makeAccess().proof(challenge: "x", port: 1).key == proof.key)
        #expect(try await send("/hello", to: makeServer(access), body: Data("short".utf8)).status == 400)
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
    @MainActor func interruptedCapture() async throws {
        defer { IntegrationTestSupport.cleanup(root) }
        let access = try makeAccess()
        try access.startAdding("dia")
        #expect(try access.connect(token: Self.token))
        let server = makeServer(access)
        let path = "/captures/\(UUID().uuidString)"
        let image = try png()
        #expect(try await send(path, to: server, body: image, headers: ["Content-Length": "\(image.count + 1)"]).status == 400)
        #expect(try await send(path, to: server, body: image, headers: ["Content-Length": "\(image.count - 1)"]).status == 400)
        #expect(try await send(path, to: server, body: image, headers: ["Content-Length": "-1"]).status == 400)
        #expect(try await send(path, to: server, body: image, headers: ["Transfer-Encoding": "chunked"]).status == 400)
        #expect(try await send(path, to: server, body: Data("GIF89a, not a PNG".utf8)).status == 400)
        #expect(try await send(path, to: server).status == 400)
        #expect(try await send(path, to: server, body: image, headers: ["X-Page-URL": nil]).status == 400)
        #expect(try await send("/captures/../library", to: server, body: image).status == 400)
        #expect(try await send(path, to: server, body: image, cutAt: 40).status == 400)
        for fileExtension in ["partial", "png", "json"] { #expect(files(fileExtension).isEmpty) }
    }

    @Test("Only web links are kept", arguments: [
        ("https://example.com/a", true), ("http://example.com", true),
        ("file:///tmp/page.html", false), ("chrome-extension://abc/page.html", false)
    ])
    func links(url: String, isKept: Bool) {
        #expect(PageCapture.Details(url: url).link == (isKept ? url : nil))
    }

    private func image(width: Int, height: Int) throws -> NSImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return NSImage(cgImage: try #require(context.makeImage()), size: NSSize(width: width, height: height))
    }
}
