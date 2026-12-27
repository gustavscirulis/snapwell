import Foundation

extension LibraryBackupController {
    static let shared = LibraryBackupController(
        library: {
            guard let fileSystem = FileSystemManager.shared, let root = fileSystem.rootURL else { return nil }
            return Library(root: root, isUsingiCloud: fileSystem.isUsingiCloud)
        },
        saveEdits: {
            guard let root = FileSystemManager.shared?.rootURL else { return }
            SidecarWriteService.flushPending(rootURL: root)
            SpaceCanvasStore.shared.saveUnsavedEdits()
        }
    )
}
