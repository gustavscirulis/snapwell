import AppKit
import Foundation

/// `snapwell-mcp` ships in Snapwell.app/Contents/MacOS. Claude, ChatGPT and other MCP clients
/// start it and talk JSON-RPC over stdin/stdout, so nothing else may be printed to stdout.
private final class Output: @unchecked Sendable {
    private let lock = NSLock()

    func write(_ message: Data) {
        lock.lock()
        defer { lock.unlock() }
        try? FileHandle.standardOutput.write(contentsOf: message + Data([0x0A]))
    }
}

/// Remembers which app started this helper, so Settings can show it as connected.
private final class Caller: @unchecked Sendable {
    private let lock = NSLock()
    private let activity = LibraryBridge.activity
    private var app: AIAppActivity.App?

    func connected(_ clientName: String) {
        let app = AIAppActivity.App(clientName: clientName)
        // Clients keep stderr in their MCP logs. It shows the name if an app changes it.
        FileHandle.standardError.write(Data("Connected by \(clientName)\n".utf8))
        lock.withLock { self.app = app }
        if let app { activity?.record(.connected, by: app) }
    }

    func usedLibrary() {
        if let app = lock.withLock({ app }) { activity?.record(.used, by: app) }
    }
}

/// `Bundle.main` can resolve to either the tool or the enclosing app, so use the process path.
private func enclosingAppURL() -> URL? {
    var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
    let length = proc_pidpath(getpid(), &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    let app = URL(fileURLWithPath: String(decoding: buffer[..<Int(length)], as: UTF8.self))
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}

private func run() {
    signal(SIGPIPE, SIG_IGN)
    let app = enclosingAppURL()
    // `Bundle(url:)` returns this tool's own bundle here, with its embedded Info.plist, so read the app's file.
    let info = app.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Contents/Info.plist")) }
    let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
    let client = LibraryBridgeClient(socketURL: LibraryBridge.socketURL) {
        guard let app else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }
    let caller = Caller()
    let handler = MCPMessageHandler(version: version, onConnect: { caller.connected($0) }, callTool: {
        let response = client.call($0)
        if !response.isError { caller.usedLibrary() }
        return response
    })
    let output = Output()
    let pending = DispatchGroup()

    // Clients may call several tools at once, and an iCloud download can take a while.
    while let line = readLine() {
        guard !line.isEmpty else { continue }
        DispatchQueue.global(qos: .userInitiated).async(group: pending) {
            if let response = handler.response(to: Data(line.utf8)) {
                output.write(response)
            }
        }
    }
    pending.wait()
}

run()
