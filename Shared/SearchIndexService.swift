import Accelerate
import Foundation
import NaturalLanguage

struct SearchResult {
    let itemId: String
    let score: Double
}

/// Full-text search using an inverted index with BM25 scoring, plus lightweight
/// word-vector embeddings for synonym matching.
@Observable
@MainActor
final class SearchIndexService {
    private(set) var generation = 0
    /// The comments on an item. Each app connects this to its `ImageCommentStore`.
    @ObservationIgnored var commentTexts: @MainActor (String) -> [String] = { _ in [] }
    var isEmpty: Bool { docLengths.isEmpty }
    /// Every item in the library, also those without searchable text.
    var itemIDs: Set<String> { Set(indexedContent.keys) }

    // MARK: - BM25 Parameters

    private let k1 = 1.2
    private let b = 0.75
    /// How much a word counts when the query is only its beginning
    private let prefixWeight = 0.5

    // MARK: - Index Structures

    /// Token → list of (itemId, weighted term frequency)
    private var postings: [String: [String: Double]] = [:]
    private var tokensByItem: [String: Set<String>] = [:]
    /// Hashes of neighbouring words, to rank "dark dashboard" above "dashboard … dark".
    private var wordPairsByItem: [String: Set<Int>] = [:]
    private(set) var traits = ItemTraits()
    /// Hash of the text each item was last indexed with, so rebuilds only touch changed items.
    private var indexedContent: [String: Int] = [:]
    private var totalDocLength: Double = 0
    private var vocabularyChanged = false
    /// Item ID → total weighted token count
    private var docLengths: [String: Double] = [:]
    /// Average document length across all indexed items
    private var avgDocLength: Double = 0
    /// Total number of indexed documents
    private var docCount: Int = 0
    /// Sorted vocabulary for prefix search via binary search
    private var sortedVocabulary: [String] = []

    // MARK: - Embedding Structures

    /// Pre-computed item embeddings (averaged word vectors). Built in background.
    private var itemEmbeddings: [String: [Double]] = [:]
    /// Hash of the text each embedding was built from, including text without a usable vector.
    private var embeddedContent: [String: Int] = [:]
    /// Whether embeddings are ready for search
    private var embeddingsReady = false
    private var embeddingBuildGeneration = 0
    private var pendingEmbeddingChanges: Set<String>?
    private var embeddingBuild: Task<Void, Never>?
    /// Word embedding model (static word vectors, no neural network)
    nonisolated(unsafe) private static let wordEmbedding = NLEmbedding.wordEmbedding(for: .english)
    nonisolated private static let wordEmbeddingLock = NSLock()
    /// Embedding dimension
    private var embeddingDimension: Int { Self.wordEmbedding?.dimension ?? 0 }
    /// Minimum similarity for embedding-only results
    private let embeddingSimilarityThreshold: Double = 0.65
    /// Only use embeddings when BM25 returns fewer than this many results
    private let embeddingFallbackThreshold = 3

    // MARK: - Field Weights

    /// Someone's own words say most about why they'd look for an item.
    private let commentWeight = 3.0
    private let patternWeight = 3.0
    private let summaryWeight = 2.0
    private let contextWeight = 1.0
    private let embeddedMetadataWeight = 2.0

    // MARK: - Tokenization & Text Helpers

    nonisolated static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }

    /// Compose searchable text from analysis result fields.
    private nonisolated static func searchableText(from result: AnalysisResult) -> String {
        "\(result.imageSummary) \(result.patterns.map(\.name).joined(separator: " ")) \(result.imageContext) \(result.moments?.map(\.text).joined(separator: " ") ?? "")"
    }

    private func searchableText(of item: MediaItem) -> String {
        ([item.analysisResult.map(Self.searchableText)].compactMap { $0 } + commentTexts(item.id)).joined(separator: " ")
    }

    private nonisolated static let wordsEndingInS: Set<String> = [
        "always", "canvas", "lens", "news", "series", "species", "windows",
    ]

    /// The singular of a plural English word, or the word itself.
    nonisolated static func singular(_ word: String) -> String {
        guard word.count > 3, word.hasSuffix("s"), !wordsEndingInS.contains(word),
              !["ss", "us", "is"].contains(where: word.hasSuffix) else { return word }
        if word.hasSuffix("ies"), word.count > 4 { return word.dropLast(3) + "y" }
        if ["sses", "shes", "ches", "xes", "zes"].contains(where: word.hasSuffix) { return String(word.dropLast(2)) }
        return String(word.dropLast())
    }

    /// Every spelling that counts as the same word as `term`.
    private nonisolated static func forms(of term: String) -> Set<String> {
        let base = singular(term)
        var forms: Set<String> = [term, base, base + "s", base + "es"]
        if base.hasSuffix("y") { forms.insert(base.dropLast() + "ies") }
        return forms.filter { singular($0) == base }
    }

    /// Whether `text` has each word of `query`, by the same rules as a search.
    nonisolated static func containsEveryWord(of query: String, in text: String) -> Bool {
        let terms = tokenize(query).map { (term: $0, forms: forms(of: $0)) }
        let words = tokenize(text)
        return !terms.isEmpty && terms.allSatisfy { term, forms in
            words.contains { forms.contains($0) || $0.hasPrefix(term) }
        }
    }

    /// `text` with the words that match `query` in bold.
    nonisolated static func highlighting(_ query: String, in text: String) -> AttributedString {
        let terms = tokenize(query).map { (term: $0, forms: forms(of: $0)) }
        var result = AttributedString()
        var rest = Substring(text)
        while let first = rest.unicodeScalars.first {
            let isWord = CharacterSet.alphanumerics.contains(first)
            let end = rest.unicodeScalars.firstIndex { CharacterSet.alphanumerics.contains($0) != isWord } ?? rest.endIndex
            var run = AttributedString(String(rest[..<end]))
            let word = rest[..<end].lowercased()
            if isWord, terms.contains(where: { $0.forms.contains(word) || word.hasPrefix($0.term) }) {
                run.inlinePresentationIntent = .stronglyEmphasized
            }
            result += run
            rest = rest[end...]
        }
        return result
    }

    /// Only jump when every query term occurs in the same interval.
    nonisolated static func matchingMoments(_ moments: [VideoMoment], query: String) -> [VideoMoment] {
        let terms = tokenize(query)
        guard !terms.isEmpty else { return [] }
        let spellings = terms.map(forms)
        return moments.filter { moment in
            let words = tokenize(moment.text)
            return terms.indices.allSatisfy { i in
                words.contains { spellings[i].contains($0) || $0.hasPrefix(terms[i]) }
            }
        }
    }

    private nonisolated static func wordPairs(_ tokens: [String]) -> [Int] {
        let words = tokens.map(singular)
        return zip(words, words.dropFirst()).map { first, second in
            var hasher = Hasher()
            hasher.combine(first)
            hasher.combine(second)
            return hasher.finalize()
        }
    }

    private func contentHash(of item: MediaItem) -> Int {
        var hasher = Hasher()
        if let result = item.analysisResult {
            hasher.combine(result.imageSummary)
            hasher.combine(result.imageContext)
            hasher.combine(item.videoMoments)
            hasher.combine(result.patterns.map(\.name))
        }
        hasher.combine(item.isVideo ? item.embeddedVideoMetadata : nil)
        hasher.combine(commentTexts(item.id))
        return hasher.finalize()
    }

    // MARK: - Index Building

    /// Match the index to `items`. Only new, changed and removed items are processed, so this
    /// can run whenever the library changes. `resetEmbeddings` starts over for another library.
    func buildIndex(items: [MediaItem], resetEmbeddings: Bool = false) {
        if resetEmbeddings {
            embeddingBuild?.cancel()
            embeddingBuild = nil
            embeddingBuildGeneration += 1
            pendingEmbeddingChanges = nil
            itemEmbeddings.removeAll()
            embeddedContent.removeAll()
            indexedContent.removeAll()
            embeddingsReady = false
        }

        var changed = false
        let currentIDs = Set(items.map(\.id))
        for id in Set(docLengths.keys).union(indexedContent.keys).subtracting(currentIDs) {
            removeDocument(itemId: id)
            changed = true
        }
        for item in items where indexedContent[item.id] != contentHash(of: item) {
            indexItem(item)
            changed = true
        }

        guard changed else { return }
        finalizeIndex()
        print("[SearchIndex] Built index: \(docCount) docs, \(postings.count) unique tokens")
    }

    /// Build missing and outdated embeddings in the background. Non-blocking.
    @discardableResult
    func buildEmbeddingsInBackground(items: [MediaItem]) -> Task<Void, Never>? {
        guard Self.wordEmbedding != nil else {
            print("[SearchIndex] Word embeddings not available, skipping")
            return nil
        }

        // Extract text data on main actor (SwiftData models are @MainActor)
        var textData: [(id: String, content: Int, text: String)] = []
        for item in items {
            let text = searchableText(of: item)
            guard !text.isEmpty else { continue }
            let content = contentHash(of: item)
            guard embeddedContent[item.id] != content else { continue }
            textData.append((item.id, content, text))
        }
        guard !textData.isEmpty || !embeddingsReady else { return nil }

        embeddingBuild?.cancel()
        embeddingBuildGeneration += 1
        let buildGeneration = embeddingBuildGeneration
        pendingEmbeddingChanges = []

        // Compute embeddings off main actor
        let task = Task.detached(priority: .utility) { [weak self] in
            var embeddings: [String: [Double]] = [:]
            for entry in textData {
                guard !Task.isCancelled else { return }
                if let vec = Self.averageWordVectors(entry.text) {
                    embeddings[entry.id] = vec
                }
            }

            let content = Dictionary(textData.map { ($0.id, $0.content) }) { _, last in last }
            await self?.finishEmbeddingBuild(embeddings, content: content, generation: buildGeneration)
        }
        embeddingBuild = task
        return task
    }

    private func finishEmbeddingBuild(_ embeddings: [String: [Double]], content: [String: Int], generation: Int) {
        guard !Task.isCancelled, embeddingBuildGeneration == generation else { return }
        // Keep newer incremental vectors and omit items deleted after the snapshot.
        let changedIDs = pendingEmbeddingChanges ?? []
        for (id, hash) in content where !changedIDs.contains(id) && docLengths[id] != nil {
            itemEmbeddings[id] = embeddings[id]
            embeddedContent[id] = hash
        }
        pendingEmbeddingChanges = nil
        embeddingBuild = nil
        embeddingsReady = true
        self.generation += 1
        print("[SearchIndex] Built \(embeddings.count) word-vector embeddings in background")
    }

    /// Add a single item to the index (after analysis completes).
    func addToIndex(item: MediaItem) {
        pendingEmbeddingChanges?.insert(item.id)
        itemEmbeddings.removeValue(forKey: item.id)
        indexItem(item)

        let text = searchableText(of: item)
        if !text.isEmpty, docLengths[item.id] != nil {
            itemEmbeddings[item.id] = Self.averageWordVectors(text)
            embeddedContent[item.id] = contentHash(of: item)
        }
        finalizeIndex()
    }

    /// Remove a single item from the index.
    func removeFromIndex(itemId: String) {
        removeDocument(itemId: itemId)
        finalizeIndex()
    }

    private func removeDocument(itemId: String) {
        pendingEmbeddingChanges?.insert(itemId)
        itemEmbeddings.removeValue(forKey: itemId)
        embeddedContent.removeValue(forKey: itemId)
        indexedContent.removeValue(forKey: itemId)
        wordPairsByItem.removeValue(forKey: itemId)
        traits.replace(itemId: itemId, traits: [])
        replaceDocument(itemId: itemId, termFreqs: [:])
    }

    private func indexItem(_ item: MediaItem) {
        indexedContent[item.id] = contentHash(of: item)
        var termFreqs: [String: Double] = [:]
        var pairs = Set<Int>()
        if let result = item.analysisResult {
            for moment in item.videoMoments {
                let tokens = Self.tokenize(moment.text)
                pairs.formUnion(Self.wordPairs(tokens))
                for token in tokens { termFreqs[token, default: 0] += contextWeight }
            }
            let patterns = result.patterns.map { Self.tokenize($0.name) }
            let patternTokens = patterns.flatMap { $0 }
            let summaryTokens = Self.tokenize(result.imageSummary)
            let contextTokens = Self.tokenize(result.imageContext)
            for tokens in patterns + [summaryTokens, contextTokens] { pairs.formUnion(Self.wordPairs(tokens)) }
            for token in patternTokens { termFreqs[token, default: 0] += patternWeight }
            for token in summaryTokens { termFreqs[token, default: 0] += summaryWeight }
            for token in contextTokens { termFreqs[token, default: 0] += contextWeight }
        }
        if let metadata = item.embeddedVideoMetadata {
            for tokens in metadata.values.joined().map(Self.tokenize) {
                pairs.formUnion(Self.wordPairs(tokens))
                for token in tokens { termFreqs[token, default: 0] += embeddedMetadataWeight }
            }
        }
        for tokens in commentTexts(item.id).map(Self.tokenize) {
            pairs.formUnion(Self.wordPairs(tokens))
            for token in tokens { termFreqs[token, default: 0] += commentWeight }
        }
        wordPairsByItem[item.id] = pairs.isEmpty ? nil : pairs
        traits.replace(itemId: item.id, traits: item.analysisResult.map(Self.traits) ?? [])

        replaceDocument(itemId: item.id, termFreqs: termFreqs)
    }

    /// Finishing details found on all sorts of items, which say little about what an item is.
    private nonisolated static let incidentalWords: Set<String> = [
        "corner", "cursor", "drop", "hover", "mouse", "pointer", "rounded", "shadow", "state",
    ]

    private nonisolated static func traits(of result: AnalysisResult) -> Set<String> {
        var traits: Set<String> = []
        for name in result.patterns.map(\.name) + [result.imageSummary] {
            let words = tokenize(name).map(singular).filter { !incidentalWords.contains($0) }
            traits.formUnion(words)
            if words.count > 1 { traits.insert(words.joined(separator: " ")) }
        }
        return traits
    }

    private func replaceDocument(itemId: String, termFreqs: [String: Double]) {
        let tokens = Set(termFreqs.keys)
        let previousTokens = tokensByItem.removeValue(forKey: itemId) ?? []
        totalDocLength -= docLengths.removeValue(forKey: itemId) ?? 0

        for token in previousTokens.subtracting(tokens) {
            postings[token]?.removeValue(forKey: itemId)
            if postings[token]?.isEmpty == true {
                postings[token] = nil
                vocabularyChanged = true
            }
        }

        guard !tokens.isEmpty else { return }
        let length = termFreqs.values.reduce(0, +)
        docLengths[itemId] = length
        totalDocLength += length
        tokensByItem[itemId] = tokens
        for (token, tf) in termFreqs {
            if postings[token] == nil { vocabularyChanged = true }
            postings[token, default: [:]][itemId] = tf
        }
    }

    private func finalizeIndex() {
        docCount = docLengths.count
        avgDocLength = docCount > 0 ? totalDocLength / Double(docCount) : 0
        if vocabularyChanged {
            sortedVocabulary = postings.keys.sorted()
            vocabularyChanged = false
        }
        generation += 1
    }

    // MARK: - Search

    func search(query: String) -> [SearchResult] {
        scores(for: query)
            .map { SearchResult(itemId: $0.key, score: $0.value) }
            .sorted { $0.score == $1.score ? $0.itemId < $1.itemId : $0.score > $1.score }
    }

    func scores(for query: String) -> [String: Double] {
        let queryTerms = Self.tokenize(query)
        guard !queryTerms.isEmpty else { return [:] }

        // Stage 1: BM25 keyword search with AND logic. Every spelling and completion of a word
        // counts towards that one word, so repeating it can't make up for a missing one, and
        // a rare completion doesn't outrank the word itself.
        var results: [String: Double] = [:]
        for (index, term) in queryTerms.enumerated() {
            var frequencies: [String: Double] = [:]
            let forms = Self.forms(of: term)
            for token in forms.union(tokensWithPrefix(term)) {
                let weight = forms.contains(token) ? 1 : prefixWeight
                for (itemId, tf) in postings[token] ?? [:] {
                    frequencies[itemId, default: 0] += tf * weight
                }
            }

            let idf = idfScore(documentFrequency: frequencies.count)
            var matches: [String: Double] = [:]
            for (itemId, tf) in frequencies where index == 0 || results[itemId] != nil {
                matches[itemId] = (results[itemId] ?? 0)
                    + bm25Term(tf: tf, docLength: docLengths[itemId] ?? 0, idf: idf)
            }
            results = matches
        }

        let queryVec = embeddingsReady && (queryTerms.count > 1 || results.count < embeddingFallbackThreshold)
            ? Self.averageWordVectors(query) : nil

        // Rank items that use the words together, or are about the same thing, higher.
        if queryTerms.count > 1 {
            let pairs = Self.wordPairs(queryTerms)
            for (itemId, score) in results {
                let itemPairs = wordPairsByItem[itemId] ?? []
                let together = Double(pairs.count(where: itemPairs.contains)) / Double(pairs.count)
                results[itemId] = score * (1 + together + max(0, similarity(queryVec, itemId: itemId) ?? 0))
            }
        }

        // Stage 2: Embedding similarity — only when BM25 found few/no keyword matches
        if results.count < embeddingFallbackThreshold, queryVec != nil {
            // Stay below every keyword match, whose score can be close to zero for common words.
            let ceiling = min(results.values.min() ?? 1, 1) * 0.5
            for itemId in itemEmbeddings.keys where results[itemId] == nil {
                if let similarity = similarity(queryVec, itemId: itemId), similarity >= embeddingSimilarityThreshold {
                    results[itemId] = similarity * ceiling
                }
            }
        }

        return results
    }

    private func similarity(_ vector: [Double]?, itemId: String) -> Double? {
        guard let vector, let itemVector = itemEmbeddings[itemId], itemVector.count == vector.count else { return nil }
        var dot = 0.0
        vDSP_dotprD(vector, 1, itemVector, 1, &dot, vDSP_Length(vector.count))
        return dot
    }

    // MARK: - BM25 Scoring

    private func idfScore(documentFrequency df: Int) -> Double {
        guard docCount > 0, df > 0 else { return 0 }
        return log((Double(docCount) - Double(df) + 0.5) / (Double(df) + 0.5) + 1.0)
    }

    private func bm25Term(tf: Double, docLength: Double, idf: Double) -> Double {
        let numerator = tf * (k1 + 1)
        let denominator = tf + k1 * (1 - b + b * docLength / max(avgDocLength, 1))
        return idf * numerator / denominator
    }

    // MARK: - Prefix Matching

    private func tokensWithPrefix(_ prefix: String) -> [String] {
        guard !sortedVocabulary.isEmpty, prefix.count >= 2 else { return [] }

        var lo = 0, hi = sortedVocabulary.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sortedVocabulary[mid] < prefix {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        var matches: [String] = []
        while lo < sortedVocabulary.count && sortedVocabulary[lo].hasPrefix(prefix) {
            matches.append(sortedVocabulary[lo])
            lo += 1
        }
        return matches
    }

    // MARK: - Word Vector Embeddings

    /// Average word vectors for a text string. Uses static word embeddings (no neural network).
    /// Returns an L2-normalized vector, or nil if no words have embeddings.
    private nonisolated static func averageWordVectors(_ text: String) -> [Double]? {
        wordEmbeddingLock.lock()
        defer { wordEmbeddingLock.unlock() }
        guard let embedding = wordEmbedding else { return nil }
        let dim = embedding.dimension

        let words = tokenize(text)

        var sum = [Double](repeating: 0, count: dim)
        var count = 0

        for word in words {
            guard let vec = embedding.vector(for: word) else { continue }
            vDSP.add(sum, vec, result: &sum)
            count += 1
        }

        guard count > 0 else { return nil }

        // Average
        var divisor = Double(count)
        vDSP_vsdivD(sum, 1, &divisor, &sum, 1, vDSP_Length(dim))

        // L2 normalize
        var mag = 0.0
        vDSP_dotprD(sum, 1, sum, 1, &mag, vDSP_Length(dim))
        mag = sqrt(mag)
        guard mag > 0 else { return nil }
        vDSP_vsdivD(sum, 1, &mag, &sum, 1, vDSP_Length(dim))

        return sum
    }
}
