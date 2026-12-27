import Foundation

extension MetadataSidecarService {
    @MainActor var commentFiles: ImageCommentFiles {
        ImageCommentFiles(root: storage.baseURL, isUsingiCloud: storage.isUsingiCloud)
    }
}

extension ImageCommentStore {
    static let shared = ImageCommentStore(library: { MetadataSidecarService.shared.commentFiles })
}
