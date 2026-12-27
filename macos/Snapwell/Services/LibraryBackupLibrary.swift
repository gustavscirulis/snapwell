import Foundation

extension LibraryBackupController {
    /// Use it only while the library is available, because the storage service creates folders.
    static let shared = LibraryBackupController(
        library: {
            let storage = MediaStorageService.shared
            return Library(root: storage.baseURL, isUsingiCloud: storage.isUsingiCloud)
        },
        saveEdits: {
            MetadataSidecarService.shared.flushPendingEdits()
            SpaceCanvasStore.shared.saveUnsavedEdits()
        }
    )
}
