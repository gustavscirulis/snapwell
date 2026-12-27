import Foundation

extension SidecarWriteService {
    static func commentFiles(rootURL: URL, isUsingiCloud: Bool) -> ImageCommentFiles {
        ImageCommentFiles(root: rootURL, isUsingiCloud: isUsingiCloud)
    }
}

extension ImageCommentStore {
    static let shared = ImageCommentStore(library: {
        guard let fileSystem = FileSystemManager.shared, let rootURL = fileSystem.rootURL else { return nil }
        return SidecarWriteService.commentFiles(rootURL: rootURL, isUsingiCloud: fileSystem.isUsingiCloud)
    })
}
