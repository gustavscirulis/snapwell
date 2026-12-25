import Foundation
import SwiftData

/// Imports media that people or other apps drop into the library's `queue` folder, then removes
/// it from the folder. Files that can't be imported stay where they are.
@MainActor
final class ImportQueue {
    static let shared = ImportQueue(storage: .shared, importService: ImportService())

    private struct Version: Equatable {
        let size: Int
        let modified: Date
    }

    private let storage: MediaStorageService
    private let importService: ImportService
    /// How long a file must go unchanged, so one that is still being copied isn't imported.
    private let settleTime: TimeInterval
    private var source: (any DispatchSourceFileSystemObject)?
    private var scanTask: Task<Void, Never>?
    private var firstSeen: [String: (version: Version, date: Date)] = [:]
    private var failed: [String: Version] = [:]

    init(storage: MediaStorageService, importService: ImportService, settleTime: TimeInterval = 2) {
        self.storage = storage
        self.importService = importService
        self.settleTime = settleTime
    }

    /// Safe to call again, for example from a second window.
    func start(context: ModelContext) {
        if source == nil {
            let descriptor = open(storage.queueDir.path, O_EVTONLY)
            if descriptor >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: descriptor, eventMask: .write, queue: .main)
                source.setEventHandler { [weak self] in
                    Task { @MainActor in self?.scan(context: context) }
                }
                source.setCancelHandler { close(descriptor) }
                source.resume()
                self.source = source
            }
        }
        scan(context: context)
    }

    func scan(context: ModelContext) {
        guard scanTask == nil else { return }
        scanTask = Task {
            // Changes inside a file don't wake the folder watcher, so keep looking until all settle.
            while await importSettledFiles(context: context) {
                try? await Task.sleep(for: .seconds(max(settleTime, 0.1)))
            }
            scanTask = nil
        }
    }

    /// Returns true while some files are still changing.
    func importSettledFiles(context: ModelContext) async -> Bool {
        var isWaiting = false
        var added: [MediaItem] = []
        let files = files()
        firstSeen = firstSeen.filter { name, _ in files.contains { $0.0.lastPathComponent == name } }
        for (file, version) in files {
            let name = file.lastPathComponent
            guard failed[name] != version else { continue }
            // Copying can keep the original's date, so compare with the last look instead of the clock.
            if firstSeen[name]?.version != version { firstSeen[name] = (version, Date()) }
            guard let seen = firstSeen[name], Date().timeIntervalSince(seen.date) >= settleTime else {
                isWaiting = true
                continue
            }
            do {
                added.append(try await importService.importSingleFile(
                    file, into: context, spaceId: nil, analyze: false))
            } catch {
                failed[name] = version
                print("[ImportQueue] Could not import \(name): \(error)")
                continue
            }
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                // Already in the library, so don't add it again.
                failed[name] = version
                print("[ImportQueue] Could not remove \(name): \(error)")
            }
        }
        if !added.isEmpty {
            Task { await importService.analyzeUnanalyzedItems(from: added, context: context) }
        }
        return isWaiting
    }

    /// Only files that are fully on this Mac, so another Mac's queue isn't imported twice.
    private func files() -> [(URL, Version)] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: storage.queueDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return contents.compactMap { file in
            guard SupportedMedia.isSupported(file.pathExtension),
                  ICloudFile.downloadState(of: file, isUsingiCloud: storage.isUsingiCloud) == .downloaded,
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let size = values.fileSize, size > 0, let modified = values.contentModificationDate else { return nil }
            return (file, Version(size: size, modified: modified))
        }
    }
}
