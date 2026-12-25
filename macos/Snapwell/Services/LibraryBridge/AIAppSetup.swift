import AppKit
import Foundation

/// Connects Claude and ChatGPT to the helper inside this copy of Snapwell.
@MainActor
enum AIAppSetup {
    enum SetupError: LocalizedError, Equatable {
        case claudeNotInstalled
        case wrongFolder
        case unsupportedConfiguration

        var errorDescription: String? {
            switch self {
            case .claudeNotInstalled:
                "Install the Claude desktop app, then try again."
            case .wrongFolder:
                "Choose the folder named .codex in your home folder. Open ChatGPT once if you don't see it."
            case .unsupportedConfiguration:
                "Snapwell couldn't update ChatGPT's settings safely. Click Connect next to Other apps, copy the command and add it in ChatGPT."
            }
        }
    }

    static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/snapwell-mcp")
    }

    static let claudeBundleIDs = ["com.anthropic.claudefordesktop"]
    static let chatGPTBundleIDs = ["com.openai.codex", "com.openai.chat"]

    /// The installed app's own icon, or nil when the app isn't on this Mac.
    static func appIcon(_ bundleIDs: [String]) -> NSImage? {
        bundleIDs.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    // MARK: - Claude

    /// Hands Claude a small extension file. Claude shows its own review and Install button.
    static func addToClaude() async throws {
        guard let claude = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: claudeBundleIDs[0]) else { throw SetupError.claudeNotInstalled }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Snapwell.mcpb")
        try claudeExtension(helperPath: helperURL.path, version: version).write(to: file, options: .atomic)
        _ = try await NSWorkspace.shared.open(
            [file], withApplicationAt: claude, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The extension holds only settings. The program it starts is the signed helper in this app,
    /// so updating Snapwell updates it too.
    nonisolated static func claudeExtension(helperPath: String, version: String) throws -> Data {
        let manifest: [String: Any] = [
            "manifest_version": "0.3",
            "name": "snapwell",
            "display_name": "Snapwell",
            "version": version,
            "description": "Search, view, add to and organise the references in your Snapwell library.",
            "author": ["name": "Snapwell", "url": "https://snapwell.co"],
            "server": [
                "type": "binary",
                "entry_point": "README.txt",
                "mcp_config": ["command": helperPath, "args": [String]()]
            ],
            "compatibility": ["platforms": ["darwin"]]
        ]
        let json = try JSONSerialization.data(
            withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let readme = Data("This extension starts the helper included in the Snapwell app on this Mac.\n".utf8)
        return StoredZip.archive([("manifest.json", json), ("README.txt", readme)])
    }

    // MARK: - ChatGPT

    /// The ChatGPT desktop app and Codex read local servers from ~/.codex/config.toml. The
    /// sandbox only lets Snapwell edit it after the user picks that folder. Returns false if cancelled.
    static func addToChatGPT() async throws -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = realHomeDirectory.appendingPathComponent(".codex", isDirectory: true)
        panel.message = "Click Allow to let Snapwell add itself to ChatGPT's settings folder."
        panel.prompt = "Allow"
        guard await panel.begin() == .OK, let folder = panel.url else { return false }
        guard folder.lastPathComponent == ".codex" else { throw SetupError.wrongFolder }

        let file = folder.appendingPathComponent("config.toml").resolvingSymlinksInPath()
        var current = ""
        if FileManager.default.fileExists(atPath: file.path) {
            current = try String(contentsOf: file, encoding: .utf8)
        }
        let updated = try codexConfiguration(adding: helperURL.path, to: current)
        if updated != current { try updated.write(to: file, atomically: true, encoding: .utf8) }
        return true
    }

    /// Adds or updates only Snapwell's own table, leaving every other line as it was.
    nonisolated static func codexConfiguration(adding helperPath: String, to text: String) throws -> String {
        let escaped = helperPath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let command = "command = \"\(escaped)\""
        var lines = text.components(separatedBy: "\n")
        func key(_ line: String) -> String {
            line.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
        }

        if let header = lines.firstIndex(where: { key($0).hasPrefix("[mcp_servers.snapwell]") }) {
            let end = lines[(header + 1)...].firstIndex { key($0).hasPrefix("[") } ?? lines.endIndex
            if let existing = lines[(header + 1)..<end].firstIndex(where: { key($0).hasPrefix("command=") }) {
                lines[existing] = command
            } else {
                lines.insert(command, at: header + 1)
            }
            return lines.joined(separator: "\n")
        }

        // Inline or dotted forms can't be extended by appending a table.
        guard !lines.contains(where: {
            key($0).hasPrefix("mcp_servers=") || key($0).hasPrefix("mcp_servers.snapwell")
                || key($0).hasPrefix("snapwell=") || key($0).hasPrefix("snapwell.")
        }) else { throw SetupError.unsupportedConfiguration }
        let separator = text.isEmpty ? "" : (text.hasSuffix("\n") ? "\n" : "\n\n")
        return text + separator + "[mcp_servers.snapwell]\n\(command)\n"
    }

    /// `homeDirectoryForCurrentUser` is the app's container when sandboxed.
    static var realHomeDirectory: URL {
        guard let directory = getpwuid(getuid())?.pointee.pw_dir else {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
    }

    // MARK: - Other apps

    /// The `mcpServers` format that Cursor and many other apps read from a JSON settings file.
    nonisolated static func jsonConfiguration(helperPath: String) throws -> String {
        let configuration = ["mcpServers": ["snapwell": ["command": helperPath]]]
        let json = try JSONSerialization.data(
            withJSONObject: configuration, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: json, as: UTF8.self)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// An uncompressed ZIP writer for the two small text files in the Claude extension.
enum StoredZip {
    static func archive(_ files: [(name: String, data: Data)]) -> Data {
        var body = Data()
        var directory = Data()
        for file in files {
            let name = Data(file.name.utf8)
            var fields = Data()
            fields.append(littleEndian: UInt16(20)) // version needed
            fields.append(littleEndian: UInt16(0)) // flags
            fields.append(littleEndian: UInt16(0)) // stored
            fields.append(littleEndian: UInt16(0)) // time
            fields.append(littleEndian: UInt16(0x21)) // 1 January 1980
            fields.append(littleEndian: crc32(file.data))
            fields.append(littleEndian: UInt32(file.data.count))
            fields.append(littleEndian: UInt32(file.data.count))
            fields.append(littleEndian: UInt16(name.count))
            fields.append(littleEndian: UInt16(0)) // extra field length

            let offset = UInt32(body.count)
            body.append(littleEndian: UInt32(0x0403_4B50))
            body.append(fields)
            body.append(name)
            body.append(file.data)

            directory.append(littleEndian: UInt32(0x0201_4B50))
            directory.append(littleEndian: UInt16(20)) // version made by
            directory.append(fields)
            directory.append(Data(count: 10)) // comment, disk and attributes
            directory.append(littleEndian: offset)
            directory.append(name)
        }
        var archive = body + directory
        archive.append(littleEndian: UInt32(0x0605_4B50))
        archive.append(Data(count: 4)) // disk numbers
        archive.append(littleEndian: UInt16(files.count))
        archive.append(littleEndian: UInt16(files.count))
        archive.append(littleEndian: UInt32(directory.count))
        archive.append(littleEndian: UInt32(body.count))
        archive.append(Data(count: 2)) // comment length
        return archive
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { value, _ in
                (value >> 1) ^ (value & 1 == 1 ? 0xEDB8_8320 : 0)
            }
        }
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
