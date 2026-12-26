import SwiftUI

struct SpaceDetailView<AddMenu: View>: View {
    let spaceId: String
    let spaces: [Space]
    let allItems: [MediaItem]
    let selectedItemId: String?
    let showOverlay: Bool
    let setActiveSpaceId: (String?) -> Void
    let onItemSelected: (MediaItem, CGRect, UIImage?) -> Void
    let onRetryAnalysis: (MediaItem) -> Void
    let onShareItem: (MediaItem) -> Void
    let onDeleteItem: (MediaItem) -> Void
    let onAssignToSpace: (String, String?) -> Void
    let addImagesMenu: AddMenu

    /// Not observed, because it changes with every step of scrolling.
    private final class GridPlace {
        var top: CGFloat?
        /// Where the grid starts when it isn't scrolled.
        var restingTop: CGFloat?
        var width: CGFloat = 0
        private var appeared = Date.distantPast

        func update(top: CGFloat, width: CGFloat) {
            if width != self.width { appeared = .now }
            self.top = top
            self.width = width
            // Nobody has scrolled yet, but the title may still be taking its place.
            if appeared.timeIntervalSinceNow > -0.6 { restingTop = top }
        }
    }

    @Environment(AppState.self) private var appState
    @Environment(\.displayScale) private var displayScale
    @State private var canvasStore = SpaceCanvasStore.shared
    @State private var canvasToolbar = CanvasToolbarState()
    @State private var gridPlace = GridPlace()
    @State private var isLeavingCanvas = false
    @State private var entersFromGrid = false

    private var showsCanvas: Bool { !spaceItems.isEmpty && canvasStore.showsCanvas(spaceId) }

    private var space: Space? {
        spaces.first { $0.id == spaceId }
    }

    private var spaceItems: [MediaItem] {
        allItems.filter { $0.belongs(to: spaceId) }
    }

    var body: some View {
        GeometryReader { geo in
            let gridWidth = geo.size.width - 24

            ZStack {
                Color.snapBackground
                    .ignoresSafeArea()

                if spaceItems.isEmpty {
                    PlaceholderView(icon: "folder", title: "No items in this space", subtitle: "Add items from the All tab")
                } else {
                    // Under the canvas while pictures glide back to it, so that it's there when they land.
                    if !showsCanvas {
                        ScrollView {
                            MasonryGrid(
                                items: spaceItems,
                                spaces: spaces,
                                availableWidth: gridWidth,
                                detailHost: .space(spaceId),
                                selectedItemId: showOverlay ? selectedItemId : nil,
                                onItemSelected: onItemSelected,
                                onRetryAnalysis: onRetryAnalysis,
                                onShareItem: onShareItem,
                                onDeleteItem: onDeleteItem,
                                onAssignToSpace: onAssignToSpace
                            )
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top in
                                gridPlace.update(top: top, width: gridWidth)
                            }
                            .padding(.horizontal, 12)
                            .padding(.bottom, 70)
                        }
                        .modifier(DetailGridViewportReporter(host: .space(spaceId)))
                    }
                    if showsCanvas || isLeavingCanvas { canvas(geo, gridWidth: gridWidth) }
                }
            }
        }
        .navigationTitle(space?.name ?? "Space")
        .navigationBarTitleDisplayMode(showsCanvas ? .inline : .large)
        .toolbar {
            if showsCanvas, canvasToolbar.isAvailable {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let history = appState.canvasHistory[spaceId] ?? CanvasHistory()
                    if !history.undoSteps.isEmpty || !history.redoSteps.isEmpty {
                        Menu {
                            Button("Undo", systemImage: "arrow.uturn.backward") { changeHistory { $0.undo($1) } }
                                .disabled(history.undoSteps.isEmpty)
                            Button("Redo", systemImage: "arrow.uturn.forward") { changeHistory { $0.redo($1) } }
                                .disabled(history.redoSteps.isEmpty)
                        } label: {
                            Label("Undo", systemImage: "arrow.uturn.backward")
                        } primaryAction: {
                            changeHistory { $0.undo($1) }
                        }
                    }
                    Button("Tidy Up", systemImage: "rectangle.3.group") { canvasToolbar.requested = .tidyUp }
                }
            }
            if !spaceItems.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(
                        showsCanvas ? "Grid" : "Canvas",
                        systemImage: showsCanvas ? "square.grid.2x2" : "rectangle.on.rectangle.angled",
                        action: switchView
                    )
                    .disabled(isLeavingCanvas)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                addImagesMenu
            }
        }
        .onAppear { setActiveSpaceId(spaceId) }
        .onDisappear { setActiveSpaceId(nil) }
    }

    private func switchView() {
        let shows = !showsCanvas
        entersFromGrid = shows
        isLeavingCanvas = !shows
        canvasStore.setShowsCanvas(shows, for: spaceId)
    }

    private func changeHistory(_ change: (inout CanvasHistory, (CanvasPlacements) -> CanvasPlacements) -> Void) {
        var history = appState.canvasHistory[spaceId] ?? CanvasHistory()
        withAnimation(CanvasMotion.rearrange(reduced: UIAccessibility.isReduceMotionEnabled)) {
            change(&history) { canvasStore.apply($0, to: spaceId) }
        }
        appState.canvasHistory[spaceId] = history
    }

    private func gridColumns(_ width: CGFloat) -> Int {
        appState.gridColumns.columns(availableWidth: width, spacing: MasonryGrid.spacing)
    }

    private func canvas(_ geo: GeometryProxy, gridWidth: CGFloat) -> some View {
        let columns = gridColumns(gridWidth)
        let columnWidth = MasonryLayout.columnWidth(columns: columns, width: gridWidth, spacing: MasonryGrid.spacing)
        return SpaceCanvasView(
            spaceId: spaceId,
            items: spaceItems,
            spaces: spaces,
            insets: geo.safeAreaInsets,
            toolbar: canvasToolbar,
            gridFrames: {
                // On the way back the grid is a new one, scrolled to its top.
                let top = isLeavingCanvas ? gridPlace.restingTop : entersFromGrid ? gridPlace.top : nil
                guard let top, gridPlace.width == gridWidth else { return nil }
                return MasonryLayout.frames(
                    of: spaceItems, columns: columns, width: gridWidth, spacing: MasonryGrid.spacing
                ).mapValues { $0.offsetBy(dx: geo.safeAreaInsets.leading + 12, dy: top) }
            },
            gridPixelWidth: columnWidth * displayScale,
            isLeaving: isLeavingCanvas,
            onLeft: { withAnimation(.easeOut(duration: 0.2)) { isLeavingCanvas = false } },
            onItemSelected: onItemSelected,
            onRetryAnalysis: onRetryAnalysis,
            onShareItem: onShareItem,
            onDeleteItem: onDeleteItem,
            onAssignToSpace: onAssignToSpace
        )
        .transition(.opacity)
        .zIndex(1)
    }
}
