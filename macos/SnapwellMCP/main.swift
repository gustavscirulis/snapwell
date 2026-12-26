import AppKit
import Foundation

/// `snapwell-mcp` ships in Snapwell.app/Contents/MacOS. Claude, ChatGPT and other MCP clients
/// start it and talk JSON-RPC over stdin/stdout, so nothing else may be printed to stdout.
/// Chrome starts it with the extension's address to save a page, and uses its own message format.
private final class Output: @unchecked Sendable {
    private let lock = NSLock()

    func write(_ message: Data) {
        lock.lock()
        defer { lock.unlock() }
        try? FileHandle.standardOutput.write(contentsOf: message + Data([0x0A]))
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

/// `Bundle(url:)` returns this tool's own bundle here, with its embedded Info.plist, so read the app's file.
private func info(of app: URL?) -> NSDictionary? {
    app.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Contents/Info.plist")) }
}

private func open(_ app: URL) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.addsToRecentItems = false
    NSWorkspace.shared.openApplication(at: app, configuration: configuration)
}

private func runPageCapture() {
    guard let folder = PageCapture.folder else { return }
    PageCaptureHost(folder: folder) {
        // Opening an app that is already running can bring back a window the user closed.
        guard let app = enclosingAppURL(), let bundleID = info(of: app)?["CFBundleIdentifier"] as? String,
              NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return }
        open(app)
    }.run(input: .standardInput, output: .standardOutput)
}

private func run() {
    signal(SIGPIPE, SIG_IGN)
    if CommandLine.arguments.contains(where: PageCapture.extensionOrigins.contains) {
        return runPageCapture()
    }
    let app = enclosingAppURL()
    let version = info(of: app)?["CFBundleShortVersionString"] as? String ?? "1.0"
    let client = LibraryBridgeClient(socketURL: LibraryBridge.socketURL) {
        if let app { open(app) }
    }
    let handler = MCPMessageHandler(version: version, callTool: { client.call($0) })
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
