import Foundation
import SwiftData

enum SimilarItems {
    static let limit = 8

    /// The closest matches first. Items hidden from All Media only appear beside items they share a Space with.
    @MainActor
    static func find(
        for item: MediaItem, index: SearchIndexService, looks: ImageLooks? = nil, context: ModelContext
    ) async -> [MediaItem] {
        let itemID = item.id
        let looks = looks ?? .shared
        await looks.load()
        let ids = await index.traits.closest(to: itemID, looks: looks.byItem)
        return visible(ids, beside: item, context: context)
    }

    /// Items with a similar palette, closest first. With a color, items that have that color.
    @MainActor
    static func find(
        withColorsOf item: MediaItem, color: PaletteColor? = nil, palettes: ImagePalettes? = nil, context: ModelContext
    ) async -> [MediaItem] {
        let itemID = item.id
        let palettes = palettes ?? .shared
        await palettes.load()
        let ids = await ImagePalettes.closest(to: itemID, color: color, in: palettes.byItem)
        return visible(ids, beside: item, context: context)
    }

    @MainActor
    private static func visible(_ ids: [String], beside item: MediaItem, context: ModelContext) -> [MediaItem] {
        guard !Task.isCancelled, !item.isRemoved, !ids.isEmpty else { return [] }
        let matches = (try? context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
        let byID = Dictionary(matches.map { ($0.id, $0) }) { first, _ in first }
        let spaceIDs = Set(item.spaces.map(\.id))
        return Array(ids.lazy.compactMap { byID[$0] }.filter { match in
            !match.spaces.contains(where: \.hideFromAllMedia) || match.spaces.contains { spaceIDs.contains($0.id) }
        }.prefix(limit))
    }
}

/// Words and whole names from each item's patterns and summary, to compare items with each other.
struct ItemTraits: Sendable {
    private(set) var byItem: [String: Set<String>] = [:]
    private var frequency: [String: Int] = [:]

    /// Matching by description alone. Below this, items share a few common words but not a subject.
    private static let descriptionThreshold = 0.19
    /// With looks, a loosely related subject is enough.
    private static let looseDescriptionThreshold = 0.08
    /// How far above what is usual for both items a match must be, in standard deviations.
    private static let relatedThreshold = 1.8
    /// What is usual means little in a small library.
    private static let minimumItemsForLooks = 50
    private static let referenceLimit = 400

    mutating func replace(itemId: String, traits: Set<String>) {
        for trait in byItem.removeValue(forKey: itemId) ?? [] {
            let count = (frequency[trait] ?? 0) - 1
            frequency[trait] = count > 0 ? count : nil
        }
        guard !traits.isEmpty else { return }
        byItem[itemId] = traits
        for trait in traits { frequency[trait, default: 0] += 1 }
    }

    /// Related items, closest first: about a similar subject and, once looks are measured, similar in style and colour.
    func closest(to itemId: String, looks: [String: ImageLook] = [:], limit: Int = 200) async -> [String] {
        guard byItem[itemId] != nil else { return [] }
        let descriptions = Descriptions(self)
        let look = looks[itemId]
        let described = descriptions.scores(for: itemId)
        let candidates = described.filter { id, _ in
            guard let look, let other = looks[id] else { return true }
            return !look.clashes(with: other)
        }

        let scores: [String: Double]
        let measured = byItem.keys.filter { looks[$0] != nil }
        if let look, measured.count >= Self.minimumItemsForLooks, measured.count * 2 >= byItem.count {
            // Similarity counts relative to what is usual for each item. Otherwise plain screens match
            // almost everything, and unusual images match nothing.
            let reference = Self.sample(measured.sorted(), limit: Self.referenceLimit)
            func usual(_ id: String, _ look: ImageLook) -> Usual {
                Usual(id: id, look: look, reference: reference, descriptions: descriptions, looks: looks)
            }
            let own = usual(itemId, look)
            var related: [String: Double] = [:]
            for (id, description) in candidates where description >= Self.looseDescriptionThreshold {
                guard !Task.isCancelled else { return [] }
                guard let otherLook = looks[id] else { continue }
                let other = usual(id, otherLook)
                let score = 0.35 * Distribution.relative(description, own.description, other.description)
                    + 0.4 * Distribution.relative(look.printSimilarity(to: otherLook), own.print, other.print)
                    + 0.25 * Distribution.relative(look.colorSimilarity(to: otherLook), own.color, other.color)
                    // Keeps plain grey pages from coming first for a colorful image.
                    - 0.8 * max(0, Double(abs(look.colorfulness - otherLook.colorfulness)) / 15 - 0.4)
                if score >= Self.relatedThreshold { related[id] = score }
            }
            scores = related
        } else {
            scores = candidates.filter { $0.value >= Self.descriptionThreshold }
        }
        return scores
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).map(\.key)
    }

    private static func sample(_ ids: [String], limit: Int) -> [String] {
        guard ids.count > limit else { return ids }
        return (0..<limit).map { ids[$0 * ids.count / limit] }
    }

    /// Compares descriptions. Traits that few items share count most.
    private struct Descriptions {
        let byItem: [String: Set<String>]
        let weights: [String: Double]

        init(_ traits: ItemTraits) {
            byItem = traits.byItem
            let count = Double(traits.byItem.count)
            weights = traits.frequency.mapValues { frequency in
                let idf = log((count - Double(frequency) + 0.5) / (Double(frequency) + 0.5) + 1)
                return idf * idf
            }
        }

        private func length(_ traits: Set<String>) -> Double {
            traits.reduce(0) { $0 + (weights[$1] ?? 0) }
        }

        /// From 0, nothing in common, to 1, the same description.
        func scores(for itemId: String, among ids: [String]? = nil) -> [String: Double] {
            guard let source = byItem[itemId] else { return [:] }
            let sourceWeights = source.map { (trait: $0, weight: weights[$0] ?? 0) }
            let sourceLength = sourceWeights.reduce(0) { $0 + $1.weight }
            var scores: [String: Double] = [:]
            for id in ids ?? Array(byItem.keys) where id != itemId {
                guard let traits = byItem[id] else { continue }
                let shared = sourceWeights.reduce(0) { traits.contains($1.trait) ? $0 + $1.weight : $0 }
                if shared > 0 { scores[id] = shared / (sourceLength * length(traits)).squareRoot() }
            }
            return scores
        }
    }

    private struct Distribution {
        let mean: Double
        let deviation: Double

        init(_ values: [Double]) {
            let count = Double(max(values.count, 1))
            let mean = values.reduce(0, +) / count
            self.mean = mean
            deviation = max(1e-6, (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / count).squareRoot())
        }

        static func relative(_ value: Double, _ first: Distribution, _ second: Distribution) -> Double {
            min(5, ((value - first.mean) / first.deviation + (value - second.mean) / second.deviation) / 2)
        }
    }

    /// How similar an item usually is to the rest of the library.
    private struct Usual {
        let description: Distribution
        let print: Distribution
        let color: Distribution

        init(
            id: String, look: ImageLook, reference: [String], descriptions: Descriptions, looks: [String: ImageLook]
        ) {
            let others = reference.filter { $0 != id }
            let scores = descriptions.scores(for: id, among: others)
            description = Distribution(others.map { scores[$0] ?? 0 })
            let otherLooks = others.compactMap { looks[$0] }
            print = Distribution(otherLooks.map { look.printSimilarity(to: $0) })
            color = Distribution(otherLooks.map { look.colorSimilarity(to: $0) })
        }
    }
}
