import CryptoKit
import Foundation

/// Settings shared by everything that receives full-page captures from the browser extension.
enum PageCapture {
    /// The ID of `extension/` when it's loaded from a folder. The key in its manifest keeps it the same.
    static let developmentExtensionID = "njcbcmccglkccegdephkpohhgnchlmfe"
    /// Assigned by the Chrome Web Store.
    static let storeExtensionID = "ekdamejdplpmbadgmdnlieldeihcjeea"
    /// Turn this on in the first release after the extension is in the store.
    static let isPublished = false

    /// Until the extension is in the Chrome Web Store, only development builds can use it.
    static var isAvailable: Bool {
        #if DEBUG
        true
        #else
        isPublished
        #endif
    }

    static var extensionOrigins: [String] {
        var ids = [storeExtensionID]
        #if DEBUG
        ids.append(developmentExtensionID)
        #endif
        return ids.map { "chrome-extension://\($0)" }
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

/// Decides which browsers may save pages. Another extension can pretend to be Snapwell's, so each browser
/// also sends a secret of its own. Adding a browser in Settings lets one new secret in; any other has to
/// be allowed there.
@Observable
@MainActor
final class PageCaptureAccess {
    /// Automation builds have no app group and must stay away from the real settings.
    static let shared = PageCaptureAccess(file: AutomationEnvironment.isEnabled ? nil : FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: LibraryBridge.appGroup)?
        .appendingPathComponent("page-capture.json"))

    /// How long after clicking Add the first new browser is let in without asking.
    static let addingPeriod: TimeInterval = 15 * 60

    private struct Stored: Codable {
        /// Proves to the extension that it's talking to Snapwell. It's in the app group so that every
        /// copy of Snapwell on this Mac is recognised.
        var privateKey = P256.Signing.PrivateKey().rawRepresentation
        var isOn = false
        var addingUntil: Date?
        /// Hashes of the secrets of the browsers that may save.
        var browsers: Set<Data> = []
        /// The bundle ID of the browser that the user is adding.
        var addingBrowser: String?
        /// Which of `browsers` was added for each bundle ID.
        var added: [String: Data]?
    }

    private(set) var isOn = false
    /// The bundle IDs of the browsers that were added.
    private(set) var addedBrowsers: Set<String> = []
    private var addingBrowser: String?
    private var addingUntil: Date?
    /// The latest browser that was turned away.
    private(set) var waitingBrowser: Data?
    @ObservationIgnored private let file: URL?

    init(file: URL?) {
        self.file = file
        refresh()
    }

    /// Another copy of Snapwell may have changed the file.
    func refresh() {
        guard let file, FileManager.default.fileExists(atPath: file.path), let stored = try? load() else { return }
        update(from: stored)
    }

    /// Whether Snapwell is waiting for the extension in this browser.
    func isAdding(_ browser: String, now: Date = .now) -> Bool {
        addingBrowser == browser && addingUntil.map { now < $0 } == true
    }

    /// Call when the user asks to add a browser.
    func startAdding(_ browser: String, now: Date = .now) throws {
        try change {
            $0.isOn = true
            $0.addingUntil = now.addingTimeInterval(Self.addingPeriod)
            $0.addingBrowser = browser
            $0.added?[browser] = nil
        }
    }

    /// Forgets every browser.
    func turnOff() throws {
        waitingBrowser = nil
        try change {
            $0.isOn = false
            $0.addingUntil = nil
            $0.addingBrowser = nil
            $0.browsers = []
            $0.added = nil
        }
    }

    func allowWaitingBrowser() throws {
        guard let waitingBrowser else { return }
        try change { $0.browsers.insert(waitingBrowser) }
        self.waitingBrowser = nil
    }

    /// Returns whether this browser may save pages, and lets it in if the user is adding one.
    func connect(token: String, now: Date = .now) throws -> Bool {
        let browser = Self.hash(token)
        let stored = try load()
        guard stored.isOn else { return false }
        let isAdding = stored.addingUntil.map {
            now < $0 && $0.timeIntervalSince(now) <= Self.addingPeriod
        } ?? false
        // A browser that was added before keeps its place, so it doesn't end the wait for another one.
        let isAssigned = stored.added?.values.contains(browser) ?? false
        if isAdding, !isAssigned {
            try change {
                $0.browsers.insert(browser)
                if let id = $0.addingBrowser { $0.added = ($0.added ?? [:]).merging([id: browser]) { $1 } }
                $0.addingUntil = nil
                $0.addingBrowser = nil
            }
        } else if !stored.browsers.contains(browser) {
            waitingBrowser = browser
            return false
        }
        if waitingBrowser == browser { waitingBrowser = nil }
        return true
    }

    func isAllowed(token: String) -> Bool {
        guard let stored = try? load() else { return false }
        return stored.isOn && stored.browsers.contains(Self.hash(token))
    }

    struct Proof: Codable, Equatable {
        /// The public key, as an uncompressed point.
        var key: Data
        var signature: Data
    }

    /// The port is part of what is signed, so another program can't pass Snapwell's answer on as its own.
    func proof(challenge: String, port: UInt16) throws -> Proof {
        let key = try P256.Signing.PrivateKey(rawRepresentation: load().privateKey)
        let signature = try key.signature(for: Data("snapwell-capture|\(port)|\(challenge)".utf8))
        return Proof(key: key.publicKey.x963Representation, signature: signature.rawRepresentation)
    }

    // MARK: - File

    private func load() throws -> Stored {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        guard FileManager.default.fileExists(atPath: file.path) else {
            // Kept from the first use on, so the key stays the same.
            let stored = Stored()
            try save(stored, to: file)
            return stored
        }
        return try JSONDecoder().decode(Stored.self, from: Data(contentsOf: file))
    }

    private func change(_ edit: (inout Stored) -> Void) throws {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        var stored = try load()
        edit(&stored)
        try save(stored, to: file)
        update(from: stored)
    }

    private func save(_ stored: Stored, to file: URL) throws {
        try JSONEncoder().encode(stored).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func update(from stored: Stored) {
        isOn = stored.isOn
        addingUntil = stored.addingUntil
        addedBrowsers = stored.isOn ? Set((stored.added ?? [:]).keys) : []
        addingBrowser = stored.addingBrowser
    }

    private static func hash(_ token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }
}
