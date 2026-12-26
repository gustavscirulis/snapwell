import Foundation

extension MetadataSidecarService {
    @MainActor var canvasFiles: CanvasFiles { CanvasFiles(root: storage.baseURL, isUsingiCloud: storage.isUsingiCloud) }
}

extension SpaceCanvasStore {
    static let shared = SpaceCanvasStore(library: { MetadataSidecarService.shared.canvasFiles })
}
