import CoreGraphics
import Foundation

/// What finding duplicates needs to know about an item.
struct DuplicateItem: Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case image, gif, video }

    let id: String
    let kind: Kind
    let width: Int
    let height: Int
    let duration: Double?
    let createdAt: Date
    /// The Spaces that hide it from All Media.
    let hiddenSpaceIDs: Set<String>
    let filename: String

    @MainActor
    init(_ item: MediaItem) {
        self.init(
            id: item.id, kind: item.isVideo ? .video : item.isGIF ? .gif : .image, width: item.width, height: item.height,
            duration: item.duration, createdAt: item.createdAt,
            hiddenSpaceIDs: Set(item.spaces.filter(\.hideFromAllMedia).map(\.id)), filename: item.filename)
    }

    init(
        id: String, kind: Kind = .image, width: Int, height: Int, duration: Double? = nil, createdAt: Date = .distantPast,
        hiddenSpaceIDs: Set<String> = [], filename: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.width = width
        self.height = height
        self.duration = duration
        self.createdAt = createdAt
        self.hiddenSpaceIDs = hiddenSpaceIDs
        self.filename = filename ?? "\(id).png"
    }

    var pixelCount: Int { width * height }

    /// Whether the two may be shown together. An item that is hidden from All Media only appears beside items
    /// of the same Space, and keeping either of them never changes what All Media shows.
    func canBeGrouped(with other: DuplicateItem) -> Bool {
        guard kind == other.kind, hiddenSpaceIDs.isEmpty == other.hiddenSpaceIDs.isEmpty,
              hiddenSpaceIDs.isEmpty || !hiddenSpaceIDs.isDisjoint(with: other.hiddenSpaceIDs) else { return false }
        guard kind == .video else { return true }
        // A still frame says little about the rest of a video.
        guard let duration, let otherDuration = other.duration else { return false }
        return abs(duration - otherDuration) <= 0.5
    }
}

/// Two items by ID, in a fixed order.
struct DuplicatePair: Hashable, Codable, Sendable {
    let first: String
    let second: String

    init(_ a: String, _ b: String) {
        (first, second) = a < b ? (a, b) : (b, a)
    }
}

/// Versions of one picture. The suggested one to keep comes first.
struct DuplicateGroup: Equatable, Identifiable, Sendable {
    enum Difference: Equatable, Sendable {
        case suggested, identical, smaller, cropped, wider, edited
    }

    struct Version: Equatable, Identifiable, Sendable {
        let id: String
        let difference: Difference
        /// The part of the suggested version that this one shows, when they were compared directly.
        let area: CGRect?
    }

    let versions: [Version]
    /// Every file is the same, byte for byte.
    let isExact: Bool
    var id: String { versions.map(\.id).sorted().joined(separator: "_") }

    /// Joins matching pairs into groups. `settled` pairs were already decided by someone.
    static func make(
        items: [String: DuplicateItem], matches: [DuplicatePair: DuplicateMatch], contents: [String: String],
        settled: Set<DuplicatePair>
    ) -> [DuplicateGroup] {
        var links: [String: Set<String>] = [:]
        func link(_ a: String, _ b: String) {
            guard !settled.contains(DuplicatePair(a, b)), let first = items[a], let second = items[b],
                  first.canBeGrouped(with: second) else { return }
            links[a, default: []].insert(b)
            links[b, default: []].insert(a)
        }
        for pair in matches.keys { link(pair.first, pair.second) }
        for same in Dictionary(grouping: contents.keys, by: { contents[$0]! }).values {
            for (index, a) in same.enumerated() { for b in same[..<index] { link(a, b) } }
        }

        var seen: Set<String> = []
        var groups: [DuplicateGroup] = []
        for start in links.keys.sorted() where seen.insert(start).inserted {
            var members = [start], next = 0
            while next < members.count {
                for id in links[members[next]] ?? [] where seen.insert(id).inserted { members.append(id) }
                next += 1
            }
            groups.append(group(
                of: members.compactMap { items[$0] }, matches: matches, contents: contents))
        }
        var newest: [String: Date] = [:]
        for group in groups {
            let dates: [Date] = group.versions.compactMap { items[$0.id]?.createdAt }
            newest[group.id] = dates.max() ?? .distantPast
        }
        return groups.sorted { (a: DuplicateGroup, b: DuplicateGroup) -> Bool in
            let (first, second): (Date, Date) = (newest[a.id] ?? .distantPast, newest[b.id] ?? .distantPast)
            return first == second ? a.id < b.id : first > second
        }
    }

    private static func group(
        of members: [DuplicateItem], matches: [DuplicatePair: DuplicateMatch], contents: [String: String]
    ) -> DuplicateGroup {
        let ordered = members.sorted {
            if $0.pixelCount != $1.pixelCount { return $0.pixelCount > $1.pixelCount }
            return $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
        }
        let best = ordered[0]
        let versions = ordered.map { item -> Version in
            guard item.id != best.id else { return Version(id: item.id, difference: .suggested, area: nil) }
            if let content = contents[item.id], content == contents[best.id] {
                return Version(id: item.id, difference: .identical, area: nil)
            }
            let match = matches[DuplicatePair(item.id, best.id)]
            let isFirst = item.id < best.id
            switch match?.part {
            case .first where isFirst, .second where !isFirst:
                return Version(id: item.id, difference: .cropped, area: match?.area)
            case .first, .second:
                return Version(id: item.id, difference: .wider, area: nil)
            case .neither, nil:
                let isSmaller = Double(item.pixelCount) < Double(best.pixelCount) * 0.9
                return Version(id: item.id, difference: isSmaller ? .smaller : .edited, area: match?.area)
            }
        }
        let known = Set(ordered.map { contents[$0.id] })
        return DuplicateGroup(versions: versions, isExact: known.count == 1 && known.first! != nil)
    }
}
