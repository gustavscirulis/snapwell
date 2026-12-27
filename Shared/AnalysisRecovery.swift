import Foundation
import SwiftData

extension MediaItem {
    /// Whether the item was deleted while something was waiting. Its other values can't be read then.
    var isRemoved: Bool { isDeleted || modelContext == nil }
}

extension [MediaItem] {
    /// The list without deleted items, and the new position of the item at `index`.
    /// Nil when nothing was deleted, or when that item is gone too.
    func droppingRemoved(keeping index: Int) -> (items: [MediaItem], index: Int)? {
        guard indices.contains(index), !self[index].isRemoved, contains(where: \.isRemoved) else { return nil }
        return (filter { !$0.isRemoved }, self[..<index].filter { !$0.isRemoved }.count)
    }
}

/// Clears work left behind by an interrupted launch while preserving coordinator-owned work.
enum AnalysisRecovery {
    static func clearStaleFlags(in context: ModelContext, ownedIDs: Set<String> = []) throws -> Int {
        let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.isAnalyzing == true })
        let stale = try context.fetch(descriptor).filter { !ownedIDs.contains($0.id) }
        for item in stale { item.isAnalyzing = false }
        return stale.count
    }
}
