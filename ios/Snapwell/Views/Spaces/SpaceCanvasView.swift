import SwiftUI

/// A Space shown as a board, where pictures can be moved and resized freely. The layout is the
/// one people see on their Mac.
struct SpaceCanvasView: View {
    let spaceId: String
    let items: [MediaItem]
    let spaces: [Space]
    /// The parts of the screen under bars. The canvas itself reaches behind them.
    let insets: EdgeInsets
    /// Where the grid shows the pictures, or nil when they shouldn't glide from or to it. Measured from
    /// the left of the canvas and the top of the screen.
    let gridFrames: () -> [String: CGRect]?
    let gridPixelWidth: CGFloat
    /// Pictures glide back to the grid, and `onLeft` is called when they are there.
    let isLeaving: Bool
    let onLeft: () -> Void
    let onItemSelected: (MediaItem, CGRect, UIImage?) -> Void
    let onRetryAnalysis: (MediaItem) -> Void
    let onShareItem: (MediaItem) -> Void
    let onDeleteItem: (MediaItem) -> Void
    let onAssignToSpace: (String, String?) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = SpaceCanvasStore.shared
    @State private var camera = CanvasCamera(margin: CGSize(width: 16, height: 16))
    @State private var interaction = CanvasInteraction()
    @State private var globalFrame: CGRect = .zero
    @State private var hasOpened = false
    /// Where the grid shows the pictures, while they glide from or to it.
    @State private var gridRects: [String: CGRect]?
    @State private var isGliding = false

    private var liveItems: [MediaItem] { items.filter { !$0.isRemoved } }

    /// Newest first, as on the Mac, so that a first layout is the same on every device.
    private var shapes: [CanvasItemShape] {
        liveItems
            .sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt }
            .map { CanvasItemShape(id: $0.id, aspectRatio: $0.gridAspectRatio) }
    }

    private var placements: CanvasPlacements { store.layouts[spaceId] ?? [:] }

    private var openItemId: String? {
        appState.showOverlay && appState.detailHost == .space(spaceId) ? appState.selectedItemId : nil
    }

    private var showsControls: Bool { !isLeaving && !isGliding && store.state(of: spaceId) == .ready }

    var body: some View {
        let shapes = shapes
        ZStack {
            Color.snapBackground
            switch store.state(of: spaceId) {
            case .ready:
                board(shapes: shapes)
            case .notLoaded:
                Color.clear
            case .waitingForICloud:
                ContentUnavailableView {
                    Label("Getting this canvas from iCloud", systemImage: "icloud.and.arrow.down")
                } description: {
                    Text("It opens as soon as it has downloaded.")
                }
            case .unreadable:
                ContentUnavailableView(
                    "This canvas can’t be opened", systemImage: "exclamationmark.triangle",
                    description: Text("Your items are safe. You can still see them in the grid.")
                )
            }
        }
        .ignoresSafeArea()
        .onAppear {
            store.load(spaceId)
            store.place(shapes, in: spaceId)
            removeMissingItemsFromUse()
            openIfReady()
        }
        .onDisappear { if appState.canvasSelection != nil { appState.canvasSelection = nil } }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                // Also shows what another device changes while the canvas is open.
                if store.hasChanged(spaceId) { reload() }
            }
        }
        .onChange(of: shapes) { _, newShapes in
            removeMissingItemsFromUse()
            withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) {
                let wasFitted = camera.isFitted
                store.place(newShapes, in: spaceId)
                updateBounds()
                if wasFitted { camera.fit() }
            }
        }
        .onChange(of: placements) { updateBounds() }
        .onChange(of: isLeaving) { _, leaving in
            if leaving { leave() }
        }
        .onChange(of: openItemId) { updateDetailTarget() }
    }

    // MARK: - Board

    private func board(shapes: [CanvasItemShape]) -> some View {
        let placements = placements
        let rects = CanvasGeometry.rects(placements, shapes: shapes)
        let leans = CanvasGeometry.leans(rects, order: placements.mapValues(\.z))
        let selectedId = appState.canvasSelection
        let openItemId = openItemId
        let items = liveItems

        return Color.clear
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(items) { item in
                        let id = item.id
                        if let rect = gridRects?[id] ?? rects[id] {
                            CanvasItemView(
                                item: CanvasPicture(item),
                                rect: rect,
                                lean: gridRects == nil && selectedId != id ? leans[id] ?? 0 : 0,
                                isSelected: selectedId == id,
                                isHidden: openItemId == id,
                                hasShadow: items.count <= 60,
                                gridPixelWidth: gridPixelWidth,
                                camera: camera,
                                interaction: interaction,
                                onOpen: { open(id) },
                                onResize: { factor in resize(id, by: factor) },
                                otherActions: { accessibilityActions(for: item) }
                            )
                            .transition(.opacity)
                            // The selected picture comes forward, as on the Mac.
                            .zIndex(Double(placements[id]?.z ?? 0) + (selectedId == id ? 1_000_000 : 0))
                        }
                    }
                    if gridRects == nil, openItemId == nil, let selectedId, let rect = rects[selectedId] {
                        CanvasResizeHandle(id: selectedId, rect: rect, camera: camera, interaction: interaction)
                            .zIndex(3_000_000)
                            .transition(.opacity)
                    }
                }
                .modifier(CanvasCameraEffect(camera: camera))
                .allowsHitTesting(false)
            }
            .overlay { CanvasTouchReader(isEnabled: !isLeaving && !isGliding && openItemId == nil, actions: touchActions) }
            .overlay(alignment: .top) { topFade }
            .overlay(alignment: .bottom) { controls }
            .opacity(hasOpened ? 1 : 0)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                globalFrame = frame
                resizeCamera()
                updateDetailTarget()
            }
            .onChange(of: insets) { resizeCamera() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Canvas")
            .accessibilityIdentifier("space-canvas")
    }

    /// Pictures fade out under the title, as in a scroll view. The system only does that for scroll views.
    @ViewBuilder
    private var topFade: some View {
        if #available(iOS 26, *), !isLeaving, gridRects == nil {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color.snapBackground.opacity(0.6))
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0), .init(color: .black.opacity(0.85), location: 0.55),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                .frame(height: insets.top + 16)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    /// At the bottom, so that the bar at the top is the same as over the grid.
    private var controls: some View {
        ZStack {
            CanvasHistoryButtons(
                history: appState.canvasHistory[spaceId] ?? CanvasHistory(), isAvailable: showsControls,
                onChange: changeHistory
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsControls {
                Button(action: tidyUp) { CanvasFloatingLabel(title: "Tidy Up") }
                    .modifier(CanvasFloatingButtonStyle(shape: .capsule))
                    .transition(.opacity)
            }
            CanvasShowAllButton(camera: camera, isAvailable: showsControls, action: showAll)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        // Larger text would push the buttons into each other.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .animation(.easeOut(duration: 0.2), value: showsControls)
        .padding(.leading, insets.leading + 16)
        .padding(.trailing, insets.trailing + 16)
        .padding(.bottom, insets.bottom + 12)
    }

    private func showAll() {
        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) { camera.fit() }
    }

    // MARK: - Opening and leaving

    private func resizeCamera() {
        // The bars change size on the way back to the grid, and the pictures shouldn't follow.
        guard !isLeaving else { return }
        // A fitted canvas stays clear of the buttons at the bottom.
        var clear = insets
        clear.bottom += 56
        camera.resize(to: globalFrame.size, insets: clear)
        // The title shrinks when the canvas opens. The pictures wait in their grid places.
        if gridRects != nil, !isGliding { gridRects = currentGridRects() }
        openIfReady()
    }

    /// Shows the board once both the layout and the screen size are known.
    private func openIfReady() {
        updateBounds()
        guard !hasOpened, store.state(of: spaceId) == .ready, camera.viewSize.width > 0 else { return }
        camera.fit()
        guard !reduceMotion, let rects = currentGridRects() else {
            withAnimation(.easeOut(duration: 0.15)) { hasOpened = true }
            return
        }
        gridRects = rects
        hasOpened = true
        // The pictures have to be drawn in their grid places before they can leave them.
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            isGliding = true
            withAnimation(CanvasMotion.rearrange(reduced: false), completionCriteria: .logicallyComplete) {
                gridRects = nil
            } completion: {
                isGliding = false
            }
        }
    }

    private func leave() {
        appState.canvasSelection = nil
        guard hasOpened, !reduceMotion, let rects = currentGridRects() else {
            onLeft()
            return
        }
        withAnimation(CanvasMotion.rearrange(reduced: false), completionCriteria: .logicallyComplete) {
            gridRects = rects
        } completion: {
            onLeft()
        }
    }

    private func currentGridRects() -> [String: CGRect]? {
        gridFrames()?.mapValues { camera.toCanvas($0.offsetBy(dx: 0, dy: -globalFrame.minY)) }
    }

    private func reload() {
        guard interaction.heldIds.isEmpty, interaction.resizingId == nil, !isGliding, !isLeaving else { return }
        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) {
            store.load(spaceId)
            store.place(shapes, in: spaceId)
        }
        openIfReady()
    }

    private func updateBounds() {
        let rects = CanvasGeometry.rects(placements, shapes: shapes)
        camera.setContentBounds(CanvasGeometry.bounds(rects.values) ?? .null)
    }

    /// An item that was deleted or left the Space must not be moved unseen later.
    private func removeMissingItemsFromUse() {
        let present = Set(liveItems.map(\.id))
        if let selected = appState.canvasSelection, !present.contains(selected) { appState.canvasSelection = nil }
        if !interaction.heldIds.isSubset(of: present) || interaction.resizingId.map(present.contains) == false {
            cancelInteraction()
        }
    }

    private func cancelInteraction() {
        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) { interaction.cancel() }
    }

    // MARK: - Touches

    private var touchActions: CanvasTouchActions {
        CanvasTouchActions(
            picture: picture(at:),
            isSelected: { $0 == appState.canvasSelection },
            resizeHandle: resizeHandle(at:),
            tap: { point in
                let id = picture(at: point)
                if id == nil, resizeHandle(at: point) != nil { return }
                if let id, id == appState.canvasSelection {
                    open(id)
                } else if id != appState.canvasSelection {
                    appState.canvasSelection = id
                }
            },
            beginDrag: { drag, point in
                switch drag {
                case .move(let id): beginMoving(id, at: point)
                case .resize(let id): beginResizing(id, at: point)
                }
            },
            drag: { drag, point, velocity in
                switch drag {
                case .move: move(to: point, velocity: velocity)
                case .resize: resize(to: point)
                }
            },
            endDrag: { drag, velocity in
                switch drag {
                case .move: drop(velocity: velocity)
                case .resize(let id): finishResizing(id)
                }
            },
            cancelDrag: cancelInteraction,
            pan: { camera.pan(by: $0) },
            zoom: { factor, point in camera.zoom(by: factor, at: point) },
            isFitted: { camera.isFitted },
            menu: menu(for:),
            preview: { id in
                guard let item = item(id), let placement = placements[id] else { return nil }
                let rect = placement.rect(aspectRatio: item.gridAspectRatio)
                return (
                    CanvasPicture(item).cachedImage(gridPixelWidth: gridPixelWidth), camera.toView(rect),
                    CanvasGeometry.cornerRadius(width: rect.width) * camera.zoom
                )
            }
        )
    }

    private func item(_ id: String) -> MediaItem? { liveItems.first { $0.id == id } }

    private func picture(at point: CGPoint) -> String? {
        var order = placements.mapValues(\.z)
        if let selected = appState.canvasSelection { order[selected] = .max }
        return CanvasGeometry.hovered(
            at: camera.toCanvas(point), rects: CanvasGeometry.rects(placements, shapes: shapes), order: order,
            current: nil, margin: 6 / camera.zoom
        )
    }

    private func resizeHandle(at point: CGPoint) -> String? {
        guard let id = appState.canvasSelection else { return nil }
        var rects = CanvasGeometry.rects(placements, shapes: shapes)
        guard let rect = rects.removeValue(forKey: id) else { return nil }
        return CanvasGeometry.isOnResizeHandle(
            point, picture: camera.toView(rect), neighbours: rects.values.map(camera.toView)
        ) ? id : nil
    }

    // MARK: - Moving

    private func beginMoving(_ id: String, at point: CGPoint) {
        guard gridRects == nil, placements[id] != nil else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        appState.canvasSelection = id
        interaction.grabPoint = camera.toCanvas(point)
        interaction.translation = .zero
        interaction.anchorId = id
        interaction.heldIds = [id]
    }

    private func move(to location: CGPoint, velocity: CGSize) {
        guard !interaction.heldIds.isEmpty else { return }
        // From the picture's point under the finger, so that a canvas that moves along near an
        // edge doesn't make it slip.
        let point = camera.toCanvas(location)
        interaction.translation = CGSize(
            width: point.x - interaction.grabPoint.x, height: point.y - interaction.grabPoint.y
        )
        swing(with: velocity.width)
    }

    /// The picture tips a little in the direction it's pulled, and hangs straight when it stops.
    private func swing(with velocity: CGFloat) {
        guard !reduceMotion else { return }
        withAnimation(CanvasMotion.swing) { interaction.swing = min(3, max(-3, Double(velocity) / 500)) }
        interaction.swingReset?.cancel()
        interaction.swingReset = Task {
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else { return }
            withAnimation(CanvasMotion.swing) { interaction.swing = 0 }
        }
    }

    private func drop(velocity: CGSize) {
        guard !interaction.heldIds.isEmpty else { return }
        let changes = CanvasGeometry.moved(
            interaction.heldIds, in: placements, shapes: shapes,
            by: CanvasGeometry.landing(interaction.translation, velocity: reduceMotion ? .zero : velocity, zoom: camera.zoom),
            settlingWithin: CanvasGeometry.settleDistance / camera.zoom
        )
        interaction.swingReset?.cancel()
        withAnimation(CanvasMotion.swing) { interaction.swing = 0 }
        withAnimation(CanvasMotion.drop(thrown: CanvasGeometry.isThrown(velocity), reduced: reduceMotion)) {
            interaction.heldIds = []
            interaction.anchorId = nil
            interaction.translation = .zero
            commit(changes)
        }
    }

    // MARK: - Resizing

    private func beginResizing(_ id: String, at point: CGPoint) {
        guard gridRects == nil, let rect = CanvasGeometry.rects(placements, shapes: shapes)[id] else { return }
        interaction.restingRect = rect
        interaction.grabPoint = camera.toCanvas(point)
        interaction.resizedRect = rect
        interaction.resizingId = id
    }

    private func resize(to location: CGPoint) {
        guard interaction.resizingId != nil else { return }
        let point = camera.toCanvas(location)
        let width = CanvasGeometry.resizedWidth(
            interaction.restingRect, corner: .bottomTrailing,
            by: CGSize(width: point.x - interaction.grabPoint.x, height: point.y - interaction.grabPoint.y)
        )
        interaction.resizedRect = CanvasGeometry.resized(interaction.restingRect, corner: .bottomTrailing, width: width)
    }

    private func finishResizing(_ id: String) {
        guard interaction.resizingId == id else { return }
        let others = CanvasGeometry.rects(placements, shapes: shapes).filter { $0.key != id }.map(\.value)
        let width = CanvasGeometry.settledWidth(
            interaction.resizedRect, corner: .bottomTrailing, among: others,
            within: CanvasGeometry.settleDistance / camera.zoom
        )
        let final = CanvasGeometry.resized(interaction.restingRect, corner: .bottomTrailing, width: width)
        withAnimation(CanvasMotion.drop(thrown: false, reduced: reduceMotion)) {
            interaction.resizingId = nil
            if final != interaction.restingRect { commit([id: placement(of: id, in: final)]) }
        }
    }

    private func resize(_ id: String, by factor: CGFloat) {
        guard let rect = CanvasGeometry.rects(placements, shapes: shapes)[id] else { return }
        let scale = max(CanvasGeometry.minimumWidth, rect.width * factor) / rect.width
        let resized = rect.insetBy(dx: rect.width * (1 - scale) / 2, dy: rect.height * (1 - scale) / 2)
        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) { commit([id: placement(of: id, in: resized)]) }
    }

    private func placement(of id: String, in rect: CGRect) -> CanvasPlacement {
        CanvasPlacement(x: rect.minX, y: rect.minY, width: rect.width, z: placements[id]?.z ?? 0)
    }

    /// What dragging and the menu do, for people who can't use them.
    private func accessibilityActions(for item: MediaItem) -> [CanvasAccessibilityAction] {
        guard !item.isRemoved else { return [] }
        let id = item.id
        let itemSpaces = Set(item.spaces.map(\.id))
        func move(_ name: String, _ dx: Double, _ dy: Double) -> CanvasAccessibilityAction {
            CanvasAccessibilityAction(name: name) {
                guard var placement = placements[id] else { return }
                placement.x += dx
                placement.y += dy
                withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) { commit([id: placement]) }
            }
        }
        func action(_ name: String, _ run: @escaping (MediaItem) -> Void) -> CanvasAccessibilityAction {
            CanvasAccessibilityAction(name: name) { if let item = self.item(id) { run(item) } }
        }
        var spaceActions = spaces.map { space in
            let spaceId = space.id
            return action(itemSpaces.contains(spaceId) ? "Remove from \(space.name)" : "Add to \(space.name)") { _ in
                onAssignToSpace(id, spaceId)
            }
        }
        if !itemSpaces.isEmpty {
            spaceActions.append(action("Remove from All Spaces") { _ in onAssignToSpace(id, nil) })
        }
        return [
            move("Move Left", -80, 0), move("Move Right", 80, 0), move("Move Up", 0, -80), move("Move Down", 0, 80),
            action("Share", onShareItem), action("Redo Analysis", onRetryAnalysis),
        ] + spaceActions + [action("Delete", onDeleteItem)]
    }

    // MARK: - Changes

    private func commit(_ changes: CanvasPlacements) {
        appState.canvasHistory[spaceId, default: CanvasHistory()].add(store.apply(changes, to: spaceId))
    }

    private func changeHistory(_ change: (inout CanvasHistory, (CanvasPlacements) -> CanvasPlacements) -> Void) {
        var history = appState.canvasHistory[spaceId] ?? CanvasHistory()
        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) {
            change(&history) { store.apply($0, to: spaceId) }
        }
        appState.canvasHistory[spaceId] = history
    }

    private func tidyUp() {
        let changes = CanvasGeometry.tidyChanges(placements, shapes: shapes)
        appState.canvasSelection = nil
        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) {
            commit(changes)
            updateBounds()
            camera.fit()
        }
    }

    // MARK: - Opening a picture

    private func screenFrame(of id: String) -> CGRect? {
        guard let item = item(id), let placement = placements[id] else { return nil }
        return camera.toView(placement.rect(aspectRatio: item.gridAspectRatio))
            .offsetBy(dx: globalFrame.minX, dy: globalFrame.minY)
    }

    private func open(_ id: String) {
        guard !appState.showOverlay, let item = item(id), let frame = screenFrame(of: id) else { return }
        appState.canvasSelection = nil
        onItemSelected(item, frame, CanvasPicture(item).cachedImage(gridPixelWidth: gridPixelWidth))
        updateDetailTarget()
    }

    /// The picture flies back to its place, unless that place is mostly out of sight.
    private func updateDetailTarget() {
        guard let id = openItemId else { return }
        let visible = CGRect(
            x: globalFrame.minX, y: globalFrame.minY + insets.top,
            width: globalFrame.width, height: globalFrame.height - insets.top - insets.bottom
        )
        let target = screenFrame(of: id).flatMap {
            DetailGridTarget.visible(itemID: id, host: .space(spaceId), frame: $0, viewport: visible)
        }
        if appState.detailGridTarget != target { appState.detailGridTarget = target }
    }

    // MARK: - Menu

    /// The same actions as in the grid.
    private func menu(for id: String) -> UIMenu? {
        guard let item = item(id) else { return nil }
        func action(_ title: String, _ symbol: String?, attributes: UIMenuElement.Attributes = [], _ run: @escaping (MediaItem) -> Void) -> UIAction {
            UIAction(title: title, image: symbol.flatMap { UIImage(systemName: $0) }, attributes: attributes) { _ in
                // The item can be gone by the time someone chooses.
                if let item = self.item(id) { run(item) }
            }
        }
        var spaceActions: [UIMenuElement] = spaces.map { space in
            let spaceId = space.id
            let assign = action(space.name, nil) { _ in onAssignToSpace(id, spaceId) }
            assign.state = item.belongs(to: spaceId) ? .on : .off
            return assign
        }
        if !item.spaces.isEmpty {
            spaceActions.append(UIMenu(options: .displayInline, children: [
                action("Remove from All Spaces", "folder.badge.minus") { _ in onAssignToSpace(id, nil) },
            ]))
        }
        return UIMenu(children: [
            action("Share...", "square.and.arrow.up", onShareItem),
            action("Redo Analysis", "arrow.clockwise", onRetryAnalysis),
            UIMenu(title: "Update Spaces", image: UIImage(systemName: "folder.badge.plus"), children: spaceActions),
            UIMenu(options: .displayInline, children: [
                action("Delete", "trash", attributes: .destructive, onDeleteItem),
            ]),
        ])
    }
}

// MARK: - Items

/// Puts a card in its place, and follows the finger while it's moved or resized.
private struct CanvasItemView: View {
    let item: CanvasPicture
    let rect: CGRect
    let lean: Double
    let isSelected: Bool
    let isHidden: Bool
    let hasShadow: Bool
    let gridPixelWidth: CGFloat
    let camera: CanvasCamera
    let interaction: CanvasInteraction
    let onOpen: () -> Void
    let onResize: (CGFloat) -> Void
    let otherActions: () -> [CanvasAccessibilityAction]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isHeld = interaction.heldIds.contains(item.id)
        let rect = interaction.resizingId == item.id ? interaction.resizedRect : rect
        let translation = isHeld ? interaction.translation : .zero

        CanvasCardView(
            item: item, size: rect.size, isSelected: isSelected, isHeld: isHeld, isHidden: isHidden,
            hasShadow: hasShadow, gridPixelWidth: gridPixelWidth, camera: camera, frame: rect,
            onOpen: onOpen, onResize: onResize, otherActions: otherActions
        )
        .rotationEffect(.degrees(isHeld ? interaction.swing : reduceMotion ? 0 : lean))
        .offset(x: rect.minX + translation.width, y: rect.minY + translation.height)
    }
}

/// The curved handle at the corner of the selected picture, in front of all pictures.
private struct CanvasResizeHandle: View {
    let id: String
    let rect: CGRect
    let camera: CanvasCamera
    let interaction: CanvasInteraction

    var body: some View {
        let isResizing = interaction.resizingId == id
        let rect = isResizing ? interaction.resizedRect : rect
        CanvasCornerArc(
            corner: .bottomTrailing, cornerRadius: CanvasGeometry.cornerRadius(width: rect.width) * camera.zoom
        )
        .stroke(.white, style: StrokeStyle(lineWidth: isResizing ? 7 : 5, lineCap: .round))
        .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
        .frame(width: 44, height: 44)
        .scaleEffect(1 / camera.zoom)
        .frame(width: 0, height: 0)
        .offset(x: rect.maxX, y: rect.maxY)
        .opacity(interaction.heldIds.isEmpty ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: interaction.heldIds.isEmpty)
        .accessibilityHidden(true)
    }
}

private struct CanvasShowAllButton: View {
    let camera: CanvasCamera
    let isAvailable: Bool
    let action: () -> Void

    var body: some View {
        let isVisible = isAvailable && camera.hidesContent
        ZStack {
            if isVisible {
                button.transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isVisible)
    }

    @ViewBuilder
    private var button: some View {
        Button(action: action) {
            CanvasFloatingLabel(title: "Show All", systemImage: "arrow.down.right.and.arrow.up.left")
        }
        .modifier(CanvasFloatingButtonStyle())
    }
}

/// Undo, with Redo next to it once there is something to redo. Plain buttons, because a menu that also
/// undoes with a tap can miss one.
private struct CanvasHistoryButtons: View {
    let history: CanvasHistory
    let isAvailable: Bool
    let onChange: ((inout CanvasHistory, (CanvasPlacements) -> CanvasPlacements) -> Void) -> Void

    var body: some View {
        let hasRedo = isAvailable && !history.redoSteps.isEmpty
        let hasUndo = isAvailable && !history.undoSteps.isEmpty
        HStack(spacing: 8) {
            // Undo keeps its place while Redo is there, so that Redo doesn't move under a finger.
            if hasUndo || hasRedo {
                Button { onChange { $0.undo($1) } } label: {
                    CanvasFloatingLabel(title: "Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(!hasUndo)
                .transition(.opacity)
            }
            if hasRedo {
                Button { onChange { $0.redo($1) } } label: {
                    CanvasFloatingLabel(title: "Redo", systemImage: "arrow.uturn.forward")
                }
                .transition(.opacity)
            }
        }
        .modifier(CanvasFloatingButtonStyle())
        .animation(.easeOut(duration: 0.2), value: [hasUndo, hasRedo])
    }
}

/// A symbol in a circle, or a title in a capsule.
private struct CanvasFloatingLabel: View {
    let title: String
    var systemImage: String?

    var body: some View {
        if #available(iOS 26, *) {
            label.frame(minWidth: 30, minHeight: 30)
        } else {
            label.frame(minWidth: 44, minHeight: 44).background(.regularMaterial, in: .capsule)
        }
    }

    private var label: some View {
        Group {
            if let systemImage {
                Label(title, systemImage: systemImage).labelStyle(.iconOnly)
            } else {
                Text(title).padding(.horizontal, 8)
            }
        }
        .font(.body.weight(.medium))
    }
}

private struct CanvasFloatingButtonStyle: ViewModifier {
    var shape: ButtonBorderShape = .circle

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glass).buttonBorderShape(shape)
        } else {
            content.buttonStyle(.plain)
        }
    }
}
