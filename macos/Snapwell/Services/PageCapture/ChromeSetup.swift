import AppKit
import Foundation

/// Lets the Chrome extension start the helper inside this copy of Snapwell.
@MainActor
enum ChromeSetup {
    enum SetupError: LocalizedError, Equatable {
        case chromeNotInstalled
        case wrongFolder

        var errorDescription: String? {
            switch self {
            case .chromeNotInstalled: "Install Google Chrome, then try again."
            case .wrongFolder: "Choose the folder named Chrome. Open Chrome once if you don't see it."
            }
        }
    }

    enum State { case notConnected, needsExtension, connected }

    static let bundleID = "com.google.Chrome"
    private static let connectedHelperKey = "chromeHelperPath"

    /// Until the extension is in the Chrome Web Store, only development builds can set it up.
    static var isAvailable: Bool {
        #if DEBUG
        true
        #else
        PageCapture.storeExtensionID != nil
        #endif
    }

    static var state: State {
        // Chrome holds the helper's full path, so it needs connecting again if Snapwell moved.
        guard UserDefaults.standard.string(forKey: connectedHelperKey) == AIAppSetup.helperURL.path else {
            return .notConnected
        }
        guard !AutomationEnvironment.isEnabled, let folder = PageCapture.folder,
              FileManager.default.fileExists(atPath: PageCapture.extensionMarker(in: folder).path) else {
            return .needsExtension
        }
        return .connected
    }

    /// The sandbox only lets Snapwell write to Chrome's folder after the user picks it. Then opens
    /// the extension's page, where Chrome shows its own Add button. Returns false if cancelled.
    static func connect() async throws -> Bool {
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw SetupError.chromeNotInstalled
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = AIAppSetup.realHomeDirectory
            .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
        panel.message = "Click Allow to let Chrome save pages to Snapwell."
        panel.prompt = "Allow"
        guard await panel.begin() == .OK, let folder = panel.url else { return false }
        try install(in: folder, helperPath: AIAppSetup.helperURL.path)
        UserDefaults.standard.set(AIAppSetup.helperURL.path, forKey: connectedHelperKey)

        if state != .connected, let id = PageCapture.storeExtensionID,
           let page = URL(string: "https://chromewebstore.google.com/detail/\(id)") {
            _ = try await NSWorkspace.shared.open(
                [page], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        }
        return true
    }

    nonisolated static func install(in chromeFolder: URL, helperPath: String) throws {
        guard chromeFolder.lastPathComponent == "Chrome",
              chromeFolder.deletingLastPathComponent().lastPathComponent == "Google" else {
            throw SetupError.wrongFolder
        }
        let folder = chromeFolder.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "name": PageCapture.hostName,
            "description": "Saves pages from Chrome to Snapwell",
            "path": helperPath,
            "type": "stdio",
            "allowed_origins": PageCapture.extensionOrigins
        ]
        try JSONSerialization.data(
            withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: folder.appendingPathComponent("\(PageCapture.hostName).json"), options: .atomic)
    }
}
