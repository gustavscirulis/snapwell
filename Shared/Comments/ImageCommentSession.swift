import Foundation
import Observation

/// What the full-screen viewer is doing with comments: picking a spot, writing or reading.
@Observable
@MainActor
final class ImageCommentSession {
    /// The next click or tap on the image picks the spot for a new comment.
    private(set) var isPlacing = false
    /// The comment being written or edited. It isn't saved yet.
    var draft: ImageComment?
    private(set) var openID: String?
    /// Whether pins are visible. They come back with the next comment that is added or opened.
    private(set) var showsPins = true
    var saveFailed = false

    @ObservationIgnored let store: ImageCommentStore
    /// Gets the change that takes the last one back.
    @ObservationIgnored var onChange: ((ImageCommentChange) -> Void)?
    /// The last spot of the image under the pointer, for the shortcut menu.
    @ObservationIgnored private(set) var pointer: CGPoint?
    /// The comments whose pins the pointer is close to.
    private(set) var nearbyIDs: Set<String> = []

    /// The comment as it was when editing began. Nil for a new one.
    @ObservationIgnored private var original: ImageComment?
    /// Comments that couldn't be saved before the viewer moved on, and what they were changed from.
    @ObservationIgnored private var unsaved: [(comment: ImageComment, original: ImageComment?)] = []

    init(store: ImageCommentStore) {
        self.store = store
    }

    var isActive: Bool { isPlacing || draft != nil || openID != nil }
    var activeID: String? { draft?.id ?? openID }

    func comments(on itemId: String) -> [ImageComment] {
        let saved = store.comments(on: itemId)
        guard let draft, draft.itemId == itemId, !saved.contains(where: { $0.id == draft.id }) else { return saved }
        return saved + [draft]
    }

    func openComment(on itemId: String) -> ImageComment? {
        openID.flatMap { id in store.comments(on: itemId).first { $0.id == id } }
    }

    /// `location` is in an image of `size`, nil when the pointer leaves it.
    func pointerMoved(to location: CGPoint?, in size: CGSize, itemId: String) {
        var nearby: Set<String> = []
        if let location, size.width > 0, size.height > 0 {
            pointer = CGPoint(x: location.x / size.width, y: location.y / size.height)
            nearby = Set(comments(on: itemId).filter {
                hypot($0.x * size.width - location.x, $0.y * size.height - location.y) < 120
            }.map(\.id))
        }
        // Not for each move, which would draw the pins again.
        if nearby != nearbyIDs { nearbyIDs = nearby }
    }

    // MARK: - Actions

    func startPlacing() {
        guard finishDraft() else { return }
        openID = nil
        isPlacing = true
        showsPins = true
    }

    /// `point` is relative to the image, from 0 to 1.
    func add(at point: CGPoint, itemId: String) {
        guard finishDraft() else { return }
        isPlacing = false
        openID = nil
        showsPins = true
        original = nil
        draft = ImageComment(itemId: itemId, x: point.x, y: point.y)
    }

    func open(_ comment: ImageComment?) {
        guard finishDraft() else { return }
        isPlacing = false
        openID = comment?.id
        if comment != nil { showsPins = true }
    }

    func edit(_ comment: ImageComment) {
        guard finishDraft() else { return }
        openID = nil
        original = comment
        draft = comment
    }

    func togglePins() {
        guard finishDraft() else { return }
        isPlacing = false
        openID = nil
        showsPins.toggle()
    }

    /// Saves the draft and shows it. An empty one is dropped.
    func save() {
        let id = draft?.id
        let isEmpty = trimmedDraft?.text.isEmpty != false
        if finishDraft(), !isEmpty { openID = id }
    }

    func cancelDraft() { draft = nil }

    func delete(_ comment: ImageComment) {
        draft = nil
        openID = nil
        apply(.remove(comment))
    }

    /// Closes what is open, keeping what was typed. Returns whether there was something to close.
    @discardableResult
    func dismiss() -> Bool {
        guard isActive else { return false }
        if finishDraft() {
            openID = nil
            isPlacing = false
        }
        return true
    }

    /// Call when another image is shown.
    func reset(openID: String? = nil) {
        if !finishDraft(), let comment = trimmedDraft {
            unsaved.append((comment, original))
            draft = nil
        }
        isPlacing = false
        pointer = nil
        nearbyIDs = []
        self.openID = openID
        if openID != nil { showsPins = true }
    }

    /// Call when the library may be available again.
    func retryUnsaved() {
        unsaved.removeAll { comment, original in
            var comment = comment
            let current = store.comments(on: comment.itemId).first { $0.id == comment.id }
            if current?.text != original?.text {
                // Another device changed or deleted it meanwhile. Keep these words beside that.
                comment = ImageComment(itemId: comment.itemId, x: comment.x, y: comment.y, text: comment.text)
            }
            guard let inverse = try? store.apply(.save(comment)) else { return false }
            onChange?(inverse)
            return true
        }
    }

    private var trimmedDraft: ImageComment? {
        guard var draft else { return nil }
        draft.text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return draft
    }

    /// Returns false when the draft couldn't be saved. It then stays open.
    private func finishDraft() -> Bool {
        guard let comment = trimmedDraft else { return true }
        // Clearing the text of a saved comment isn't a way to delete it. Text that wasn't changed here
        // may have been changed or deleted on another device meanwhile.
        if !comment.text.isEmpty, comment.text != original?.text, !apply(.save(comment)) { return false }
        draft = nil
        return true
    }

    @discardableResult
    private func apply(_ change: ImageCommentChange) -> Bool {
        do {
            let inverse = try store.apply(change)
            // Newer than anything still waiting to be saved.
            unsaved.removeAll { $0.comment.id == change.id }
            onChange?(inverse)
            return true
        } catch {
            print("[Comments] Failed to save \(change.id): \(error)")
            saveFailed = true
            return false
        }
    }
}
