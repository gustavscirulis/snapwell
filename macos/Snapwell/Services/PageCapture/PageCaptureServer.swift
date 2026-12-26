import Foundation
import Network

/// Receives full-page captures from the browser extension over HTTP, only from this Mac and only while
/// the user has it on. Websites can send requests to this address too, so everything is refused unless it
/// comes from the extension's own address and, beyond the first greeting, from a browser the user allowed.
@MainActor
final class PageCaptureServer {
    static let shared = PageCaptureServer(
        folder: AutomationEnvironment.isEnabled ? nil : PageCaptureInbox.defaultFolder, access: .shared,
        importCapture: { PageCaptureInbox.shared.scan() })

    /// The extension tries the same ones. More than one, because another program or user may have the first.
    static let ports: [UInt16] = [47_561, 47_562, 47_563]
    nonisolated static let maxImageBytes = 300 * 1024 * 1024
    private nonisolated static let maxHeadBytes = 64 * 1024
    private nonisolated static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    private let folder: URL?
    private let access: PageCaptureAccess
    private let origins: [String]
    /// How long the extension waits to hear that a capture is in the library.
    private let importTimeout: TimeInterval
    private let importCapture: @MainActor () -> Void
    private var listener: NWListener?
    private var openConnections = 0

    init(
        folder: URL?, access: PageCaptureAccess, origins: [String] = PageCapture.extensionOrigins,
        importTimeout: TimeInterval = 15, importCapture: @escaping @MainActor () -> Void
    ) {
        self.folder = folder
        self.access = access
        self.origins = origins
        self.importTimeout = importTimeout
        self.importCapture = importCapture
    }

    /// Starts or stops to match the setting. Safe to call again.
    func update() {
        access.refresh()
        guard folder != nil, PageCapture.isAvailable, access.isOn else {
            listener?.cancel()
            listener = nil
            return
        }
        if listener == nil { listen(on: Self.ports[...]) }
    }

    private func listen(on ports: ArraySlice<UInt16>) {
        guard let number = ports.first, let port = NWEndpoint.Port(rawValue: number) else {
            print("[PageCaptureServer] No free port")
            return
        }
        let parameters = NWParameters.tcp
        // Never reachable from the network.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        guard let listener = try? NWListener(using: parameters) else {
            return listen(on: ports.dropFirst())
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            let error: NWError
            switch state {
            case .failed(let reason), .waiting(let reason): error = reason
            default: return
            }
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { return }
                print("[PageCaptureServer] Port \(number): \(error)")
                listener.cancel()
                self.listener = nil
                self.listen(on: ports.dropFirst())
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self else { return connection.cancel() }
                self.accept(connection, port: number)
            }
        }
        listener.start(queue: .global(qos: .userInitiated))
    }

    private func accept(_ connection: NWConnection, port: UInt16) {
        guard openConnections < 16 else { return connection.cancel() }
        openConnections += 1
        connection.start(queue: .global(qos: .userInitiated))
        // A connection that stops sending is closed.
        let timeout = Task {
            try await Task.sleep(for: .seconds(90))
            connection.cancel()
        }
        Task {
            await serve(NetworkStream(connection: connection), port: port)
            timeout.cancel()
            connection.cancel()
            openConnections -= 1
        }
    }

    // MARK: - Requests

    struct Response: Equatable {
        var status: String
        var body = Data()

        static let refused = Response(status: "403 Forbidden")
        static let invalid = Response(status: "400 Bad Request")
        static let failed = Response(status: "500 Internal Server Error")

        /// Without CORS headers, so no website can read an answer.
        var data: Data {
            Data("""
            HTTP/1.1 \(status)\r
            Content-Type: application/json\r
            Content-Length: \(body.count)\r
            Cache-Control: no-store\r
            Connection: close\r
            \r

            """.utf8) + body
        }
    }

    struct CaptureReply: Codable, Equatable {
        enum Status: String, Codable {
            /// In the library.
            case saved
            /// Stored safely, and added the next time Snapwell can.
            case waiting
        }
        var status: Status
    }

    /// Answers the one request that each connection carries.
    func serve(_ stream: some PageCaptureStream, port: UInt16) async {
        let response: Response
        do {
            response = try await answer(stream, port: port)
        } catch {
            print("[PageCaptureServer] \(error)")
            response = .failed
        }
        try? await stream.send(response.data)
    }

    private func answer(_ stream: some PageCaptureStream, port: UInt16) async throws -> Response {
        guard let body = try await PageCaptureBody(reading: stream, maxHeadBytes: Self.maxHeadBytes) else {
            return .invalid
        }
        let head = body.head
        // The host differs when a website's own domain points at this Mac.
        guard head.method == "POST", head["host"] == "127.0.0.1:\(port)",
              let origin = head["origin"], origins.contains(origin) else { return .refused }

        if head.path == "/hello" {
            guard (16...128).contains(body.length), let data = try await body.readAll(),
                  let challenge = String(data: data, encoding: .utf8) else { return .invalid }
            return Response(
                status: "200 OK", body: try JSONEncoder().encode(access.proof(challenge: challenge, port: port)))
        }

        guard let authorization = head["authorization"], authorization.hasPrefix("Bearer ") else { return .refused }
        let token = String(authorization.dropFirst("Bearer ".count))
        guard (32...128).contains(token.count) else { return .refused }
        if head.path == "/connect" {
            return try access.connect(token: token) ? Response(status: "200 OK") : .refused
        }

        guard access.isAllowed(token: token) else { return .refused }
        guard head.path.hasPrefix("/captures/"), let id = UUID(uuidString: String(head.path.dropFirst("/captures/".count))),
              let url = head["x-page-url"]?.removingPercentEncoding,
              (1...Self.maxImageBytes).contains(body.length), let folder else { return .invalid }
        return try await receive(body, id: id.uuidString, details: PageCapture.Details(url: url), folder: folder)
    }

    private func receive(
        _ body: PageCaptureBody<some PageCaptureStream>, id: String, details: PageCapture.Details, folder: URL
    ) async throws -> Response {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partialFile = folder.appendingPathComponent("\(UUID().uuidString).partial")
        // Does nothing once the file has its final name.
        defer { try? FileManager.default.removeItem(at: partialFile) }
        guard try await body.write(to: partialFile, startingWith: Self.pngSignature) else { return .invalid }

        let image = folder.appendingPathComponent("\(id).png")
        let detailsFile = folder.appendingPathComponent("\(id).json")
        // Otherwise it was sent before, and is still waiting to be imported.
        if !FileManager.default.fileExists(atPath: detailsFile.path) {
            try? FileManager.default.removeItem(at: image)
            try FileManager.default.moveItem(at: partialFile, to: image)
            do {
                try JSONEncoder().encode(details).write(to: detailsFile, options: .atomic)
            } catch {
                try? FileManager.default.removeItem(at: image)
                throw error
            }
        }
        importCapture()

        // The inbox removes the details once the capture is in the library.
        let deadline = Date().addingTimeInterval(importTimeout)
        while FileManager.default.fileExists(atPath: detailsFile.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let isSaved = !FileManager.default.fileExists(atPath: detailsFile.path)
        return Response(
            status: "200 OK", body: try JSONEncoder().encode(CaptureReply(status: isSaved ? .saved : .waiting)))
    }
}

/// The bytes of one connection.
protocol PageCaptureStream: Sendable {
    /// Returns nil at the end.
    func receive() async throws -> Data?
    func send(_ data: Data) async throws
}

private struct NetworkStream: PageCaptureStream {
    let connection: NWConnection

    func receive() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024 * 1024) { data, _, _, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
}

/// The first line and headers of an HTTP request.
struct PageCaptureRequestHead: Equatable, Sendable {
    let method: String
    let path: String
    private let headers: [String: String]

    init?(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].components(separatedBy: " ")
        guard first.count == 3, first[2] == "HTTP/1.1" else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].lowercased()
            // Browsers send each of the headers used here once.
            guard headers[name] == nil else { return nil }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        method = first[0]
        path = first[1]
        self.headers = headers
    }

    /// Names are lowercase.
    subscript(name: String) -> String? { headers[name] }
}

/// Reads a request's head at once and its body when asked, off the main actor.
struct PageCaptureBody<Stream: PageCaptureStream>: Sendable {
    let head: PageCaptureRequestHead
    let length: Int
    private let stream: Stream
    /// The part of the body that arrived with the head.
    private let start: Data

    /// Returns nil if this isn't a request that a browser sends.
    nonisolated init?(reading stream: Stream, maxHeadBytes: Int) async throws {
        var data = Data()
        let separator = Data("\r\n\r\n".utf8)
        var end = data.range(of: separator)
        while end == nil {
            guard data.count <= maxHeadBytes, let part = try await stream.receive() else { return nil }
            data.append(part)
            end = data.range(of: separator)
        }
        guard let end, end.lowerBound <= maxHeadBytes, let head = PageCaptureRequestHead(data[..<end.lowerBound]),
              head["transfer-encoding"] == nil, let length = Int(head["content-length"] ?? "0"), length >= 0,
              data.count - end.upperBound <= length else { return nil }
        self.head = head
        self.length = length
        self.stream = stream
        start = Data(data[end.upperBound...])
    }

    /// Returns nil if the connection ended early. Use only for short bodies.
    nonisolated func readAll() async throws -> Data? {
        var data = start
        while data.count < length {
            guard let part = try await stream.receive() else { return nil }
            data.append(part)
        }
        return data.count == length ? data : nil
    }

    /// Returns false if the connection ended early or the file doesn't start as expected.
    nonisolated func write(to file: URL, startingWith signature: Data) async throws -> Bool {
        var beginning = start
        while beginning.count < min(signature.count, length) {
            guard let part = try await stream.receive() else { return false }
            beginning.append(part)
        }
        guard beginning.starts(with: signature) else { return false }

        try beginning.write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var written = beginning.count
        while written < length {
            guard let part = try await stream.receive() else { return false }
            written += part.count
            guard written <= length else { return false }
            try handle.write(contentsOf: part)
        }
        return written == length
    }
}
