import Foundation

/// What someone chose for a group of versions, so that it isn't suggested again on any of their devices.
struct DuplicateDecision: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let decidedAt: Date
    let kept: [String]
    /// Moved to the trash. Empty when every version was kept.
    let removed: [String]

    init(id: String = UUID().uuidString, decidedAt: Date = .now, kept: [String], removed: [String] = []) {
        self.id = id
        self.decidedAt = decidedAt
        self.kept = kept
        self.removed = removed
    }

    /// Also covers removed versions, so that a restored one isn't suggested again at once.
    var settledPairs: Set<DuplicatePair> {
        let ids = kept + removed
        return Set(ids.indices.flatMap { index in ids[..<index].map { DuplicatePair($0, ids[index]) } })
    }
}

/// Reads and writes `duplicates/{decisionId}.json`. Reached through `MetadataSidecarService` or `SidecarWriteService`.
///
/// Every decision is a file of its own that never changes, so two devices can't overwrite each other's.
struct DuplicateDecisionFiles {
    let root: URL
    let isUsingiCloud: Bool
    var downloadRequester: any DownloadRequesting = DownloadRequester.shared

    private var folder: URL { root.appendingPathComponent("duplicates", isDirectory: true) }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func url(_ id: String) -> URL? {
        guard !id.isEmpty, !id.contains("/"), !id.hasPrefix(".") else { return nil }
        return folder.appendingPathComponent("\(id).json")
    }

    /// Nil when the library can't be read. Asks iCloud for files that aren't on this device, and leaves them out.
    func readAll() -> [DuplicateDecision]? {
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else { return nil }
        guard manager.fileExists(atPath: folder.path) else { return [] }
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return nil }
        let files = Set(names.map { ICloudFile.canonicalName(fromPlaceholder: $0) ?? $0 }).filter { $0.hasSuffix(".json") }
        return files.sorted().compactMap { name in
            let url = folder.appendingPathComponent(name)
            guard ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud) == .downloaded else {
                downloadRequester.requestDownload(for: url)
                return nil
            }
            return (try? Data(contentsOf: url)).flatMap { try? Self.decoder.decode(DuplicateDecision.self, from: $0) }
        }
    }

    func write(_ decision: DuplicateDecision) throws {
        guard let url = url(decision.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoder.encode(decision).write(to: url, options: .atomic)
    }

    /// For Undo.
    func remove(_ id: String) throws {
        guard let url = url(id), let entry = ICloudFile.entryURL(for: url) else { return }
        try FileManager.default.removeItem(at: entry)
    }

    /// Moves decisions made while iCloud was unavailable into the iCloud library.
    func adopt(from localRoot: URL) {
        guard localRoot.standardizedFileURL != root.standardizedFileURL else { return }
        let local = DuplicateDecisionFiles(root: localRoot, isUsingiCloud: false)
        for decision in local.readAll() ?? [] {
            do {
                try write(decision)
                try local.remove(decision.id)
            } catch {
                print("[Duplicates] Couldn't move a decision to iCloud: \(error.localizedDescription)")
            }
        }
    }
}

#if os(macOS)
extension MetadataSidecarService {
    var duplicateDecisionFiles: DuplicateDecisionFiles {
        DuplicateDecisionFiles(root: storage.baseURL, isUsingiCloud: storage.isUsingiCloud)
    }
}
#else
extension SidecarWriteService {
    static func duplicateDecisionFiles(rootURL: URL, isUsingiCloud: Bool) -> DuplicateDecisionFiles {
        DuplicateDecisionFiles(root: rootURL, isUsingiCloud: isUsingiCloud)
    }
}
#endif
