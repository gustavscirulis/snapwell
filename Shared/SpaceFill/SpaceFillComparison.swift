import Foundation
import NaturalLanguage

/// Models on the device say yes to too many items. This decides, without AI, which of those stay: the
/// ones whose own words match the description, and the ones that have enough in common with each other.
/// The numbers come from trials with 14 descriptions and one real library of about 400 items.
enum SpaceFillComparison {
    struct Item: Sendable {
        let id: String
        let summary: String
        let tags: [String]
        let description: String
    }

    /// In a smaller library, no word is rare enough to tell items apart.
    static let minimumLibrary = 100
    static let minimumAgreement = 0.6
    /// When the AI says yes to so few, it isn't accepting too much, and they can't be compared well.
    static let maximumUncompared = 3
    /// Items with at least this word score stay, even when they have little in common with the others.
    static let trustedWordScore = 5.5

    static func trusted(description: String, library: [Item]) -> Set<String> {
        Set(wordScores(description: description, library: library).filter { $0.value >= trustedWordScore }.keys)
    }

    /// - Parameter accepted: every item the AI said yes to, including those that were left out before and
    ///   those that aren't in the library. Items may still be on their way from iCloud.
    static func keep(accepted: Set<String>, description: String, library: [Item]) -> Set<String> {
        let isComplete = accepted.isSubset(of: library.map(\.id))
        if accepted.count <= maximumUncompared || (library.count < minimumLibrary && isComplete) { return accepted }
        let trusted = trusted(description: description, library: library)
        let agreement = agreement(accepted: accepted, library: library)
        return accepted.filter { trusted.contains($0) || agreement[$0, default: 0] >= minimumAgreement }
    }

    // MARK: - In common with the other accepted items

    /// The average of an item's four best title and tag words. A word is worth more the more of the other
    /// accepted items have it, and the rarer it is in the library. Accepted items that are missing count as
    /// having nothing in common, so that a library that is still syncing leaves out too much, not too little.
    static func agreement(accepted: Set<String>, library: [Item]) -> [String: Double] {
        var inLibrary: [String: Int] = [:]
        var inAccepted: [String: Int] = [:]
        var wordsByID: [String: Set<String>] = [:]
        for item in library {
            let words = labelWords(item)
            let isAccepted = accepted.contains(item.id)
            if isAccepted { wordsByID[item.id] = words }
            for word in words {
                inLibrary[word, default: 0] += 1
                if isAccepted { inAccepted[word, default: 0] += 1 }
            }
        }
        let others = Double(max(1, accepted.count - 1))
        return wordsByID.mapValues { words in
            let best = words.map { word in
                Double(inAccepted[word, default: 1] - 1) / others
                    * log(Double(library.count) / Double(inLibrary[word, default: 1]))
            }.sorted(by: >).prefix(4)
            return best.reduce(0, +) / 4
        }
    }

    private static func labelWords(_ item: Item) -> Set<String> {
        Set(([item.summary] + item.tags.prefix(10)).flatMap {
            $0.lowercased().replacingOccurrences(of: "-", with: " ").split(whereSeparator: \.isWhitespace).map(String.init)
        })
    }

    // MARK: - In common with the description

    private static let relatedWordsPerWord = 15
    private static let relatedWordsCounted = 5
    /// Related words in more of the library than this say nothing about an item.
    private static let maximumShare = 0.05

    private static let ignored: Set<String> = [
        "an", "and", "for", "in", "mode", "no", "not", "of", "on", "or", "the", "with", "without",
    ]

    /// Adds up the share of the description's words that an item's text has, how close its title and tags
    /// are in meaning compared with the rest of the library, and how many rare related words it has.
    /// Items with something the description rules out are missing.
    static func wordScores(description: String, library: [Item]) -> [String: Double] {
        let (wanted, unwanted) = split(description)
        let words = SearchIndexService.tokenize(wanted).filter { !ignored.contains($0) }
        guard !words.isEmpty, !library.isEmpty else { return [:] }
        let embedding = NLEmbedding.wordEmbedding(for: .english)
        let singular = SearchIndexService.singular

        let texts = library.map {
            SearchIndexService.tokenize(([$0.summary] + $0.tags + [$0.description]).joined(separator: " "))
        }
        let singulars = texts.map { $0.map(singular) }
        let vocabulary = singulars.map(Set.init)

        let shares = texts.indices.map { index in
            let found = words.count { word in
                vocabulary[index].contains(singular(word)) || texts[index].contains { $0.hasPrefix(word) }
            }
            return Double(found) / Double(words.count)
        }

        let closeness = comparedWithAverage(library.map { item in
            let labels = Set(SearchIndexService.tokenize(([item.summary] + item.tags).joined(separator: " ")).map(singular))
            let best = words.map { word -> Double in
                let base = singular(word)
                if labels.contains(base) { return 1 }
                guard let embedding, embedding.contains(base) else { return 0 }
                return labels.filter { embedding.contains($0) }
                    .map { 1 - embedding.distance(between: base, and: $0) }.max() ?? 0
            }
            return best.reduce(0, +) / Double(words.count)
        })

        var related: Set<String> = []
        for word in words {
            let near = embedding?.neighbors(for: word, maximumCount: relatedWordsPerWord) ?? []
            related.formUnion(near.filter { $0.1 <= 1 }.map { singular($0.0) })
        }
        var rarity: [String: Double] = [:]
        for word in related {
            let count = vocabulary.count { $0.contains(word) }
            guard count > 0, Double(count) <= maximumShare * Double(library.count) else { continue }
            rarity[word] = log(Double(library.count) / Double(count))
        }

        var scores: [String: Double] = [:]
        for (index, item) in library.enumerated() where !contains(unwanted, in: singulars[index]) {
            let found = rarity.filter { vocabulary[index].contains($0.key) }.values
                .sorted(by: >).prefix(relatedWordsCounted)
            scores[item.id] = 4 * shares[index] + closeness[index] + 0.6 * found.reduce(0, +)
        }
        return scores
    }

    /// "Landing pages, no dark mode" becomes what is wanted and the words that are ruled out.
    static func split(_ description: String) -> (wanted: String, unwanted: [String]) {
        for separator in [", no ", ", not ", ", except ", " without ", " except "] {
            if let range = description.range(of: separator, options: .caseInsensitive) {
                let unwanted = SearchIndexService.tokenize(String(description[range.upperBound...]))
                return (String(description[..<range.lowerBound]), unwanted.map(SearchIndexService.singular))
            }
        }
        return (description, [])
    }

    private static func contains(_ phrase: [String], in words: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        return (0...(words.count - phrase.count)).contains { words[$0..<($0 + phrase.count)].elementsEqual(phrase) }
    }

    private static func comparedWithAverage(_ values: [Double]) -> [Double] {
        let mean = values.reduce(0, +) / Double(values.count)
        let deviation = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
        return values.map { deviation > 0 ? ($0 - mean) / deviation : 0 }
    }
}
