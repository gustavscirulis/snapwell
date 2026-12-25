import SwiftUI

/// Sum logical bytes, including remote files with known sizes. Never read media contents.
struct LibraryFileSizes: Sendable {
    let estimatedBytes: Int64?
    private(set) var remote = 0

    init?(_ files: [String: ScannedFile]?) {
        guard let files else { return nil }
        var total: Int64 = 0
        var complete = !files.isEmpty
        for file in files.values {
            if Task.isCancelled { return nil }
            if file.state != .downloaded { remote += 1 }
            // The canonical URL can expose the logical length of a dataless file.
            // Never count the bytes occupied by a hidden .icloud stub.
            if let size = try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > 0 {
                total += Int64(size)
            } else {
                complete = false
            }
        }
        estimatedBytes = complete ? total : nil
    }
}

struct LibraryDownloadSettings: View {
    let root: URL
    @AppStorage(ICloudDownloadPreferences.keepThumbnailsKey) private var thumbnails = true
    @AppStorage(ICloudDownloadPreferences.keepFilesKey) private var originals = false
    @State private var previewSize: LibraryFileSizes?
    @State private var originalSize: LibraryFileSizes?
    @State private var loading = true
    @State private var revision = 0

    private struct ScanID: Equatable {
        let root: URL
        let revision: Int
    }

    var body: some View {
        Group {
            Toggle(isOn: $thumbnails) {
                label("Keep thumbnails downloaded", size: previewSize)
            }
            .accessibilityIdentifier("keep-thumbnails-downloaded")
            .task(id: ScanID(root: root, revision: revision)) { await refresh() }
            #if os(macOS)
            .onChange(of: [thumbnails, originals]) {
                let manager = iCloudDownloadManager.shared
                manager.stop()
                if thumbnails || originals { manager.downloadAll() }
            }
            .onChange(of: iCloudDownloadManager.shared.isDownloading) { _, downloading in
                if !downloading { revision += 1 }
            }
            #endif
            Toggle(isOn: $originals) {
                label("Keep originals downloaded", size: originalSize)
            }
            .accessibilityIdentifier("keep-originals-downloaded")
            #if os(macOS)
            if !loading, !iCloudDownloadManager.shared.isDownloading, thumbnails || originals {
                if (thumbnails && (previewSize?.remote ?? 0) > 0) || (originals && (originalSize?.remote ?? 0) > 0) {
                    Button("Download Now") { iCloudDownloadManager.shared.downloadAll() }
                        .controlSize(.small)
                } else if (!thumbnails || previewSize != nil) && (!originals || originalSize != nil) {
                    Label("Selected files are downloaded", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            #endif
        }
    }

    private func label(_ title: LocalizedStringKey, size: LibraryFileSizes?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            if !loading, let bytes = size?.estimatedBytes {
                Text("About \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) total")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func refresh() async {
        loading = true
        let task = Task.detached(priority: .utility) { [root] in
            let previews = LibraryFileSizes(ContainerScanner.scanThumbnails(root.appendingPathComponent("thumbnails")))
            let media = LibraryFileSizes(ContainerScanner.scanMedia(root.appendingPathComponent("images"), isUsingiCloud: true))
            return (previews, media)
        }
        let sizes = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled else { return }
        (previewSize, originalSize) = sizes
        loading = false
    }
}
