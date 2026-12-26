import CoreGraphics
import SwiftUI

extension EnvironmentValues {
    /// Passed through the environment rather than as a stored property on `GridItemView`, so the
    /// array does not become part of every cell's equality comparison.
    @Entry var gridSpaces: [Space] = []
}

/// One masonry column. `Identifiable` so `ForEach` diffs on identity rather than a
/// non-constant `Range<Int>`, which SwiftUI does not support.
struct MasonryColumn: Identifiable {
    let id: Int
    var items: [MediaItem] = []
}

@MainActor
enum MasonryLayout {
    static let spacing: CGFloat = 16
    static let horizontalPadding: CGFloat = 24
    static let verticalPadding: CGFloat = 24

    static func columns(preferred: Int, width: CGFloat) -> (count: Int, width: CGFloat) {
        let availableWidth = width - horizontalPadding * 2
        let count = GridColumnPreferences.effectiveColumns(
            preferred: preferred, availableWidth: availableWidth, minimumItemWidth: 120, spacing: spacing
        )
        return (count, max(1, (availableWidth - spacing * CGFloat(count - 1)) / CGFloat(count)))
    }

    /// Where the grid shows each item when it's scrolled to the top.
    static func frames(of items: [MediaItem], preferredColumnCount: Int, width: CGFloat) -> [String: CGRect] {
        let (count, columnWidth) = columns(preferred: preferredColumnCount, width: width)
        var frames: [String: CGRect] = [:]
        for column in distribute(items, columns: count, columnWidth: columnWidth, spacing: spacing) {
            let x = horizontalPadding + CGFloat(column.id) * (columnWidth + spacing)
            var y = verticalPadding
            for item in column.items {
                let height = columnWidth / item.gridAspectRatio
                frames[item.id] = CGRect(x: x, y: y, width: columnWidth, height: height)
                y += height + spacing
            }
        }
        return frames
    }

    /// Shortest-column-first packing. Heights are in points, matching `GridItemView.height`.
    static func columnAssignments(itemHeights: [CGFloat], columns: Int, spacing: CGFloat) -> [Int] {
        let count = max(1, columns)
        var heights = [CGFloat](repeating: 0, count: count)
        var result: [Int] = []
        result.reserveCapacity(itemHeights.count)

        for height in itemHeights {
            var shortest = 0
            if count > 1 {
                for column in 1..<count where heights[column] < heights[shortest] {
                    shortest = column
                }
            }
            result.append(shortest)
            heights[shortest] += max(0, height) + spacing
        }

        return result
    }

    static func distribute(
        _ items: [MediaItem],
        columns: Int,
        columnWidth: CGFloat,
        spacing: CGFloat
    ) -> [MasonryColumn] {
        let live = items.filter { !$0.isDeleted }
        let assignments = columnAssignments(
            itemHeights: live.map { columnWidth / $0.gridAspectRatio },
            columns: columns,
            spacing: spacing
        )

        var result = (0..<max(1, columns)).map { MasonryColumn(id: $0) }
        for (item, column) in zip(live, assignments) {
            result[column].items.append(item)
        }
        return result
    }

    /// Order-sensitive fingerprint of an item list, used by `GridItemView.==` to invalidate
    /// cells whose captured closures have gone stale.
    static func fingerprint(_ ids: some Sequence<String>) -> Int {
        var hasher = Hasher()
        for id in ids { hasher.combine(id) }
        return hasher.finalize()
    }
}
