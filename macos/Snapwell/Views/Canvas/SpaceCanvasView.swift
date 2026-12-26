import AppKit
import SwiftUI

enum CanvasMotion {
    static func rearrange(reduced: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.86)
    }

    /// A thrown picture lands with a little life. One that was put down doesn't bounce.
    static func drop(thrown: Bool, reduced: Bool) -> Animation {
        reduced ? .easeOut(duration: 0.15) : .spring(response: 0.38, dampingFraction: thrown ? 0.78 : 0.88)
    }

    static let trail = Animation.spring(response: 0.22, dampingFraction: 0.8)
    static let swing = Animation.spring(response: 0.5, dampingFraction: 0.6)
}

/// Connects the window's toolbar to the open canvas. The buttons live in the window's own toolbar,
/// because one that comes from the canvas would always be placed after the grid and canvas switch.
@Observable
@MainActor
final class CanvasToolbarState {
    enum Action { case tidyUp, showAll }

    var isAvailable = false
    var showsShowAll = false
    /// Set by a button, and cleared by the canvas once it's done.
    var requested: Action?
}

/// The move or resize in progress. Each card reads only what concerns it, so dragging one
/// picture doesn't redraw the others.
@Observable
@MainActor
final class CanvasInteraction {
    var heldIds: Set<String> = []
    /// The held picture under the pointer. The rest of a dragged selection trails behind it.
    var anchorId: String?
    var translation: CGSize = .zero
    var trailingTranslation: CGSize = .zero
    var swing: Double = 0
    var resizingId: String?
    var resizedRect: CGRect = .zero
    var selectionRect: CGRect?
    var hoveredId: String?

    @ObservationIgnored var grabPoint: CGPoint = .zero
    @ObservationIgnored var restingRect: CGRect = .zero
    @ObservationIgnored var selectionBefore: Set<String> = []
    @ObservationIgnored var selectableRects: [String: CGRect] = [:]
    @ObservationIgnored var swingReset: Task<Void, Never>?

    /// Lets go of everything without keeping the change.
    func cancel() {
        swingReset?.cancel()
        heldIds = []
        anchorId = nil
        translation = .zero
        trailingTranslation = .zero
        swing = 0
        resizingId = nil
        selectionRect = nil
        hoveredId = nil
    }
}

/// A Space shown as a board, where pictures can be moved and resized freely.
struct SpaceCanvasView: View {
    let spaceId: String
    let items: [MediaItem]
    let spaces: [Space]
    let preferredColumnCount: Int
    /// Pictures glide from their places in the grid when someone switches to the canvas.
    let entersFromGrid: Bool
    let toolbar: CanvasToolbarState
    /// Pictures glide back to the grid, and `onLeft` is called when they are there.
    let isLeaving: Bool
    let onLeft: () -> Void
    let onSelect: (String, CGRect, NSImage?) -> Void
    let onDelete: (Set<String>) -> Void
    let onChangeSpaceMembership: (Set<String>, SpaceMembershipAction) -> Void
    let onRetryAnalysis: (Set<String>) -> Void
    let onShare: (Set<String>, CGRect) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = SpaceCanvasStore.shared
    @State private var camera = CanvasCamera()
    @State private var interaction = CanvasInteraction()
    @State private var viewFrame: CGRect = .zero
    @State private var globalFrame: CGRect = .zero
    @State private var hasOpened = false
    /// Where the grid shows the pictures, while they glide from or to it.
    @State private var gridRects: [String: CGRect]?
    @State private var lastNudge: (ids: Set<String>, date: Date)?
    @FocusState private var isFocused: Bool
    /// Falls back to false when a gesture ends, and also when the system cancels it.
    @GestureState private var isGestureActive = false

    private static let coordinateSpace = "spaceCanvas"
    private static let settleDistance: CGFloat = 11

    private var liveItems: [MediaItem] { items.filter { !$0.isRemoved } }

    /// Newest first, whatever order the grid is in, so that a first layout is always the same.
    private var shapes: [CanvasItemShape] {
        liveItems
            .sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt }
            .map { CanvasItemShape(id: $0.id, aspectRatio: $0.gridAspectRatio) }
    }

    private var isToolbarAvailable: Bool {
        appState.detailItem == nil && !isLeaving && store.state(of: spaceId) == .ready
    }

    private var placements: CanvasPlacements { store.layouts[spaceId] ?? [:] }

    var body: some View {
        let shapes = shapes
        Group {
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
                    "This canvas can't be opened", systemImage: "exclamationmark.triangle",
                    description: Text("Your items are safe. You can still see them in the grid.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            store.load(spaceId)
            store.place(shapes, in: spaceId)
            removeMissingItemsFromUse()
            openIfReady()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if store.state(of: spaceId) != .ready { reload() }
            }
        }
        .onChange(of: isGestureActive) { _, isActive in
            // A gesture that ended normally has already let go.
            if !isActive, !interaction.heldIds.isEmpty || interaction.resizingId != nil
                || interaction.selectionRect != nil { cancelInteraction() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reload()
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
        .onChange(of: appState.detailItem) { updateDetailTarget() }
        .onChange(of: isToolbarAvailable, initial: true) { _, isAvailable in toolbar.isAvailable = isAvailable }
        .onChange(of: camera.hidesContent, initial: true) { _, hides in toolbar.showsShowAll = hides }
        .onChange(of: toolbar.requested) { _, action in
            guard let action else { return }
            toolbar.requested = nil
            guard isToolbarAvailable else { return }
            switch action {
            case .tidyUp: tidyUp()
            case .showAll: withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) { camera.fit() }
            }
        }
        .focusedSceneValue(\.canvasCamera, appState.detailItem == nil ? camera : nil)
    }

    // MARK: - Board

    private func board(shapes: [CanvasItemShape]) -> some View {
        let placements = placements
        let rects = CanvasGeometry.rects(placements, shapes: shapes)
        let leans = CanvasGeometry.leans(rects, order: placements.mapValues(\.z))
        let selectedIds = appState.selectedIds
        let heldIds = interaction.heldIds
        let single = selectedIds.count == 1 ? selectedIds.first : nil

        return Color.clear
            .contentShape(.rect)
            .gesture(selectionGesture)
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(liveItems) { item in
                        let id = item.id
                        if let rect = gridRects?[id] ?? rects[id] {
                            CanvasItemView(
                                item: CanvasPicture(item),
                                rect: rect,
                                lean: gridRects == nil && !selectedIds.contains(id) ? leans[id] ?? 0 : 0,
                                isSelected: selectedIds.contains(id),
                                isHidden: appState.detailHidesSource && appState.detailItem == id,
                                isDeleting: appState.deleteStage(for: id) > 0,
                                camera: camera,
                                interaction: interaction,
                                onOpen: { open(id) },
                                onResize: { factor in resize(id, by: factor) }
                            )
                            .gesture(moveGesture(id))
                            .simultaneousGesture(TapGesture(count: 2).onEnded { open(id) })
                            .simultaneousGesture(TapGesture().onEnded { select(id) })
                            .contextMenu { contextMenu(for: item) }
                            .transition(.opacity)
                            // The selected picture comes forward, so that its corners can always be reached.
                            .zIndex(
                                Double(placements[id]?.z ?? 0)
                                    + (heldIds.contains(id) ? 2_000_000 : selectedIds.contains(id) ? 1_000_000 : 0)
                            )
                        }
                    }
                    if gridRects == nil, appState.detailItem == nil {
                        CanvasGrabberLayer(
                            rects: rects, leans: leans.filter { !selectedIds.contains($0.key) },
                            camera: camera, interaction: interaction, resizeGesture: resizeGesture
                        )
                        .zIndex(3_000_000)
                    }
                }
                .modifier(CanvasCameraEffect(camera: camera))
            }
            .overlay(alignment: .topLeading) { CanvasSelectionRect(interaction: interaction) }
            .overlay {
                CanvasScrollReader(
                    isSuppressed: appState.detailItem != nil || isLeaving,
                    onPan: { camera.pan(by: $0) },
                    onZoom: { factor, point in camera.zoom(by: factor, at: point) },
                    onSmartZoom: {
                        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) { camera.fit() }
                    }
                )
            }
            .overlay(alignment: .top) { toolbarFade }
            .opacity(hasOpened ? 1 : 0)
            .onContinuousHover(coordinateSpace: .named(Self.coordinateSpace)) { phase in
                switch phase {
                case .active(let point): hover(at: point)
                case .ended: hover(at: nil)
                }
            }
            .coordinateSpace(.named(Self.coordinateSpace))
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(DetailCoordinateSpace.splitViewRoot))
            } action: { frame in
                viewFrame = frame
                appState.detailGridViewport = frame
                camera.resize(to: frame.size)
                openIfReady()
                updateDetailTarget()
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { globalFrame = $0 }
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat], action: nudge)
            .onKeyPress(keys: [.return, .space], phases: .down) { _ in
                guard let single else { return .ignored }
                open(single)
                return .handled
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Canvas")
            .accessibilityIdentifier("space-canvas")
    }

    /// Keeps the title readable when a picture passes under it.
    private var toolbarFade: some View {
        GeometryReader { proxy in
            LinearGradient(
                colors: [Color(nsColor: .windowBackgroundColor).opacity(0.85), .clear],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: proxy.safeAreaInsets.top + 12)
            .offset(y: -proxy.safeAreaInsets.top)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Opening and leaving

    /// Shows the board once both the layout and the window size are known.
    private func openIfReady() {
        updateBounds()
        guard !hasOpened, store.state(of: spaceId) == .ready, camera.viewSize.width > 0 else { return }
        camera.fit()
        isFocused = true
        guard entersFromGrid, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.15)) { hasOpened = true }
            return
        }
        gridRects = currentGridRects(scrolledBy: appState.gridScrollOffset)
        hasOpened = true
        // The pictures have to be drawn in their grid places before they can leave them.
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            withAnimation(CanvasMotion.rearrange(reduced: false)) { gridRects = nil }
        }
    }

    private func leave() {
        guard hasOpened, !reduceMotion else {
            onLeft()
            return
        }
        withAnimation(CanvasMotion.rearrange(reduced: false), completionCriteria: .logicallyComplete) {
            gridRects = currentGridRects(scrolledBy: 0)
        } completion: {
            onLeft()
        }
    }

    private func currentGridRects(scrolledBy offset: CGFloat) -> [String: CGRect] {
        MasonryLayout.frames(of: liveItems, preferredColumnCount: preferredColumnCount, width: camera.viewSize.width)
            .mapValues { camera.toCanvas($0.offsetBy(dx: 0, dy: -offset)) }
    }

    private func reload() {
        guard interaction.heldIds.isEmpty, interaction.resizingId == nil else { return }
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

    // MARK: - Items that leave

    /// An item that was deleted or left the Space must not be deleted or moved unseen later.
    private func removeMissingItemsFromUse() {
        let present = Set(liveItems.map(\.id))
        interaction.selectableRects = interaction.selectableRects.filter { present.contains($0.key) }
        interaction.selectionBefore.formIntersection(present)
        if !appState.selectedIds.isSubset(of: present) { appState.selectedIds.formIntersection(present) }
        if !interaction.heldIds.isSubset(of: present) || interaction.resizingId.map(present.contains) == false {
            cancelInteraction()
        }
    }

    private func cancelInteraction() {
        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) { interaction.cancel() }
    }

    // MARK: - Opening a picture

    private func rootFrame(of id: String) -> CGRect? {
        guard let item = liveItems.first(where: { $0.id == id }), let placement = placements[id] else { return nil }
        return camera.toView(placement.rect(aspectRatio: item.gridAspectRatio))
            .offsetBy(dx: viewFrame.minX, dy: viewFrame.minY)
    }

    private func open(_ id: String) {
        guard appState.detailItem == nil, let frame = rootFrame(of: id) else { return }
        // As in the grid, Delete must act on the open picture, not on the one that opened it.
        appState.clearSelection()
        onSelect(id, frame, ImageCacheService.shared.image(forKey: id))
    }

    /// The picture flies back to its place, unless that place is mostly out of sight.
    private func updateDetailTarget() {
        guard let id = appState.detailItem else { return }
        var target: DetailGridTarget?
        if let frame = rootFrame(of: id) {
            let visible = frame.intersection(viewFrame)
            if !visible.isNull, visible.width * visible.height >= frame.width * frame.height * 0.5 {
                target = DetailGridTarget(itemID: id, frame: frame)
            }
        }
        if appState.detailGridTarget != target { appState.detailGridTarget = target }
    }

    // MARK: - Selecting

    private func select(_ id: String) {
        isFocused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) || flags.contains(.shift) {
            appState.toggleSelection(id)
        } else if appState.selectedIds != [id] {
            appState.selectedIds = [id]
            appState.anchorId = id
        }
    }

    private var selectionGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpace))
            .updating($isGestureActive) { _, isActive, _ in isActive = true }
            .onChanged { value in
                if interaction.selectionRect == nil {
                    guard hypot(value.translation.width, value.translation.height) >= 3 else { return }
                    let flags = NSEvent.modifierFlags
                    interaction.selectionBefore = flags.contains(.shift) || flags.contains(.command)
                        ? appState.selectedIds : []
                    interaction.selectableRects = CanvasGeometry.rects(placements, shapes: shapes)
                }
                let rect = CGRect(
                    x: min(value.startLocation.x, value.location.x), y: min(value.startLocation.y, value.location.y),
                    width: abs(value.translation.width), height: abs(value.translation.height)
                )
                interaction.selectionRect = rect
                let area = camera.toCanvas(rect)
                let touched = interaction.selectableRects.filter { $0.value.intersects(area) }
                let selection = interaction.selectionBefore.union(touched.keys)
                if selection != appState.selectedIds { appState.selectedIds = selection }
            }
            .onEnded { _ in
                isFocused = true
                let flags = NSEvent.modifierFlags
                if interaction.selectionRect == nil, !flags.contains(.shift), !flags.contains(.command) {
                    appState.clearSelection()
                }
                interaction.selectionRect = nil
            }
    }

    // MARK: - Moving

    private func moveGesture(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.coordinateSpace))
            .updating($isGestureActive) { _, isActive, _ in isActive = true }
            .onChanged { value in
                if interaction.heldIds.isEmpty { beginMoving(id, at: value.startLocation) }
                guard interaction.anchorId == id else { return }
                // From the picture's point under the pointer, so that scrolling or zooming
                // meanwhile doesn't make it slip.
                let point = camera.toCanvas(value.location)
                let translation = CGSize(
                    width: point.x - interaction.grabPoint.x, height: point.y - interaction.grabPoint.y
                )
                var tracking = Transaction()
                tracking.tracksVelocity = true
                withTransaction(tracking) { interaction.translation = translation }
                if interaction.heldIds.count > 1 {
                    withAnimation(reduceMotion ? nil : CanvasMotion.trail) {
                        interaction.trailingTranslation = translation
                    }
                }
                swing(with: value.velocity.width)
            }
            .onEnded { value in
                guard interaction.anchorId == id else { return }
                drop(velocity: value.velocity)
            }
    }

    private func beginMoving(_ id: String, at point: CGPoint) {
        guard gridRects == nil, !isLeaving else { return }
        isFocused = true
        lastNudge = nil
        if !appState.selectedIds.contains(id) {
            appState.selectedIds = [id]
            appState.anchorId = id
        }
        interaction.grabPoint = camera.toCanvas(point)
        interaction.translation = .zero
        interaction.trailingTranslation = .zero
        interaction.anchorId = id
        interaction.heldIds = appState.selectedIds.intersection(placements.keys)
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
        let ids = interaction.heldIds
        let isThrown = hypot(velocity.width, velocity.height) > 250
        var delta = interaction.translation
        if isThrown, !reduceMotion {
            // Where a scroll view with a fast deceleration rate would come to rest.
            delta.width += velocity.width * 0.099 / camera.zoom
            delta.height += velocity.height * 0.099 / camera.zoom
        }
        let rects = CanvasGeometry.rects(placements, shapes: shapes)
        let moving = CanvasGeometry.bounds(rects.filter { ids.contains($0.key) }.values)
        if let moved = moving?.offsetBy(dx: delta.width, dy: delta.height) {
            let settled = CanvasGeometry.settle(
                moved, among: rects.filter { !ids.contains($0.key) }.map(\.value),
                within: Self.settleDistance / camera.zoom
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
        interaction.swingReset?.cancel()
        withAnimation(CanvasMotion.swing) { interaction.swing = 0 }
        withAnimation(CanvasMotion.drop(thrown: isThrown, reduced: reduceMotion)) {
            interaction.heldIds = []
            interaction.anchorId = nil
            interaction.translation = .zero
            interaction.trailingTranslation = .zero
            commit(changes)
        }
    }

    private func nudge(_ press: KeyPress) -> KeyPress.Result {
        let ids = appState.selectedIds.intersection(placements.keys)
        guard !ids.isEmpty, interaction.heldIds.isEmpty else { return .ignored }
        let step: Double = press.modifiers.contains(.shift) ? 40 : 8
        let (dx, dy): (Double, Double) = switch press.key {
        case .leftArrow: (-step, 0)
        case .rightArrow: (step, 0)
        case .upArrow: (0, -step)
        default: (0, step)
        }
        var changes = placements.filter { ids.contains($0.key) }
        for id in changes.keys {
            changes[id]?.x += dx
            changes[id]?.y += dy
        }
        // One Undo takes back a run of presses.
        let continues = appState.redoStack.isEmpty
            && lastNudge.map { $0.ids == ids && $0.date.timeIntervalSinceNow > -1 } ?? false
        lastNudge = (ids, .now)
        withAnimation(SnapSpring.fast(reduced: reduceMotion)) { commit(changes, addsUndo: !continues) }
        return .handled
    }

    // MARK: - Resizing

    /// Shows the corner grabbers of the picture under the pointer.
    private func hover(at point: CGPoint?) {
        // A picture that's being moved or resized keeps them.
        guard interaction.heldIds.isEmpty, interaction.resizingId == nil else { return }
        let hovered = point.flatMap { point in
            CanvasGeometry.hovered(
                at: camera.toCanvas(point), rects: CanvasGeometry.rects(placements, shapes: shapes),
                order: placements.mapValues(\.z).merging(appState.selectedIds.map { ($0, Int.max) }) { $1 },
                current: interaction.hoveredId, margin: CanvasCornerGrabber.size / 2 / camera.zoom
            )
        }
        if hovered != interaction.hoveredId { interaction.hoveredId = hovered }
    }

    private func resizeGesture(_ id: String, corner: CanvasCorner) -> AnyGesture<Void> {
        let gesture = DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpace))
            .updating($isGestureActive) { _, isActive, _ in isActive = true }
            .onChanged { value in
                if interaction.resizingId == nil {
                    guard let rect = CanvasGeometry.rects(placements, shapes: shapes)[id] else { return }
                    if !appState.selectedIds.contains(id) {
                        appState.selectedIds = [id]
                        appState.anchorId = id
                    }
                    interaction.restingRect = rect
                    interaction.grabPoint = camera.toCanvas(value.startLocation)
                    interaction.resizedRect = rect
                    interaction.resizingId = id
                }
                guard interaction.resizingId == id else { return }
                let point = camera.toCanvas(value.location)
                let width = CanvasGeometry.resizedWidth(
                    interaction.restingRect, corner: corner,
                    by: CGSize(width: point.x - interaction.grabPoint.x, height: point.y - interaction.grabPoint.y)
                )
                var tracking = Transaction()
                tracking.tracksVelocity = true
                withTransaction(tracking) {
                    interaction.resizedRect = CanvasGeometry.resized(interaction.restingRect, corner: corner, width: width)
                }
            }
            .onEnded { _ in
                guard interaction.resizingId == id else { return }
                finishResizing(id, corner: corner)
            }
        return AnyGesture(gesture.map { _ in () })
    }

    private func finishResizing(_ id: String, corner: CanvasCorner) {
        let rect = interaction.resizedRect
        // A click on the corner isn't a resize.
        guard abs(rect.width - interaction.restingRect.width) > 0.5 else {
            interaction.resizingId = nil
            return
        }
        let others = CanvasGeometry.rects(placements, shapes: shapes).filter { $0.key != id }.map(\.value)
        let width = CanvasGeometry.settledWidth(
            rect, corner: corner, among: others, within: Self.settleDistance / camera.zoom
        )
        let final = CanvasGeometry.resized(interaction.restingRect, corner: corner, width: width)
        withAnimation(CanvasMotion.drop(thrown: false, reduced: reduceMotion)) {
            interaction.resizingId = nil
            if final != interaction.restingRect { commit([id: placement(of: id, in: final)]) }
        }
    }

    private func resize(_ id: String, by factor: CGFloat) {
        guard let rect = CanvasGeometry.rects(placements, shapes: shapes)[id] else { return }
        let width = max(CanvasGeometry.minimumWidth, rect.width * factor)
        let scale = width / rect.width
        let resized = rect.insetBy(dx: rect.width * (1 - scale) / 2, dy: rect.height * (1 - scale) / 2)
        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) { commit([id: placement(of: id, in: resized)]) }
    }

    private func placement(of id: String, in rect: CGRect) -> CanvasPlacement {
        CanvasPlacement(x: rect.minX, y: rect.minY, width: rect.width, z: placements[id]?.z ?? 0)
    }

    // MARK: - Changes

    private func commit(_ changes: CanvasPlacements, addsUndo: Bool = true) {
        let previous = store.apply(changes, to: spaceId)
        if addsUndo { appState.pushCanvasBatch(previous, spaceId: spaceId) }
    }

    private func tidyUp() {
        let changes = CanvasGeometry.tidied(placements, shapes: shapes).filter { id, tidied in
            guard let current = placements[id] else { return false }
            return max(abs(tidied.x - current.x), abs(tidied.y - current.y), abs(tidied.width - current.width)) > 0.5
        }
        withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) {
            if !changes.isEmpty { commit(changes) }
            updateBounds()
            camera.fit()
        }
    }

    // MARK: - Context menu

    @ViewBuilder
    private func contextMenu(for item: MediaItem) -> some View {
        if !item.isRemoved {
            let isBulk = appState.selectedIds.contains(item.id) && appState.selectedIds.count > 1
            let ids: Set<String> = isBulk ? appState.selectedIds : [item.id]
            MediaItemContextMenu(
                spaces: spaces,
                activeSpaceId: spaceId,
                currentSpaceIds: item.orderedSpaceIDs,
                bulkCount: isBulk ? ids.count : nil,
                onToggleSpace: { onChangeSpaceMembership(ids, .toggle($0)) },
                onRemoveFromActiveSpace: { onChangeSpaceMembership(ids, .remove(spaceId)) },
                onShare: {
                    guard !item.isRemoved, let placement = placements[item.id] else { return }
                    let frame = camera.toView(placement.rect(aspectRatio: item.gridAspectRatio))
                    onShare(ids, frame.offsetBy(dx: globalFrame.minX, dy: globalFrame.minY))
                },
                onRedoAnalysis: { onRetryAnalysis(ids) },
                onDelete: { onDelete(ids) }
            )
        }
    }
}

// MARK: - Items

/// Puts a card in its place, and follows the pointer while it's moved or resized.
private struct CanvasItemView: View {
    let item: CanvasPicture
    let rect: CGRect
    let lean: Double
    let isSelected: Bool
    let isHidden: Bool
    let isDeleting: Bool
    let camera: CanvasCamera
    let interaction: CanvasInteraction
    let onOpen: () -> Void
    let onResize: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isHeld = interaction.heldIds.contains(item.id)
        let isResizing = interaction.resizingId == item.id
        let rect = isResizing ? interaction.resizedRect : rect
        let translation: CGSize = !isHeld ? .zero
            : interaction.anchorId == item.id ? interaction.translation : interaction.trailingTranslation

        CanvasCardView(
            item: item, size: rect.size, isSelected: isSelected, isHeld: isHeld, isHidden: isHidden,
            camera: camera, frame: rect, onOpen: onOpen, onResize: onResize
        )
        .rotationEffect(.degrees(isHeld ? interaction.swing : reduceMotion ? 0 : lean))
        .scaleEffect(isDeleting ? DeleteAnim.targetScale : 1)
        .opacity(isDeleting ? 0 : 1)
        .offset(x: rect.minX + translation.width, y: rect.minY + translation.height)
    }
}

/// The corner grabbers of one picture. They're in front of all pictures, because they reach past
/// the edge and a neighbour would cover them.
private struct CanvasGrabberLayer: View {
    let rects: [String: CGRect]
    let leans: [String: Double]
    let camera: CanvasCamera
    let interaction: CanvasInteraction
    let resizeGesture: (String, CanvasCorner) -> AnyGesture<Void>

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isResizing = interaction.resizingId != nil
        let id = interaction.heldIds.isEmpty ? interaction.resizingId ?? interaction.hoveredId : nil
        ZStack(alignment: .topLeading) {
            if let id, let rect = isResizing ? interaction.resizedRect : rects[id] {
                ZStack {
                    ForEach(CanvasCorner.allCases, id: \.self) { corner in
                        CanvasCornerGrabber(
                            corner: corner, cornerRadius: CanvasCardView.cornerRadius(width: rect.width),
                            camera: camera, isResizing: isResizing
                        )
                        .position(x: corner.isLeading ? 0 : rect.width, y: corner.isTop ? 0 : rect.height)
                        .highPriorityGesture(resizeGesture(id, corner))
                    }
                }
                .frame(width: rect.width, height: rect.height)
                .rotationEffect(.degrees(reduceMotion ? 0 : leans[id] ?? 0))
                .offset(x: rect.minX, y: rect.minY)
                .id(id)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: id)
    }
}

private struct CanvasSelectionRect: View {
    let interaction: CanvasInteraction

    var body: some View {
        if let rect = interaction.selectionRect {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.primary.opacity(0.08))
                .strokeBorder(.primary.opacity(0.25), lineWidth: 1)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
