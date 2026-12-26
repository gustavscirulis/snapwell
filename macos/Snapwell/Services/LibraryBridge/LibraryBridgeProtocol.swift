import Darwin
import Foundation

/// The private channel between the bundled `snapwell-mcp` helper and the running Mac app.
/// Compiled into both targets. Each connection carries one JSON request and one JSON response,
/// both terminated by a newline.
enum LibraryBridge {
    /// macOS app groups use the team prefix, so the helper needs no provisioning profile.
    static let appGroup = "HJ4HYUU2Y6.co.snapwell"
    static let maxRequestBytes = 64 * 1024
    static let maxResponseBytes = 4 * 1024 * 1024

    /// The file exists while access is switched on, including when Snapwell is closed. The
    /// helper uses that to tell "open Snapwell" apart from "access is off".
    static var socketURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("library.sock")
    }

    static var activity: AIAppActivity? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            .map { AIAppActivity(folder: $0.appendingPathComponent("ai-apps", isDirectory: true)) }
    }
}

/// When each AI app last started the helper and last got an answer from the library. The helper
/// writes it, because an app can connect while Snapwell is closed. Snapwell can't see that an app
/// has removed it, so an old date is the only sign of that.
struct AIAppActivity: Sendable {
    enum App: String, CaseIterable, Sendable {
        case claude, chatGPT

        /// The name an app gives when it connects. The ChatGPT app and Codex share one name and
        /// one settings file. The Claude app also starts a second helper for its agent, named after
        /// the server. Claude Code is set up separately from the Claude app.
        init?(clientName: String) {
            switch clientName.lowercased() {
            case "claude-ai": self = .claude
            case let name where name.hasPrefix("local-agent-mode"): self = .claude
            case "codex-mcp-client": self = .chatGPT
            default: return nil
            }
        }
    }

    enum Event: String, Sendable { case connected, used }

    let folder: URL

    /// Only the file's date matters.
    func record(_ event: Event, by app: App) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data().write(to: file(event, app), options: .atomic)
    }

    func date(of event: Event, by app: App) -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file(event, app).path)
        return attributes?[.modificationDate] as? Date
    }

    private func file(_ event: Event, _ app: App) -> URL {
        folder.appendingPathComponent("\(app.rawValue)-\(event.rawValue)")
    }
}

struct LibraryBridgeRequest: Codable, Equatable, Sendable {
    enum Tool: String, Codable, CaseIterable, Sendable {
        case search = "search_references"
        case get = "get_reference"
        case view = "view_reference"
        case listSpaces = "list_spaces"
        case add = "add_media"
        case updateSpaces = "update_spaces"
        case createSpace = "create_space"
        case deleteSpace = "delete_space"
    }

    var tool: Tool
    var arguments = Arguments()

    struct Arguments: Codable, Equatable, Sendable {
        var query: String?
        var space: String?
        var type: String?
        var limit: Int?
        var id: String?
        var thumbnails: Bool?
        var url: String?
        var unsorted: Bool?
        var offset: Int?
        var ids: [String]?
        var addTo: String?
        var removeFrom: String?
        var name: String?

        enum CodingKeys: String, CodingKey {
            case query, space, type, limit, id, thumbnails, url, unsorted, offset, ids, name
            case addTo = "add_to"
            case removeFrom = "remove_from"
        }
    }
}

struct LibraryBridgeResponse: Codable, Equatable, Sendable {
    var text: String
    var jpeg: Data?
    var isError = false

    static func failure(_ message: String) -> Self {
        Self(text: message, isError: true)
    }
}

enum LibraryBridgeSocket {
    struct SocketError: Error, Equatable {
        let code: Int32
        static var last: SocketError { SocketError(code: errno) }
    }

    static func make() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw SocketError.last }
        configure(descriptor)
        return descriptor
    }

    /// A closed peer must surface as an error, not terminate the process with SIGPIPE.
    static func configure(_ descriptor: Int32) {
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    static func setTimeout(_ seconds: Int, on descriptor: Int32) {
        var value = timeval(tv_sec: seconds, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &value, size)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &value, size)
    }

    static func bind(_ descriptor: Int32, to url: URL) throws {
        try withAddress(url) { address, length in
            guard Darwin.bind(descriptor, address, length) == 0 else { throw SocketError.last }
        }
    }

    static func connect(_ descriptor: Int32, to url: URL) throws {
        try withAddress(url) { address, length in
            guard Darwin.connect(descriptor, address, length) == 0 else { throw SocketError.last }
        }
    }

    static func writeLine(_ data: Data, to descriptor: Int32) throws {
        var line = data
        line.append(0x0A)
        try line.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw SocketError.last }
                offset += count
            }
        }
    }

    static func readLine(from descriptor: Int32, maxBytes: Int) throws -> Data {
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw count == 0 ? SocketError(code: ECONNRESET) : SocketError.last }
            if let end = chunk[..<count].firstIndex(of: 0x0A) {
                line.append(contentsOf: chunk[..<end])
                guard line.count <= maxBytes else { throw SocketError(code: EMSGSIZE) }
                return line
            }
            line.append(contentsOf: chunk[..<count])
            guard line.count <= maxBytes else { throw SocketError(code: EMSGSIZE) }
        }
    }

    private static func withAddress(
        _ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Void
    ) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(url.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw SocketError(code: ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}
