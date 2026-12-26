import CoreGraphics
import Foundation

struct CanvasItemShape: Equatable, Sendable {
    let id: String
    /// Width divided by height.
    let aspectRatio: CGFloat
}

enum CanvasCorner: CaseIterable, Sendable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    var isLeading: Bool { self == .topLeading || self == .bottomLeading }
    var isTop: Bool { self == .topLeading || self == .topTrailing }
}

extension CanvasPlacement {
    func rect(aspectRatio: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: width, height: width / max(aspectRatio, 0.01))
    }
}

/// Pure layout rules for a Space's canvas.
enum CanvasGeometry {
    static let gap: CGFloat = 20
    static let minimumWidth: CGFloat = 64

    /// The same on every launch and device, unlike `Hasher`.
    static func stableHash(_ id: String) -> UInt64 {
        id.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }

    static func rects(_ placements: CanvasPlacements, shapes: [CanvasItemShape]) -> [String: CGRect] {
        var result: [String: CGRect] = [:]
        for shape in shapes {
            if let placement = placements[shape.id] { result[shape.id] = placement.rect(aspectRatio: shape.aspectRatio) }
        }
        return result
    }

    static func bounds(_ rects: some Sequence<CGRect>) -> CGRect? {
        let union = rects.reduce(CGRect.null) { $0.union($1) }
        return union.isNull ? nil : union
    }

    // MARK: - Placing

    /// Gives every item without a position a place of its own. A new canvas starts as loose
    /// columns. Later arrivals go to the nearest free spot, without moving anything else.
    static func placing(_ shapes: [CanvasItemShape], in existing: CanvasPlacements) -> CanvasPlacements {
        let missing = shapes.filter { existing[$0.id] == nil }
        guard !missing.isEmpty else { return existing }
        // Positions of items that left the Space are kept for Undo, but don't take up room.
        var rects = Self.rects(existing, shapes: shapes)
        guard !rects.isEmpty else { return existing.merging(looseColumns(missing)) { first, _ in first } }

        var result = existing
        var top = existing.values.map(\.z).max() ?? 0
        for shape in missing {
            let width: CGFloat = 240
            let size = CGSize(width: width, height: width / max(shape.aspectRatio, 0.01))
            let origin = freeSpot(for: size, among: Array(rects.values))
            top += 1
            result[shape.id] = CanvasPlacement(x: origin.x, y: origin.y, width: width, z: top)
            rects[shape.id] = CGRect(origin: origin, size: size)
        }
        return result
    }

    private static func looseColumns(_ shapes: [CanvasItemShape]) -> CanvasPlacements {
        let columnCount = max(1, min(shapes.count, Int((Double(shapes.count) * 1.6).squareRoot().rounded())))
        let columnWidth: CGFloat = 270
        var heights = (0..<columnCount).map { CGFloat(($0 * 37) % 64) }
        var result: CanvasPlacements = [:]
        for (index, shape) in shapes.enumerated() {
            let column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            let hash = stableHash(shape.id)
            // Slightly different widths and gaps keep it from looking like the grid.
            let width = columnWidth * (0.84 + 0.16 * CGFloat(hash % 101) / 100)
            let x = CGFloat(column) * (columnWidth + 26) + (columnWidth - width) * CGFloat((hash >> 8) % 101) / 100
            result[shape.id] = CanvasPlacement(x: x, y: heights[column], width: width, z: index + 1)
            heights[column] += width / max(shape.aspectRatio, 0.01) + 22 + CGFloat((hash >> 16) % 16)
        }
        return result
    }

    private static func freeSpot(for size: CGSize, among rects: [CGRect]) -> CGPoint {
        guard let bounds = bounds(rects) else { return .zero }
        // Beside or below an existing item, whichever free spot is nearest the middle.
        var candidates: [CGPoint] = []
        for rect in rects {
            candidates += [
                CGPoint(x: rect.maxX + gap, y: rect.minY),
                CGPoint(x: rect.minX - gap - size.width, y: rect.minY),
                CGPoint(x: rect.minX, y: rect.maxY + gap),
                CGPoint(x: rect.minX, y: rect.minY - gap - size.height),
            ]
        }
        func distance(_ point: CGPoint) -> CGFloat {
            hypot(point.x + size.width / 2 - bounds.midX, point.y + size.height / 2 - bounds.midY)
        }
        return candidates.sorted { distance($0) < distance($1) }.first { point in
            let spot = CGRect(origin: point, size: size).insetBy(dx: 1 - gap, dy: 1 - gap)
            return !rects.contains { $0.intersects(spot) }
        } ?? CGPoint(x: bounds.maxX + gap, y: bounds.minY)
    }

    // MARK: - Lean

    /// A picture resting on another one leans a little. On its own it lies straight.
    static func leans(_ rects: [String: CGRect], order: [String: Int]) -> [String: Double] {
        let stack = rects.map { (id: $0.key, rect: $0.value, order: order[$0.key] ?? 0) }
            .sorted { $0.order < $1.order }
        var result: [String: Double] = [:]
        for (index, card) in stack.enumerated() {
            var overlap: CGFloat = 0
            for below in stack[..<index] where below.order < card.order && below.rect.intersects(card.rect) {
                let shared = card.rect.intersection(below.rect)
                guard shared.width > 10, shared.height > 10 else { continue }
                overlap = max(overlap, min(shared.width, shared.height))
            }
            guard overlap > 0 else { continue }
            result[card.id] = Double(min(1, overlap / 40)) * (stableHash(card.id) % 2 == 0 ? 2 : -2.2)
        }
        return result
    }

    // MARK: - Settling

    /// How far to move `rect` so that a nearby edge lines up, or so that it sits one gap away
    /// from a neighbour. With `corner`, only the edges at that corner may move.
    static func settle(
        _ rect: CGRect, among others: [CGRect], within distance: CGFloat, corner: CanvasCorner? = nil
    ) -> (dx: CGFloat?, dy: CGFloat?) {
        var dx: CGFloat?
        var dy: CGFloat?
        func consider(_ delta: CGFloat, _ best: inout CGFloat?) {
            if abs(delta) < distance, abs(delta) < abs(best ?? .infinity) { best = delta }
        }
        for other in others where other.insetBy(dx: -80, dy: -80).intersects(rect) {
            let sharesRows = other.minY < rect.maxY && other.maxY > rect.minY
            let sharesColumns = other.minX < rect.maxX && other.maxX > rect.minX
            if corner?.isLeading != false {
                consider(other.minX - rect.minX, &dx)
                if sharesRows { consider(other.maxX + gap - rect.minX, &dx) }
            }
            if corner?.isLeading != true {
                consider(other.maxX - rect.maxX, &dx)
                if sharesRows { consider(other.minX - gap - rect.maxX, &dx) }
            }
            if corner?.isTop != false {
                consider(other.minY - rect.minY, &dy)
                if sharesColumns { consider(other.maxY + gap - rect.minY, &dy) }
            }
            if corner?.isTop != true {
                consider(other.maxY - rect.maxY, &dy)
                if sharesColumns { consider(other.minY - gap - rect.maxY, &dy) }
            }
        }
        return (dx, dy)
    }

    // MARK: - Moving

    /// How near an edge has to be to line up with it, in points on screen.
    static let settleDistance: CGFloat = 11

    static func isThrown(_ velocity: CGSize) -> Bool { hypot(velocity.width, velocity.height) > 250 }

    /// How far a picture goes when it's let go at `velocity`, in screen points per second. A thrown
    /// one glides on to where a scroll view with a fast deceleration rate would come to rest.
    static func landing(_ translation: CGSize, velocity: CGSize, zoom: CGFloat) -> CGSize {
        guard isThrown(velocity) else { return translation }
        return CGSize(
            width: translation.width + velocity.width * 0.099 / zoom,
            height: translation.height + velocity.height * 0.099 / zoom
        )
    }

    /// Puts pictures down in front of the others, lined up with what is near.
    static func moved(
        _ ids: Set<String>, in placements: CanvasPlacements, shapes: [CanvasItemShape], by delta: CGSize,
        settlingWithin distance: CGFloat
    ) -> CanvasPlacements {
        var delta = delta
        let rects = Self.rects(placements, shapes: shapes)
        if let moving = bounds(rects.filter { ids.contains($0.key) }.values) {
            let settled = settle(
                moving.offsetBy(dx: delta.width, dy: delta.height),
                among: rects.filter { !ids.contains($0.key) }.map(\.value), within: distance
            )
            delta.width += settled.dx ?? 0
            delta.height += settled.dy ?? 0
        }
        var changes: CanvasPlacements = [:]
        var top = placements.values.map(\.z).max() ?? 0
        for (id, placement) in placements.filter({ ids.contains($0.key) }).sorted(by: { $0.value.z < $1.value.z }) {
            top += 1
            changes[id] = placement
            changes[id]?.x += delta.width
            changes[id]?.y += delta.height
            changes[id]?.z = top
        }
        return changes
    }

    // MARK: - Resizing

    /// The new width when `corner` is dragged by `delta`. The corner follows the pointer along the
    /// picture's diagonal, and resists below the smallest size.
    static func resizedWidth(_ rect: CGRect, corner: CanvasCorner, by delta: CGSize) -> CGFloat {
        let dx = corner.isLeading ? -delta.width : delta.width
        let dy = corner.isTop ? -delta.height : delta.height
        let diagonal = rect.width * rect.width + rect.height * rect.height
        guard diagonal > 0 else { return minimumWidth }
        let width = rect.width * (1 + (dx * rect.width + dy * rect.height) / diagonal)
        guard width < minimumWidth else { return width }
        let excess = minimumWidth - width
        return minimumWidth - excess * 0.55 * minimumWidth / (minimumWidth + 0.55 * excess) * 0.5
    }

    /// `rect` at a new width, with the corner opposite `corner` staying where it is.
    static func resized(_ rect: CGRect, corner: CanvasCorner, width: CGFloat) -> CGRect {
        let height = rect.width > 0 ? rect.height * width / rect.width : rect.height
        return CGRect(
            x: corner.isLeading ? rect.maxX - width : rect.minX,
            y: corner.isTop ? rect.maxY - height : rect.minY,
            width: width, height: height
        )
    }

    /// The width that lines the dragged corner up with a nearby edge.
    static func settledWidth(
        _ rect: CGRect, corner: CanvasCorner, among others: [CGRect], within distance: CGFloat
    ) -> CGFloat {
        let settled = settle(rect, among: others, within: distance, corner: corner)
        let aspectRatio = rect.height > 0 ? rect.width / rect.height : 1
        let changes = [
            settled.dx.map { corner.isLeading ? -$0 : $0 },
            settled.dy.map { (corner.isTop ? -$0 : $0) * aspectRatio },
        ].compactMap { $0 }
        let change = changes.min { abs($0) < abs($1) } ?? 0
        return max(minimumWidth, rect.width + change)
    }

    // MARK: - Hovering

    /// The picture under the pointer. Just outside a picture still counts, because its corner
    /// grabbers reach past the edge. At its corners `current` stays the one, also over a neighbour.
    static func hovered(
        at point: CGPoint, rects: [String: CGRect], order: [String: Int], current: String?, margin: CGFloat
    ) -> String? {
        func top(_ margin: CGFloat) -> String? {
            rects.filter { $0.value.insetBy(dx: -margin, dy: -margin).contains(point) }
                .max { (order[$0.key] ?? 0, $0.key) < (order[$1.key] ?? 0, $1.key) }?.key
        }
        if let current, let rect = rects[current], rect.insetBy(dx: -margin, dy: -margin).contains(point),
           min(abs(point.x - rect.minX), abs(point.x - rect.maxX)) <= margin,
           min(abs(point.y - rect.minY), abs(point.y - rect.maxY)) <= margin { return current }
        if let inside = top(0) { return inside }
        if let current, rects[current]?.insetBy(dx: -margin, dy: -margin).contains(point) == true { return current }
        return top(margin)
    }

    // MARK: - Touch

    /// Whether a finger at `point` is on the resize handle at the bottom right of `picture`. All in
    /// points on screen. A small picture keeps its middle, and close neighbours stay reachable.
    static func isOnResizeHandle(_ point: CGPoint, picture: CGRect, neighbours: some Sequence<CGRect>) -> Bool {
        let dx = point.x - picture.maxX, dy = point.y - picture.maxY
        let inward = min(22, min(picture.width, picture.height) * 0.3)
        guard dx >= -inward, dy >= -inward, dx <= 34, dy <= 34 else { return false }
        // The curve itself is this near, also where it's drawn over a neighbour.
        return max(dx, dy) <= 14 || !neighbours.contains { $0.contains(point) }
    }

    // MARK: - Tidy Up

    /// Finds the groups someone arranged, and lines up the pictures inside each one. Groups stay
    /// where they are, and pictures keep about their place and size in the group.
    static func tidied(_ placements: CanvasPlacements, shapes: [CanvasItemShape]) -> CanvasPlacements {
        let ids = shapes.map(\.id).filter { placements[$0] != nil }.sorted()
        let placed = Self.rects(placements, shapes: shapes)
        var rects = ids.compactMap { placed[$0] }
        guard !rects.isEmpty else { return placements }

        let typicalSize = typicalSize(rects)
        let groups = groups(rects)
        for group in groups {
            guard let tidied = CanvasTidyGroup(group.map { rects[$0] }, typicalSize: typicalSize).tidied() else { continue }
            for (index, rect) in zip(group, tidied) { rects[index] = rect }
        }
        let blocks = groups.map { group in bounds(group.map { rects[$0] }) ?? .null }
        // Wide enough apart that the next Tidy Up sees the same groups.
        let separated = separated(blocks, by: max(gap * 3, typicalSize * 0.45))
        for (group, (before, after)) in zip(groups, zip(blocks, separated)) {
            for index in group {
                rects[index] = rects[index].offsetBy(dx: after.minX - before.minX, dy: after.minY - before.minY)
            }
        }

        var result = placements
        for (id, rect) in zip(ids, rects) {
            result[id]?.x = rect.minX
            result[id]?.y = rect.minY
            result[id]?.width = rect.width
        }
        return result
    }

    /// What Tidy Up moves or resizes. Empty when everything is tidy already.
    static func tidyChanges(_ placements: CanvasPlacements, shapes: [CanvasItemShape]) -> CanvasPlacements {
        tidied(placements, shapes: shapes).filter { id, tidied in
            guard let current = placements[id] else { return false }
            return max(abs(tidied.x - current.x), abs(tidied.y - current.y), abs(tidied.width - current.width)) > 0.5
        }
    }

    private static func typicalSize(_ rects: [CGRect]) -> CGFloat {
        rects.map { ($0.width * $0.height).squareRoot() }.sorted()[rects.count / 2]
    }

    private static func distance(_ first: CGRect, _ second: CGRect) -> CGFloat {
        hypot(
            max(0, first.minX - second.maxX, second.minX - first.maxX),
            max(0, first.minY - second.maxY, second.minY - first.maxY)
        )
    }

    /// Pictures belong together when they are near each other compared with the space around them.
    static func groups(_ rects: [CGRect]) -> [[Int]] {
        guard rects.count > 1 else { return rects.indices.map { [$0] } }
        // The shortest links that connect every picture.
        var links: [(distance: CGFloat, first: Int, second: Int)] = []
        var nearest = rects.indices.dropFirst().map { (index: $0, distance: distance(rects[0], rects[$0]), link: 0) }
        while let next = nearest.indices.min(by: { nearest[$0].distance < nearest[$1].distance }) {
            let added = nearest.remove(at: next)
            links.append((added.distance, added.index, added.link))
            for other in nearest.indices {
                let distance = distance(rects[added.index], rects[nearest[other].index])
                if distance < nearest[other].distance {
                    nearest[other].distance = distance
                    nearest[other].link = added.index
                }
            }
        }

        // Links are followed up to the first clear jump in length.
        let size = typicalSize(rects)
        var reach = max(size * 0.2, gap * 1.5)
        var group = Array(rects.indices)
        for link in links.sorted(by: { $0.distance < $1.distance }) {
            guard link.distance <= reach * 1.5, link.distance < max(size * 0.9, gap * 1.5) else { break }
            reach = max(reach, link.distance)
            let (kept, merged) = (group[link.first], group[link.second])
            for index in group.indices where group[index] == merged { group[index] = kept }
        }
        return Dictionary(grouping: rects.indices) { group[$0] }.values.sorted { $0[0] < $1[0] }
    }

    /// Pushes blocks apart, each as little as possible, until all are `space` from each other.
    private static func separated(_ blocks: [CGRect], by space: CGFloat) -> [CGRect] {
        var blocks = blocks
        for _ in 0..<300 {
            var isSettled = true
            for first in blocks.indices {
                for second in blocks.indices where second > first {
                    let (a, b) = (blocks[first], blocks[second])
                    let x = min(a.maxX, b.maxX) - max(a.minX, b.minX) + space
                    let y = min(a.maxY, b.maxY) - max(a.minY, b.minY) + space
                    guard min(x, y) > 0.01 else { continue }
                    isSettled = false
                    let push = min(x, y) / 2 + 0.01
                    let dx = x < y ? (a.midX > b.midX ? push : -push) : 0
                    let dy = x < y ? 0 : (a.midY > b.midY ? push : -push)
                    blocks[first] = a.offsetBy(dx: dx, dy: dy)
                    blocks[second] = b.offsetBy(dx: -dx, dy: -dy)
                }
            }
            if isSettled { break }
        }
        return blocks
    }
}

/// Fits one group of pictures into a block with straight sides and even gaps. Of the ways to
/// divide the block into rows and columns, it takes the one that changes the group the least.
private struct CanvasTidyGroup {
    private indirect enum Content {
        case picture(Int)
        case row([Part])
        case column([Part])
    }

    /// Part of the block. Its height is `slope * width + offset`, as the gaps don't grow with it.
    private struct Part {
        let content: Content
        let slope: CGFloat
        let offset: CGFloat

        init(picture index: Int, _ rect: CGRect) {
            content = .picture(index)
            slope = rect.height / rect.width
            offset = 0
        }

        init(column parts: [Part]) {
            content = .column(parts)
            slope = parts.reduce(0) { $0 + $1.slope }
            offset = parts.reduce(CanvasGeometry.gap * CGFloat(parts.count - 1)) { $0 + $1.offset }
        }

        init(row parts: [Part]) {
            content = .row(parts)
            slope = 1 / parts.reduce(0) { $0 + 1 / $1.slope }
            let gaps = CanvasGeometry.gap * CGFloat(parts.count - 1)
            offset = slope * (parts.reduce(0) { $0 + $1.offset / $1.slope } - gaps)
        }

        func place(at origin: CGPoint, width: CGFloat, in rects: inout [CGRect]) {
            switch content {
            case .picture(let index):
                rects[index] = CGRect(x: origin.x, y: origin.y, width: width, height: width * slope)
            case .column(let parts):
                var y = origin.y
                for part in parts {
                    part.place(at: CGPoint(x: origin.x, y: y), width: width, in: &rects)
                    y += part.slope * width + part.offset + CanvasGeometry.gap
                }
            case .row(let parts):
                let height = slope * width + offset
                var x = origin.x
                for part in parts {
                    let partWidth = (height - part.offset) / part.slope
                    part.place(at: CGPoint(x: x, y: origin.y), width: partWidth, in: &rects)
                    x += partWidth + CanvasGeometry.gap
                }
            }
        }
    }

    /// Every division is tried up to this size. Larger groups get plain rows or columns.
    private static let largestDivided = 12
    private static let keptPerSubset = 4

    private let rects: [CGRect]
    private let typicalSize: CGFloat
    private var layout: [CGRect]
    private var best: [Int: [Part]] = [:]

    init(_ rects: [CGRect], typicalSize: CGFloat) {
        self.rects = rects
        self.typicalSize = typicalSize
        layout = rects
    }

    /// Nil when the group can stay as it is.
    func tidied() -> [CGRect]? {
        guard rects.count > 1 else { return nil }
        var search = self
        let all = Array(rects.indices)
        let parts = rects.count <= Self.largestDivided ? search.divisions(of: all) : search.rowsAndColumns()
        guard let part = parts.first, search.change(all, as: part) < .infinity else { return nil }
        return search.layout
    }

    private func sorted(_ indices: [Int], byRow: Bool) -> [Int] {
        indices.sorted {
            let first = byRow ? rects[$0].midY : rects[$0].midX
            let second = byRow ? rects[$1].midY : rects[$1].midX
            return first == second ? $0 < $1 : first < second
        }
    }

    private mutating func divisions(of indices: [Int]) -> [Part] {
        if indices.count == 1 { return [Part(picture: indices[0], rects[indices[0]])] }
        let key = indices.reduce(0) { $0 | 1 << $1 }
        if let known = best[key] { return known }
        var options: [(change: CGFloat, part: Part)] = []
        for byRow in [false, true] {
            let order = sorted(indices, byRow: byRow)
            for cut in 1..<order.count {
                let after = divisions(of: Array(order[cut...]))
                for first in divisions(of: Array(order[..<cut])) {
                    for second in after {
                        let part = byRow ? Part(column: [first, second]) : Part(row: [first, second])
                        options.append((change(indices, as: part), part))
                    }
                }
            }
        }
        let kept = options.sorted { $0.change < $1.change }.prefix(Self.keptPerSubset).map(\.part)
        best[key] = kept
        return kept
    }

    private mutating func rowsAndColumns() -> [Part] {
        let all = Array(rects.indices)
        var result: (change: CGFloat, part: Part)?
        for byRow in [false, true] {
            let order = sorted(all, byRow: byRow)
            let centers = order.map { byRow ? rects[$0].midY : rects[$0].midX }
            let lengths = order.map { byRow ? rects[$0].width / rects[$0].height : rects[$0].height / rects[$0].width }
            let widestJumps = order.indices.dropFirst().sorted {
                let first = centers[$0] - centers[$0 - 1], second = centers[$1] - centers[$1 - 1]
                return first == second ? $0 < $1 : first > second
            }
            for count in 1...min(order.count, 40) {
                for cuts in [Array(widestJumps.prefix(count - 1)).sorted(), Self.evenCuts(lengths, count: count)] {
                    let lines = zip([0] + cuts, cuts + [order.count]).map { start, end in
                        sorted(Array(order[start..<end]), byRow: !byRow).map { Part(picture: $0, rects[$0]) }
                    }
                    let part = byRow
                        ? Part(column: lines.map { Part(row: $0) }) : Part(row: lines.map { Part(column: $0) })
                    let change = change(all, as: part)
                    if change < result?.change ?? .infinity { result = (change, part) }
                }
            }
        }
        return result.map { [$0.part] } ?? []
    }

    /// Where to start a new line so that all lines are about as long.
    private static func evenCuts(_ lengths: [CGFloat], count: Int) -> [Int] {
        let target = lengths.reduce(0, +) / CGFloat(count)
        var cuts: [Int] = []
        var used: CGFloat = 0
        for (index, length) in lengths.enumerated() {
            if used > 0, cuts.count < count - 1, used + length / 2 > target {
                cuts.append(index)
                used = 0
            }
            used += length
        }
        return cuts
    }

    /// Lays out `part` around the pictures' present middle, with the same total area. Returns how
    /// much that moves and resizes them.
    private mutating func change(_ indices: [Int], as part: Part) -> CGFloat {
        let area = indices.reduce(0) { $0 + rects[$1].width * rects[$1].height }
        var width = (area / part.slope).squareRoot()
        for _ in 0..<5 {
            part.place(at: .zero, width: width, in: &layout)
            if indices.contains(where: { layout[$0].size.width < 1 }) {
                width *= 1.5
            } else {
                width *= (area / indices.reduce(0) { $0 + layout[$1].width * layout[$1].height }).squareRoot()
            }
        }
        part.place(at: .zero, width: width, in: &layout)

        let count = CGFloat(indices.count)
        let dx = indices.reduce(0) { $0 + rects[$1].midX - layout[$1].midX } / count
        let dy = indices.reduce(0) { $0 + rects[$1].midY - layout[$1].midY } / count
        var change: CGFloat = 0
        for index in indices {
            guard layout[index].size.width >= 8 else { return .infinity }
            layout[index] = layout[index].offsetBy(dx: dx, dy: dy)
            let moved = hypot(layout[index].midX - rects[index].midX, layout[index].midY - rects[index].midY)
            let resized = log(layout[index].width / rects[index].width)
            change += moved / typicalSize + 4 * resized * resized
        }
        return change
    }
}
