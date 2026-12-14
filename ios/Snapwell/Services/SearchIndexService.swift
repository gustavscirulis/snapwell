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

    // MARK: - BM25 Parameters

    private let k1 = 1.2
    private let b = 0.75

    // MARK: - Index Structures

    /// Token → list of (itemId, weighted term frequency)
    private var postings: [String: [String: Double]] = [:]
    private var tokensByItem: [String: Set<String>] = [:]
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
        "\(result.imageSummary) \(result.patterns.map(\.name).joined(separator: " ")) \(result.imageContext)"
    }

    // MARK: - Index Building

    /// Build the full index from all items. Call once at startup.
    func buildIndex(items: [MediaItem], resetEmbeddings: Bool = false) {
        if resetEmbeddings {
            embeddingBuild?.cancel()
            embeddingBuild = nil
            embeddingBuildGeneration += 1
            pendingEmbeddingChanges = nil
            itemEmbeddings.removeAll()
            embeddingsReady = false
        }
        postings = [:]
        docLengths = [:]
        tokensByItem = [:]
        totalDocLength = 0
        vocabularyChanged = true

        for item in items {
            indexItem(item)
        }

        itemEmbeddings = itemEmbeddings.filter { docLengths[$0.key] != nil }
        finalizeIndex()
        print("[SearchIndex] Built index: \(docCount) docs, \(postings.count) unique tokens")
    }

    /// Build embeddings for all items in the background. Non-blocking.
    @discardableResult
    func buildEmbeddingsInBackground(items: [MediaItem]) -> Task<Void, Never>? {
        guard Self.wordEmbedding != nil else {
            print("[SearchIndex] Word embeddings not available, skipping")
            return nil
        }

        // Extract text data on main actor (SwiftData models are @MainActor)
        var textData: [(id: String, text: String)] = []
        for item in items {
            guard let result = item.analysisResult else { continue }
            let text = Self.searchableText(from: result)
            textData.append((id: item.id, text: text))
        }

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

            await self?.finishEmbeddingBuild(embeddings, generation: buildGeneration)
        }
        embeddingBuild = task
        return task
    }

    private func finishEmbeddingBuild(_ embeddings: [String: [Double]], generation: Int) {
        guard !Task.isCancelled, embeddingBuildGeneration == generation else { return }
        // Keep newer incremental vectors and omit items deleted after the snapshot.
        let changedIDs = pendingEmbeddingChanges ?? []
        let changedEmbeddings = itemEmbeddings.filter { changedIDs.contains($0.key) && docLengths[$0.key] != nil }
        itemEmbeddings = embeddings.filter { !changedIDs.contains($0.key) && docLengths[$0.key] != nil }
        itemEmbeddings.merge(changedEmbeddings) { _, current in current }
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

        if let result = item.analysisResult, docLengths[item.id] != nil {
            itemEmbeddings[item.id] = Self.averageWordVectors(Self.searchableText(from: result))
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
        replaceDocument(itemId: itemId, termFreqs: [:])
    }

    private func indexItem(_ item: MediaItem) {
        var termFreqs: [String: Double] = [:]
        if let result = item.analysisResult {
            let patternTokens = result.patterns.flatMap { Self.tokenize($0.name) }
            let summaryTokens = Self.tokenize(result.imageSummary)
            let contextTokens = Self.tokenize(result.imageContext)
            for token in patternTokens { termFreqs[token, default: 0] += patternWeight }
            for token in summaryTokens { termFreqs[token, default: 0] += summaryWeight }
            for token in contextTokens { termFreqs[token, default: 0] += contextWeight }
        }
        if let metadata = item.embeddedVideoMetadata {
            for values in metadata.values {
                for token in values.flatMap(Self.tokenize) {
                    termFreqs[token, default: 0] += embeddedMetadataWeight
                }
            }
        }

        replaceDocument(itemId: item.id, termFreqs: termFreqs)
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

        // Stage 1: BM25 keyword search with AND logic
        var bm25Scores: [String: Double] = [:]
        var termMatches: [String: Int] = [:]

        for term in queryTerms {
            var matchedIds = Set<String>()

            if let list = postings[term] {
                let idf = idfScore(documentFrequency: list.count)
                for (itemId, tf) in list {
                    bm25Scores[itemId, default: 0] += bm25Term(tf: tf, docLength: docLengths[itemId] ?? 0, idf: idf)
                    matchedIds.insert(itemId)
                }
            }

            let prefixMatches = tokensWithPrefix(term)
            for matchedToken in prefixMatches {
                guard matchedToken != term, let list = postings[matchedToken] else { continue }
                let idf = idfScore(documentFrequency: list.count)
                for (itemId, tf) in list {
                    bm25Scores[itemId, default: 0] += bm25Term(tf: tf, docLength: docLengths[itemId] ?? 0, idf: idf) * 0.7
                    matchedIds.insert(itemId)
                }
            }

            for id in matchedIds {
                termMatches[id, default: 0] += 1
            }
        }

        let requiredTermCount = queryTerms.count
        var results: [String: Double] = [:]
        for (id, score) in bm25Scores where termMatches[id] == requiredTermCount {
            results[id] = score
        }

        // Stage 2: Embedding similarity — only when BM25 found few/no keyword matches
        if embeddingsReady, results.count < embeddingFallbackThreshold,
           let queryVec = Self.averageWordVectors(query) {
            let dim = queryVec.count
            for (itemId, itemVec) in itemEmbeddings {
                // Skip items already found by BM25
                if results[itemId] != nil { continue }
                guard itemVec.count == dim else { continue }

                var dot = 0.0
                vDSP_dotprD(queryVec, 1, itemVec, 1, &dot, vDSP_Length(dim))
                if dot >= embeddingSimilarityThreshold {
                    // Add with a lower score so BM25 matches always rank first
                    results[itemId] = dot * 0.5
                }
            }
        }

        return results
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
