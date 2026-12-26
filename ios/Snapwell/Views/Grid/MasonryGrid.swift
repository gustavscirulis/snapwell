import SwiftUI

struct MasonryGrid: View {
    let items: [MediaItem]
    var spaces: [Space] = []
    let availableWidth: CGFloat
    let detailHost: DetailHost
    var selectedItemId: String?
    var onItemSelected: ((MediaItem, CGRect, UIImage?) -> Void)?
    var onRetryAnalysis: ((MediaItem) -> Void)?
    var onShareItem: ((MediaItem) -> Void)?
    var onDeleteItem: ((MediaItem) -> Void)?
    var onAssignToSpace: ((String, String?) -> Void)?

    @Environment(AppState.self) private var appState
    static let spacing: CGFloat = 8
    private var spacing: CGFloat { Self.spacing }

    var body: some View {
        let columnCount = appState.gridColumns.columns(availableWidth: availableWidth, spacing: spacing)
        let columnWidth = MasonryLayout.columnWidth(columns: columnCount, width: availableWidth, spacing: spacing)
        let columns = MasonryLayout.distribute(
            items,
            columns: columnCount,
            columnWidth: columnWidth,
            spacing: spacing
        )

        HStack(alignment: .top, spacing: spacing) {
            ForEach(columns) { column in
                LazyVStack(spacing: spacing) {
                    ForEach(column.items) { item in
                        // Give the lazy stack one child per item, as on Mac. A top-level conditional
                        // makes deep scroll offsets require evaluating the entire column.
                        // The delete path keeps the model alive across the removal animation, so
                        // a cell can be re-evaluated against invalidated backing data.
                        VStack(spacing: 0) {
                            if !item.isRemoved {
                                GridItemView(
                                    item: item,
                                    width: columnWidth,
                                    detailHost: detailHost,
                                    isSelected: selectedItemId == item.id,
                                    onSelect: onItemSelected,
                                    onRetryAnalysis: onRetryAnalysis.map { callback in
                                        { callback(item) }
                                    },
                                    onShare: onShareItem.map { callback in
                                        { callback(item) }
                                    },
                                    onDelete: onDeleteItem.map { callback in
                                        { callback(item) }
                                    },
                                    onAssignToSpace: onAssignToSpace
                                )
                            }
                        }
                    }
                }
            }
        }
        .environment(\.gridSpaces, spaces)
    }
}
