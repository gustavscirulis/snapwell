import Foundation
import SwiftData

/// Imports the full-page captures that `PageCaptureServer` stores, with the link of the page they came
/// from. A capture that can't be imported stays there and is tried again.
@MainActor
final class PageCaptureInbox {
    /// Automation builds must stay away from real captures.
    static let shared = PageCaptureInbox(
        folder: AutomationEnvironment.isEnabled ? nil : defaultFolder, importService: ImportService())

    static var defaultFolder: URL {
        .applicationSupportDirectory.appendingPathComponent("PageCaptures", isDirectory: true)
    }

    private let folder: URL?
    /// Made only once the library is available, because it creates folders and settles where the library is.
    private lazy var importService = makeImportService()
    private let makeImportService: @MainActor () -> ImportService
    private var context: ModelContext?
    private var scanTask: Task<Void, Never>?
    private var needsScan = false

    init(folder: URL?, importService: @autoclosure @escaping @MainActor () -> ImportService) {
        self.folder = folder
        makeImportService = importService
    }

    /// Call only once the library is available. Safe to call again.
    func start(context: ModelContext) {
        if self.context == nil, let folder { removeAbandonedFiles(in: folder) }
        self.context = context
        scan()
    }

    /// Imports what is waiting, or does nothing until the library is available.
    func scan() {
        guard let context else { return }
        needsScan = true
        guard scanTask == nil else { return }
        scanTask = Task {
            while needsScan {
                needsScan = false
                await importCaptures(context: context)
            }
            scanTask = nil
        }
    }

    func importCaptures(context: ModelContext) async {
        guard let folder else { return }
        var added: [MediaItem] = []
        for detailsFile in files(in: folder, withExtension: "json") {
            let id = detailsFile.deletingPathExtension().lastPathComponent
            let image = detailsFile.deletingPathExtension().appendingPathExtension("png")
            do {
                // The image goes first below, so this one is already in the library.
                if FileManager.default.fileExists(atPath: image.path) {
                    let details = try JSONDecoder().decode(
                        PageCapture.Details.self, from: Data(contentsOf: detailsFile))
                    if let item = try await importCapture(image, id: id, link: details.link, context: context) {
                        added.append(item)
                    }
                    try FileManager.default.removeItem(at: image)
                }
                // Tells the server that the capture is saved.
                try FileManager.default.removeItem(at: detailsFile)
            } catch {
                print("[PageCaptureInbox] Could not import \(id): \(error)")
            }
        }
        if !added.isEmpty {
            Task { await importService.analyzeUnanalyzedItems(from: added, context: context) }
        }
    }

    /// The item keeps the capture's ID, so an import that stopped halfway is finished instead of repeated.
    /// Returns nil if the capture was already in the library.
    private func importCapture(_ image: URL, id: String, link: String?, context: ModelContext) async throws -> MediaItem? {
        let existing = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })).first
        let sidecar = importService.storage.metadataDir.appendingPathComponent("\(id).json")
        let item: MediaItem
        if let existing {
            item = existing
            if ICloudFile.entryURL(for: sidecar) == nil {
                importService.sidecarService.writeSidecar(for: item)
            }
        } else {
            item = try await importService.importSingleFile(
                image, into: context, spaceId: nil, sourceURL: link, id: id, analyze: false)
        }
        // Writing the sidecar doesn't report errors, and an item without one is removed at the next sync.
        guard ICloudFile.entryURL(for: sidecar) != nil else { throw CocoaError(.fileWriteUnknown) }
        return existing == nil ? item : nil
    }

    private func files(in folder: URL, withExtension fileExtension: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == fileExtension }
    }

    /// The server removes these itself unless Snapwell was closed.
    private func removeAbandonedFiles(in folder: URL) {
        let imagesWithoutDetails = files(in: folder, withExtension: "png").filter {
            !FileManager.default.fileExists(atPath: $0.deletingPathExtension().appendingPathExtension("json").path)
        }
        for file in files(in: folder, withExtension: "partial") + imagesWithoutDetails {
            let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            guard let modified, modified < Date().addingTimeInterval(-3600) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
