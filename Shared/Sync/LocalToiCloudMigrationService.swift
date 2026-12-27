import Foundation

/// Silently migrates local media files to iCloud when iCloud becomes available.
/// Uses ID-based dedup (UUIDs) so the operation is idempotent and safe to retry.
/// Items are copied first and then removed here, so an interruption loses nothing.
enum LocalToiCloudMigrationService {

    private static let migrationKey = "localToiCloudMigrationComplete_v1"

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Migrate local files to the iCloud container.
    /// Safe to call multiple times: items are matched by ID, and copies come before deletions.
    /// Items that can't move stay on this device and don't hold back the rest.
    /// Returns false when nothing could move and there is something to retry.
    @discardableResult
    static func migrate(from localRoot: URL, to iCloudRoot: URL, defaults: UserDefaults = .standard) async -> Bool {
        // A device can go back to local storage after an earlier migration, so the flag isn't enough.
        guard !defaults.bool(forKey: migrationKey) || hasLibrary(at: localRoot) else { return true }

        let fm = FileManager.default
        let localMetadata = localRoot.appendingPathComponent("metadata")
        let localImages = localRoot.appendingPathComponent("images")
        let localThumbnails = localRoot.appendingPathComponent("thumbnails")

        let iCloudMetadata = iCloudRoot.appendingPathComponent("metadata")
        let iCloudImages = iCloudRoot.appendingPathComponent("images")
        let iCloudThumbnails = iCloudRoot.appendingPathComponent("thumbnails")

        // An unreadable source/destination is a retryable failure, never an empty library.
        let localJsons: [URL]
        do {
            for dir in [iCloudMetadata, iCloudImages, iCloudThumbnails] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            localJsons = fm.fileExists(atPath: localMetadata.path)
                ? try fm.contentsOfDirectory(at: localMetadata, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
                : []
        } catch { return false }
        guard let localMedia = localJsons.isEmpty
                ? [:] : ContainerScanner.scanMedia(localImages, isUsingiCloud: false) else { return false }

        var copied: [URL] = []
        var moved = 0
        var missing = 0
        var failed = 0

        // An item that can't move stays here and is retried without blocking the rest.
        for jsonURL in localJsons {
            guard !Task.isCancelled else {
                failed += 1
                break
            }
            let id = jsonURL.deletingPathExtension().lastPathComponent
            guard let media = localMedia[id]?.url else {
                print("[Migration] Kept \(id) on this device because its original is missing")
                missing += 1
                continue
            }
            do {
                let remoteSidecar = iCloudMetadata.appendingPathComponent("\(id).json")
                switch ICloudFile.downloadState(of: remoteSidecar, isUsingiCloud: true) {
                case .downloading:
                    // Wait for the remote sidecar before resolving conflicts.
                    failed += 1
                    continue
                case .downloaded:
                    try mergeItemSidecar(localJSON: jsonURL, iCloudMetadataDir: iCloudMetadata, id: id)
                case .notPresent:
                    break
                }
                try copyItemToiCloud(
                    id: id, localJSON: jsonURL, localMedia: media,
                    localThumbnails: localThumbnails, iCloudMetadata: iCloudMetadata,
                    iCloudImages: iCloudImages, iCloudThumbnails: iCloudThumbnails
                )
            } catch {
                print("[Migration] Kept \(id) on this device: \(error)")
                failed += 1
                continue
            }
            copied += [jsonURL, media, localThumbnails.appendingPathComponent("\(id).jpg")]
            moved += 1

            // Yield periodically to avoid blocking
            if moved % 10 == 0 { await Task.yield() }
        }

        // Even when something else failed: a retry would otherwise bring back copied items that
        // someone has deleted from the iCloud library since. Waiting until here keeps the open
        // library whole while a running app moves it.
        for url in copied { try? fm.removeItem(at: url) }

        do {
            try await mergeSpaces(from: localRoot, to: iCloudRoot)
            try? fm.removeItem(at: localRoot.appendingPathComponent("spaces.json"))
        } catch {
            print("[Migration] Kept the Spaces list on this device: \(error)")
            failed += 1
        }

        if missing == 0, failed == 0 { defaults.set(true, forKey: migrationKey) }
        print("[Migration] Moved \(moved) items from local to iCloud")
        // Anything that moved is only in iCloud now, so the caller has to open that library.
        return failed == 0 || moved > 0
    }

    /// Whether local storage still holds something that belongs in the library.
    static func hasLibrary(at localRoot: URL) -> Bool {
        if FileManager.default.fileExists(atPath: localRoot.appendingPathComponent("spaces.json").path) { return true }
        guard let sidecars = ContainerScanner.scanMetadata(
            localRoot.appendingPathComponent("metadata"), isUsingiCloud: false
        ), !sidecars.isEmpty else { return false }
        let media = ContainerScanner.scanMedia(localRoot.appendingPathComponent("images"), isUsingiCloud: false) ?? [:]
        return sidecars.keys.contains { media[$0] != nil }
    }

    // MARK: - Copy

    private static func copyItemToiCloud(
        id: String,
        localJSON: URL,
        localMedia srcMedia: URL,
        localThumbnails: URL,
        iCloudMetadata: URL,
        iCloudImages: URL,
        iCloudThumbnails: URL
    ) throws {
        let fm = FileManager.default
        let sidecar = try decoder.decode(SidecarMetadata.self, from: Data(contentsOf: localJSON))
        guard sidecar.id == id, ["image", "video"].contains(sidecar.type) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        // Publish media before metadata, including retries after a partial copy.
        let dstMedia = iCloudImages.appendingPathComponent(srcMedia.lastPathComponent)
        let dstJSON = iCloudMetadata.appendingPathComponent("\(id).json")
        switch ICloudFile.downloadState(of: dstMedia, isUsingiCloud: true) {
        case .notPresent:
            // An interrupted copy must not look like a complete original.
            let partial = iCloudImages.appendingPathComponent(".migrating-\(srcMedia.lastPathComponent)")
            try? fm.removeItem(at: partial)
            defer { try? fm.removeItem(at: partial) }
            try fm.copyItem(at: srcMedia, to: partial)
            try fm.moveItem(at: partial, to: dstMedia)
        case .downloading:
            // A confirmed destination ID can stay online. Preserve the local source if
            // the destination has only an original and its identity is unresolved.
            guard ICloudFile.downloadState(of: dstJSON, isUsingiCloud: true) == .downloaded else {
                throw CocoaError(.fileReadNoSuchFile)
            }
        case .downloaded:
            // Existing IDs may be legitimate duplicates, but not unreadable placeholders/directories.
            let values = try dstMedia.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey])
            guard values.isRegularFile == true, values.isReadable == true else {
                throw CocoaError(.fileReadNoPermission)
            }
        }
        let srcThumb = localThumbnails.appendingPathComponent("\(id).jpg")
        let dstThumb = iCloudThumbnails.appendingPathComponent("\(id).jpg")
        if ICloudFile.downloadState(of: dstThumb, isUsingiCloud: true) == .notPresent {
            if fm.fileExists(atPath: srcThumb.path) {
                try fm.copyItem(at: srcThumb, to: dstThumb)
            } else {
                try SharedThumbnailWriter.writeIfMissing(from: srcMedia, to: dstThumb, isUsingiCloud: false)
            }
        }

        if !fm.fileExists(atPath: dstJSON.path) {
            try fm.copyItem(at: localJSON, to: dstJSON)
        }
    }

    // MARK: - Merge Item Sidecars

    private static func mergeItemSidecar(localJSON: URL, iCloudMetadataDir: URL, id: String) throws {
        let localData = try Data(contentsOf: localJSON)
        let localSidecar = try decoder.decode(SidecarMetadata.self, from: localData)
        let iCloudJSON = iCloudMetadataDir.appendingPathComponent("\(id).json")
        let remoteData = try Data(contentsOf: iCloudJSON)
        let remoteSidecar = try decoder.decode(SidecarMetadata.self, from: remoteData)

        let hasNewerAnalysis = localSidecar.analyzedAt.map {
            $0 > (remoteSidecar.analyzedAt ?? .distantPast)
        } ?? false
        let fillsMissingMetadata = remoteSidecar.embeddedVideoMetadata == nil && localSidecar.embeddedVideoMetadata != nil
        var remote = try JSONSerialization.jsonObject(with: remoteData) as! [String: Any]
        let local = try JSONSerialization.jsonObject(with: localData) as! [String: Any]
        let remoteAnalysis = SavedAnalysis(json: remote), localAnalysis = SavedAnalysis(json: local)
        let describesRemote = !hasNewerAnalysis && remoteAnalysis.keepingDescription(of: localAnalysis) != remoteAnalysis
        guard hasNewerAnalysis || describesRemote || fillsMissingMetadata else { return }
        if hasNewerAnalysis {
            // Analysis timestamps do not establish ownership of remotely edited spaces/source fields.
            for key in ["imageContext", "imageSummary", "patterns", "analyzedAt"] { remote[key] = local[key] }
            // Versions without moments drop them when they analyze a video again.
            if let moments = local["moments"] { remote["moments"] = moments }
            let merged = localAnalysis.keepingDescription(of: remoteAnalysis)
            if merged != localAnalysis { merged.write(to: &remote) }
        } else if describesRemote {
            remoteAnalysis.keepingDescription(of: localAnalysis).write(to: &remote)
        }
        if fillsMissingMetadata {
            remote["embeddedVideoMetadata"] = local["embeddedVideoMetadata"]
        }
        try JSONSerialization.data(withJSONObject: remote, options: .sortedKeys).write(to: iCloudJSON, options: .atomic)
    }

    // MARK: - Merge Spaces

    private static func mergeSpaces(from localRoot: URL, to iCloudRoot: URL) async throws {
        let localSpaces = localRoot.appendingPathComponent("spaces.json")
        let iCloudSpaces = iCloudRoot.appendingPathComponent("spaces.json")

        guard FileManager.default.fileExists(atPath: localSpaces.path) else { return }
        let localData = try Data(contentsOf: localSpaces)

        let localFile: SidecarSpacesFile?
        if let decoded = try? decoder.decode(SidecarSpacesFile.self, from: localData) {
            localFile = decoded
        } else if let legacySpaces = try? decoder.decode([SidecarSpace].self, from: localData) {
            localFile = SidecarSpacesFile(spaces: legacySpaces, allSpaceGuidance: nil, useAllSpaceGuidance: false)
        } else {
            throw CocoaError(.fileReadCorruptFile)
        }

        guard let localFile else { throw CocoaError(.fileReadCorruptFile) }

        // iCloud may still have a list from another device. These wait with other Space edits.
        guard ICloudFile.downloadState(of: iCloudSpaces, isUsingiCloud: true) == .downloaded else {
            guard await SidecarWriteService.addMigratedSpaces(localFile.spaces, rootURL: iCloudRoot) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return
        }
        let iCloudData = try Data(contentsOf: iCloudSpaces)

        // Merge: union by ID, prefer iCloud version for conflicts
        let iCloudFile: SidecarSpacesFile?
        if let decoded = try? decoder.decode(SidecarSpacesFile.self, from: iCloudData) {
            iCloudFile = decoded
        } else if let legacySpaces = try? decoder.decode([SidecarSpace].self, from: iCloudData) {
            iCloudFile = SidecarSpacesFile(spaces: legacySpaces, allSpaceGuidance: nil, useAllSpaceGuidance: false)
        } else {
            iCloudFile = nil
        }

        guard let iCloudFile else { throw CocoaError(.fileReadCorruptFile) }

        var mergedById: [String: SidecarSpace] = [:]
        // Add local spaces first
        for space in localFile.spaces {
            mergedById[space.id] = space
        }
        // iCloud spaces override (preferred for conflicts)
        for space in iCloudFile.spaces {
            mergedById[space.id] = space
        }

        let mergedSpaces = Array(mergedById.values).sorted { $0.order < $1.order }
        let merged = SidecarSpacesFile(
            spaces: mergedSpaces,
            allSpaceGuidance: iCloudFile.allSpaceGuidance ?? localFile.allSpaceGuidance,
            useAllSpaceGuidance: iCloudFile.useAllSpaceGuidance
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(merged).write(to: iCloudSpaces, options: .atomic)
    }
}
