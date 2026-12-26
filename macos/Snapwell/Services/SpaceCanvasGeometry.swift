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

    // MARK: - Tidy Up

    /// Neat rows in reading order, at about the size the pictures have now.
    static func tidied(
        _ placements: CanvasPlacements, shapes: [CanvasItemShape], viewAspectRatio: CGFloat
    ) -> CanvasPlacements {
        let placed = shapes.filter { placements[$0.id] != nil }
        let rects = Self.rects(placements, shapes: placed)
        guard let bounds = bounds(rects.values) else { return placements }
        let area = rects.values.reduce(0) { $0 + $1.width * $1.height }
        let ratioSum = placed.reduce(0) { $0 + $1.aspectRatio }
        let rowWidth = (area * max(0.2, viewAspectRatio)).squareRoot() + gap
        let rowCount = max(1, min(placed.count, Int(((ratioSum * area).squareRoot() / rowWidth).rounded())))
        let perRow = ratioSum / CGFloat(rowCount)

        let sorted = placed.sorted {
            let first = rects[$0.id]!.midY, second = rects[$1.id]!.midY
            return first == second ? $0.id < $1.id : first < second
        }
        var rows: [[CanvasItemShape]] = []
        var row: [CanvasItemShape] = []
        var used: CGFloat = 0
        for shape in sorted {
            if !row.isEmpty, rows.count < rowCount - 1, used + shape.aspectRatio / 2 > perRow {
                rows.append(row)
                row = []
                used = 0
            }
            row.append(shape)
            used += shape.aspectRatio
        }
        rows.append(row)

        var result = placements
        var y = bounds.minY
        for row in rows {
            let ordered = row.sorted { rects[$0.id]!.minX < rects[$1.id]!.minX }
            let ratios = ordered.reduce(0) { $0 + $1.aspectRatio }
            let height = max(minimumWidth, rowWidth - gap * CGFloat(ordered.count - 1)) / ratios
            var x = bounds.minX
            for shape in ordered {
                result[shape.id]?.x = x
                result[shape.id]?.y = y
                result[shape.id]?.width = height * shape.aspectRatio
                x += height * shape.aspectRatio + gap
            }
            y += height + gap
        }
        return result
    }
}
