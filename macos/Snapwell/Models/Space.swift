import Foundation
import SwiftData

@Model
class Space {
    @Attribute(.unique) var id: String
    var name: String
    var order: Int
    var createdAt: Date
    var customPrompt: String?
    var useCustomPrompt: Bool = false
    var hideFromAllMedia: Bool = false
    var symbolName: String?
    var isSymbolManuallySelected: Bool = false

    @Relationship(deleteRule: .nullify, inverse: \MediaItem.spaces)
    var items: [MediaItem] = []

    init(id: String = UUID().uuidString, name: String, order: Int, createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.order = order
        self.createdAt = createdAt
    }
}

/// Everything needed to restore a deleted Space.
struct DeletedSpaceInfo {
    let id: String
    let name: String
    let order: Int
    let createdAt: Date
    let customPrompt: String?
    let useCustomPrompt: Bool
    let hideFromAllMedia: Bool
    let symbolName: String?
    let isSymbolManuallySelected: Bool
    let itemIds: [String]

    init(
        id: String,
        name: String,
        order: Int,
        createdAt: Date,
        customPrompt: String?,
        useCustomPrompt: Bool,
        hideFromAllMedia: Bool,
        symbolName: String? = nil,
        isSymbolManuallySelected: Bool = false,
        itemIds: [String]
    ) {
        self.id = id
        self.name = name
        self.order = order
        self.createdAt = createdAt
        self.customPrompt = customPrompt
        self.useCustomPrompt = useCustomPrompt
        self.hideFromAllMedia = hideFromAllMedia
        self.symbolName = symbolName
        self.isSymbolManuallySelected = isSymbolManuallySelected
        self.itemIds = itemIds
    }

    /// Call before deleting the Space.
    init(_ space: Space) {
        self.init(
            id: space.id,
            name: space.name,
            order: space.order,
            createdAt: space.createdAt,
            customPrompt: space.customPrompt,
            useCustomPrompt: space.useCustomPrompt,
            hideFromAllMedia: space.hideFromAllMedia,
            symbolName: space.symbolName,
            isSymbolManuallySelected: space.isSymbolManuallySelected,
            itemIds: space.items.map(\.id)
        )
    }
}
