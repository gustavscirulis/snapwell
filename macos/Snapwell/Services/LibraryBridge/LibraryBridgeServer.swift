import Foundation

/// Answers the bundled MCP helper while the user has AI app access switched on.
@Observable
@MainActor
final class LibraryBridgeServer {
    typealias Handler = @MainActor @Sendable (LibraryBridgeRequest) async -> LibraryBridgeResponse

    static let enabledKey = "aiAppAccessEnabled"

    private(set) var isRunning = false
    @ObservationIgnored private let socketURL: URL?
    @ObservationIgnored private let handler: Handler
    @ObservationIgnored private var source: (any DispatchSourceRead)?

    init(socketURL: URL?, handler: @escaping Handler) {
        self.socketURL = socketURL
        self.handler = handler
    }

    /// Returns false when the channel could not be opened.
    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        if enabled { return start() }
        source?.cancel()
        source = nil
        isRunning = false
        if let socketURL { unlink(socketURL.path) }
        return true
    }

    private func start() -> Bool {
        guard !isRunning else { return true }
        guard let socketURL else { return false }
        do {
            source = try Self.listen(at: socketURL, handler: handler)
            isRunning = true
        } catch {
            print("[LibraryBridge] Could not start: \(error)")
        }
        return isRunning
    }

    /// Nonisolated so the dispatch callbacks below don't inherit main-actor isolation.
    private nonisolated static func listen(at url: URL, handler: @escaping Handler) throws -> any DispatchSourceRead {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let listener = try LibraryBridgeSocket.make()
        do {
            // A previous run leaves its socket file behind.
            unlink(url.path)
            try LibraryBridgeSocket.bind(listener, to: url)
            guard chmod(url.path, 0o600) == 0,
                  fcntl(listener, F_SETFL, O_NONBLOCK) == 0,
                  Darwin.listen(listener, 16) == 0 else { throw LibraryBridgeSocket.SocketError.last }
        } catch {
            close(listener)
            throw error
        }

        let queue = DispatchQueue(label: "co.snapwell.library-bridge")
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        source.setEventHandler {
            while true {
                let connection = accept(listener, nil, nil)
                guard connection >= 0 else { return }
                DispatchQueue.global(qos: .userInitiated).async { serve(connection, handler: handler) }
            }
        }
        source.setCancelHandler { close(listener) }
        source.resume()
        return source
    }

    private nonisolated static func serve(_ connection: Int32, handler: @escaping Handler) {
        LibraryBridgeSocket.configure(connection)
        // Accepted sockets inherit the listener's non-blocking mode on macOS.
        _ = fcntl(connection, F_SETFL, 0)
        LibraryBridgeSocket.setTimeout(10, on: connection)

        guard let line = try? LibraryBridgeSocket.readLine(from: connection, maxBytes: LibraryBridge.maxRequestBytes),
              let request = try? JSONDecoder().decode(LibraryBridgeRequest.self, from: line) else {
            close(connection)
            return
        }
        Task {
            let response = await handler(request)
            DispatchQueue.global(qos: .userInitiated).async {
                defer { close(connection) }
                guard let data = try? JSONEncoder().encode(response) else { return }
                try? LibraryBridgeSocket.writeLine(data, to: connection)
            }
        }
    }
}
