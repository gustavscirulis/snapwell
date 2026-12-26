import Foundation

extension SidecarWriteService {
    static func canvasFiles(rootURL: URL, isUsingiCloud: Bool) -> CanvasFiles {
        CanvasFiles(root: rootURL, isUsingiCloud: isUsingiCloud)
    }
}

extension SpaceCanvasStore {
    static let shared = SpaceCanvasStore(library: {
        guard let fileSystem = FileSystemManager.shared, let rootURL = fileSystem.rootURL else { return nil }
        return SidecarWriteService.canvasFiles(rootURL: rootURL, isUsingiCloud: fileSystem.isUsingiCloud)
    })
}
