import Foundation

/// Used by the helper to reach the app. Opens Snapwell once when access is on but it isn't running.
struct LibraryBridgeClient: Sendable {
    static let accessOffMessage =
        "Snapwell isn't sharing its library. Open Snapwell > Settings > AI Apps and turn on access."
    static let unavailableMessage = "Snapwell didn't respond. Open Snapwell on this Mac and try again."

    let socketURL: URL?
    var launchTimeout: TimeInterval = 20
    var responseTimeout = 60
    let launchApp: @Sendable () -> Void

    func call(_ request: LibraryBridgeRequest) -> LibraryBridgeResponse {
        guard let socketURL, FileManager.default.fileExists(atPath: socketURL.path) else {
            return .failure(Self.accessOffMessage)
        }

        let deadline = Date().addingTimeInterval(launchTimeout)
        var launched = false
        while true {
            do {
                return try send(request, to: socketURL)
            } catch let error as LibraryBridgeSocket.SocketError
                        where [ECONNREFUSED, ENOENT].contains(error.code) && Date() < deadline {
                if !launched {
                    launched = true
                    launchApp()
                }
                Thread.sleep(forTimeInterval: 0.25)
            } catch {
                return .failure(Self.unavailableMessage)
            }
        }
    }

    private func send(_ request: LibraryBridgeRequest, to url: URL) throws -> LibraryBridgeResponse {
        let descriptor = try LibraryBridgeSocket.make()
        defer { close(descriptor) }
        LibraryBridgeSocket.setTimeout(responseTimeout, on: descriptor)
        try LibraryBridgeSocket.connect(descriptor, to: url)
        try LibraryBridgeSocket.writeLine(JSONEncoder().encode(request), to: descriptor)
        let line = try LibraryBridgeSocket.readLine(from: descriptor, maxBytes: LibraryBridge.maxResponseBytes)
        return try JSONDecoder().decode(LibraryBridgeResponse.self, from: line)
    }
}
