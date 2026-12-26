import Foundation

/// Hands full-page captures from the Chrome extension to the Mac app through a folder in the shared
/// app group. Compiled into the app and into the bundled helper that Chrome starts.
enum PageCapture {
    static let hostName = "co.snapwell.capture"
    /// The ID of `extension/` when it's loaded from a folder. The key in its manifest keeps it the same.
    static let developmentExtensionID = "njcbcmccglkccegdephkpohhgnchlmfe"
    /// The Chrome Web Store assigns this when the extension is first uploaded.
    static let storeExtensionID: String? = nil

    static var extensionOrigins: [String] {
        [storeExtensionID, developmentExtensionID].compactMap { $0 }.map { "chrome-extension://\($0)/" }
    }

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: LibraryBridge.appGroup)?
            .appendingPathComponent("captures", isDirectory: true)
    }

    /// Exists once the extension has reached this Mac's helper.
    static func extensionMarker(in folder: URL) -> URL {
        folder.appendingPathComponent("extension-connected")
    }

    /// Saved next to the image, and written last, so a capture is complete when this exists.
    struct Details: Codable, Equatable, Sendable {
        var url: String

        /// Only web pages have a link worth keeping.
        var link: String? {
            guard let scheme = URL(string: url)?.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
                return nil
            }
            return url
        }
    }
}

/// Speaks Chrome's native messaging format over stdin and stdout: each message is JSON after its
/// length as four bytes. Images arrive in parts because Chrome limits the size of one message.
struct PageCaptureHost {
    struct Message: Codable, Equatable {
        enum Kind: String, Codable { case hello, start, data, finish }
        var type: Kind
        var url: String?
        /// Stays the same when the extension sends a capture again, so it's added only once.
        var id: UUID?
        /// Base64 in JSON.
        var data: Data?
    }

    struct Reply: Codable, Equatable {
        enum Status: String, Codable {
            case ready
            /// In the library.
            case saved
            /// Stored safely, and added the next time Snapwell can.
            case waiting
            case failed
        }
        var status: Status
    }

    enum HostError: Error { case invalidMessage, tooLarge, unexpectedMessage }

    static let maxMessageBytes = 64 * 1024 * 1024
    static let maxImageBytes = 300 * 1024 * 1024
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    let folder: URL
    /// How long to wait for the app to import a capture, including the time it takes to open.
    var importTimeout: TimeInterval = 25
    let openApp: () -> Void

    /// Returns when Chrome closes the connection.
    func run(input: FileHandle, output: FileHandle) {
        var capture: PartialCapture?
        defer { capture?.discard() }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            while let message = try Self.readMessage(from: input) {
                switch message.type {
                case .hello:
                    try Data().write(to: PageCapture.extensionMarker(in: folder))
                    try Self.write(Reply(status: .ready), to: output)
                case .start:
                    guard capture == nil, let url = message.url, let id = message.id else { throw HostError.unexpectedMessage }
                    capture = try PartialCapture(folder: folder, id: id.uuidString, url: url)
                case .data:
                    guard let data = message.data, capture != nil else { throw HostError.unexpectedMessage }
                    try capture?.append(data)
                case .finish:
                    guard let finished = capture else { throw HostError.unexpectedMessage }
                    let details = try finished.publish()
                    capture = nil
                    openApp()
                    try Self.write(Reply(status: waitForImport(of: details) ? .saved : .waiting), to: output)
                }
            }
        } catch {
            FileHandle.standardError.write(Data("[PageCaptureHost] \(error)\n".utf8))
            try? Self.write(Reply(status: .failed), to: output)
        }
    }

    /// The app removes the details once the capture is in the library.
    private func waitForImport(of details: URL) -> Bool {
        let deadline = Date().addingTimeInterval(importTimeout)
        while FileManager.default.fileExists(atPath: details.path) {
            guard Date() < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }

    private struct PartialCapture {
        let folder: URL
        let id: String
        let details: PageCapture.Details
        let partialFile: URL
        let handle: FileHandle
        var size = 0

        init(folder: URL, id: String, url: String) throws {
            self.folder = folder
            self.id = id
            details = PageCapture.Details(url: url)
            partialFile = folder.appendingPathComponent("\(id).partial")
            try Data().write(to: partialFile)
            handle = try FileHandle(forWritingTo: partialFile)
        }

        mutating func append(_ data: Data) throws {
            if size == 0, !data.starts(with: PageCaptureHost.pngSignature) { throw HostError.invalidMessage }
            size += data.count
            guard size <= PageCaptureHost.maxImageBytes else { throw HostError.tooLarge }
            try handle.write(contentsOf: data)
        }

        func publish() throws -> URL {
            guard size > 0 else { throw HostError.invalidMessage }
            try handle.close()
            let image = folder.appendingPathComponent("\(id).png")
            let detailsFile = folder.appendingPathComponent("\(id).json")
            // Sent before, and still waiting for the app.
            if FileManager.default.fileExists(atPath: detailsFile.path) {
                try FileManager.default.removeItem(at: partialFile)
                return detailsFile
            }
            try? FileManager.default.removeItem(at: image)
            try FileManager.default.moveItem(at: partialFile, to: image)
            do {
                try JSONEncoder().encode(details).write(to: detailsFile, options: .atomic)
            } catch {
                try? FileManager.default.removeItem(at: image)
                throw error
            }
            return detailsFile
        }

        func discard() {
            try? handle.close()
            try? FileManager.default.removeItem(at: partialFile)
        }
    }

    // MARK: - Messages

    static func readMessage(from input: FileHandle) throws -> Message? {
        guard let header = try read(4, from: input) else { return nil }
        let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard length <= maxMessageBytes else { throw HostError.tooLarge }
        guard let body = try read(length, from: input) else { throw HostError.invalidMessage }
        return try JSONDecoder().decode(Message.self, from: body)
    }

    static func write(_ value: some Encodable, to output: FileHandle) throws {
        let body = try JSONEncoder().encode(value)
        let header = withUnsafeBytes(of: UInt32(body.count)) { Data($0) }
        try output.write(contentsOf: header + body)
    }

    /// Returns nil when the connection ended before the first byte.
    private static func read(_ count: Int, from input: FileHandle) throws -> Data? {
        var data = Data()
        while data.count < count {
            guard let part = try input.read(upToCount: count - data.count), !part.isEmpty else {
                guard data.isEmpty else { throw HostError.invalidMessage }
                return nil
            }
            data.append(part)
        }
        return data
    }
}
