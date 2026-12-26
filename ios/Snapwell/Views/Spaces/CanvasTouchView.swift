import SwiftUI
import UIKit

/// What the fingers on a canvas do. Points are in the view's coordinates.
@MainActor
struct CanvasTouchActions {
    enum Drag: Equatable {
        case move(String), resize(String)
    }

    var picture: @MainActor (CGPoint) -> String?
    var isSelected: @MainActor (String) -> Bool
    var resizeHandle: @MainActor (CGPoint) -> String?
    var tap: @MainActor (CGPoint) -> Void
    var beginDrag: @MainActor (Drag, CGPoint) -> Void
    var drag: @MainActor (Drag, CGPoint, CGSize) -> Void
    var endDrag: @MainActor (Drag, CGSize) -> Void
    var cancelDrag: @MainActor () -> Void
    var pan: @MainActor (CGSize) -> Void
    var zoom: @MainActor (CGFloat, CGPoint) -> Void
    /// True once something else, such as Show All, has placed the canvas.
    var isFitted: @MainActor () -> Bool
    var menu: @MainActor (String) -> UIMenu?
    /// The picture as it is on screen, and its corner radius.
    var preview: @MainActor (String) -> (image: UIImage?, frame: CGRect, cornerRadius: CGFloat)?
}

/// Reads touches for the whole canvas. One finger moves the canvas, also from a picture. It moves a
/// picture that is selected, or that was held first. Two fingers always move and zoom the canvas.
/// SwiftUI gestures can't tell those apart.
struct CanvasTouchReader: UIViewRepresentable {
    let isEnabled: Bool
    let actions: CanvasTouchActions

    func makeUIView(context: Context) -> CanvasTouchView { CanvasTouchView(actions: actions) }

    func updateUIView(_ view: CanvasTouchView, context: Context) {
        view.actions = actions
        view.setEnabled(isEnabled)
    }

    static func dismantleUIView(_ view: CanvasTouchView, coordinator: ()) { view.stopMotion() }
}

final class CanvasTouchView: UIView, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate,
    UIDragInteractionDelegate, UIDropInteractionDelegate {
    var actions: CanvasTouchActions

    private enum OneFinger: Equatable {
        case pan
        case picture(CanvasTouchActions.Drag)
    }

    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
    private lazy var oneFinger = UIPanGestureRecognizer(target: self, action: #selector(handleOneFinger))
    private lazy var twoFingers = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingers))
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))

    private weak var navigationController: UINavigationController?
    private var drag: OneFinger?
    /// The picture that was held until it can be dragged. The system decides when, as on the Home
    /// Screen, so holding still opens the menu, and dragging closes it.
    private var heldId: String?
    private var isDraggingHeld = false
    private var heldLocations: [(point: CGPoint, time: CFTimeInterval)] = []
    private var dragBegan: CFTimeInterval = 0
    /// Where the finger landed. A drag is recognized later, and its translation can start from there.
    private var landing: CGPoint = .zero
    private var lastLocation: CGPoint = .zero
    private var hadTwoFingers = false
    private var link: CADisplayLink?
    private var glide: CGPoint = .zero
    private var lastTick: CFTimeInterval = 0
    /// A picture picked up near an edge doesn't push the canvas before it has been away from there.
    private var pushesAtEdges = false

    init(actions: CanvasTouchActions) {
        self.actions = actions
        super.init(frame: .zero)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        oneFinger.maximumNumberOfTouches = 1
        twoFingers.minimumNumberOfTouches = 2
        // A trackpad or mouse connected to an iPad scrolls the canvas too.
        twoFingers.allowedScrollTypesMask = .all
        for recognizer in [tap, oneFinger, twoFingers, pinch] {
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
        addInteraction(UIContextMenuInteraction(delegate: self))
        let hold = UIDragInteraction(delegate: self)
        // Off by default on iPhone.
        hold.isEnabled = true
        addInteraction(hold)
        addInteraction(UIDropInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isUserInteractionEnabled else { return }
        isUserInteractionEnabled = enabled
        if !enabled { stopMotion() }
    }

    // MARK: - Swiping back

    /// Swiping right moves the canvas or a picture, so it doesn't also go back to the previous screen.
    /// Since iOS 26 that swipe works anywhere, not only from the edge. The back button still does it.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { allowSwipingBack() } else { preventSwipingBack() }
    }

    private func preventSwipingBack() {
        guard window != nil else { return }
        if navigationController == nil {
            var responder: UIResponder? = next
            while let current = responder, navigationController == nil {
                navigationController = current as? UINavigationController ?? (current as? UIViewController)?.navigationController
                responder = current.next
            }
        }
        setSwipingBack(false)
    }

    private func allowSwipingBack() {
        setSwipingBack(true)
        navigationController = nil
    }

    private func setSwipingBack(_ isEnabled: Bool) {
        navigationController?.interactivePopGestureRecognizer?.isEnabled = isEnabled
        if #available(iOS 26, *) {
            navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = isEnabled
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        preventSwipingBack()
        // A finger catches a canvas that is still gliding.
        glide = .zero
        hadTwoFingers = (event?.touches(for: self)?.count ?? 1) > 1
        if !hadTwoFingers, let touch = touches.first { landing = touch.location(in: self) }
        if !isDraggingHeld { heldId = nil }
    }

    // MARK: - Recognizers

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === oneFinger {
            // The finger that stays down after a pinch must not take a picture along, and one that
            // holds a picture must not move the canvas.
            return !hadTwoFingers && heldId == nil
        }
        if recognizer === twoFingers || recognizer === pinch {
            guard !isDraggingHeld else { return false }
            guard case .picture = drag else {
                cancelOneFinger()
                return true
            }
            // Fingers rarely land together. Only a drag that has just begun was meant as a pinch.
            let moved = oneFinger.translation(in: self)
            guard CACurrentMediaTime() - dragBegan < 0.25, hypot(moved.x, moved.y) < 40 else { return false }
            cancelOneFinger()
        }
        return true
    }

    private func cancelOneFinger() {
        guard drag != nil else { return }
        oneFinger.isEnabled = false
        oneFinger.isEnabled = true
    }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        let own = [oneFinger, twoFingers, pinch]
        return own.contains { $0 === recognizer } && own.contains { $0 === other }
    }

    /// Where a swipe back can't be turned off, dragging on the canvas still comes first.
    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        [oneFinger, twoFingers, pinch].contains { $0 === recognizer } && other.view !== self
            && other is UIPanGestureRecognizer
    }

    @objc private func handleTap() { actions.tap(tap.location(in: self)) }

    @objc private func handleOneFinger() {
        let location = oneFinger.location(in: self), velocity = oneFinger.velocity(in: self)
        switch oneFinger.state {
        case .began:
            dragBegan = CACurrentMediaTime()
            pushesAtEdges = false
            lastLocation = landing
            if let id = actions.resizeHandle(landing) {
                drag = .picture(.resize(id))
            } else if let id = actions.picture(landing), actions.isSelected(id) {
                drag = .picture(.move(id))
            } else {
                drag = .pan
            }
            if case .picture(let picture) = drag {
                actions.beginDrag(picture, landing)
                if case .move = picture { startLink() }
            }
            continueDrag(to: location, velocity: velocity)
        case .changed:
            continueDrag(to: location, velocity: velocity)
        case .ended:
            let ended = drag
            drag = nil
            switch ended {
            case .pan: startGlide(velocity)
            case .picture(let picture): actions.endDrag(picture, CGSize(width: velocity.x, height: velocity.y))
            case nil: break
            }
        case .cancelled, .failed:
            if case .picture = drag { actions.cancelDrag() }
            drag = nil
        default:
            break
        }
    }

    private func continueDrag(to location: CGPoint, velocity: CGPoint) {
        switch drag {
        case .pan:
            actions.pan(CGSize(width: location.x - lastLocation.x, height: location.y - lastLocation.y))
            lastLocation = location
        case .picture(let picture):
            actions.drag(picture, location, CGSize(width: velocity.x, height: velocity.y))
        case nil:
            break
        }
    }

    @objc private func handleTwoFingers() {
        switch twoFingers.state {
        case .began, .changed:
            let translation = twoFingers.translation(in: self)
            twoFingers.setTranslation(.zero, in: self)
            actions.pan(CGSize(width: translation.x, height: translation.y))
        case .ended:
            // Lifting the fingers after a pinch shouldn't send the canvas off.
            if pinch.state == .possible || pinch.state == .failed { startGlide(twoFingers.velocity(in: self)) }
        default:
            break
        }
    }

    @objc private func handlePinch() {
        guard pinch.state == .began || pinch.state == .changed, pinch.numberOfTouches > 1 else { return }
        actions.zoom(pinch.scale, pinch.location(in: self))
        pinch.scale = 1
    }

    // MARK: - Motion

    private func startGlide(_ velocity: CGPoint) {
        guard !UIAccessibility.isReduceMotionEnabled, hypot(velocity.x, velocity.y) > 80 else { return }
        glide = velocity
        startLink()
    }

    private func startLink() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        lastTick = CACurrentMediaTime()
    }

    func stopMotion() {
        glide = .zero
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        let elapsed = min(0.05, now - lastTick)
        lastTick = now
        if let (picture, location) = movingPicture {
            let push = edgePush(location)
            guard push != .zero else {
                pushesAtEdges = true
                return
            }
            guard pushesAtEdges else { return }
            actions.pan(CGSize(width: push.x * elapsed, height: push.y * elapsed))
            actions.drag(picture, location, .zero)
        } else if glide != .zero, !actions.isFitted() {
            actions.pan(CGSize(width: glide.x * elapsed, height: glide.y * elapsed))
            // The normal deceleration of a scroll view.
            let slowed = pow(0.998, elapsed * 1000)
            glide = CGPoint(x: glide.x * slowed, y: glide.y * slowed)
            if hypot(glide.x, glide.y) < 12 { stopMotion() }
        } else {
            stopMotion()
        }
    }

    /// The picture that a finger moves, and where that finger is.
    private var movingPicture: (CanvasTouchActions.Drag, CGPoint)? {
        if isDraggingHeld, let heldId, let last = heldLocations.last { return (.move(heldId), last.point) }
        if case .picture(let picture) = drag, case .move = picture { return (picture, oneFinger.location(in: self)) }
        return nil
    }

    /// Holding a picture near an edge brings more of the canvas into view, in points per second.
    private func edgePush(_ location: CGPoint) -> CGPoint {
        func push(_ position: CGFloat, start: CGFloat, end: CGFloat) -> CGFloat {
            let reach: CGFloat = 36
            if position < start + reach { return min(1, (start + reach - position) / reach) * 420 }
            if position > end - reach { return -min(1, (position - end + reach) / reach) * 420 }
            return 0
        }
        let safe = bounds.inset(by: safeAreaInsets)
        return CGPoint(
            x: push(location.x, start: safe.minX, end: safe.maxX), y: push(location.y, start: safe.minY, end: safe.maxY)
        )
    }

    // MARK: - Holding a picture to move it

    // The system's drag and drop recognizes the hold. The picture itself moves on the canvas, so what
    // the system drags is invisible, and nothing leaves the app.

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
        let location = session.location(in: self)
        guard drag == nil, !hadTwoFingers, actions.resizeHandle(location) == nil,
              let id = actions.picture(location) else { return [] }
        heldId = id
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = id
        return [item]
    }

    func dragInteraction(
        _ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: any UIDragSession
    ) -> UITargetedDragPreview? {
        guard window != nil else { return nil }
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.backgroundColor = .clear
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.shadowPath = UIBezierPath()
        return UITargetedDragPreview(
            view: view, parameters: parameters,
            target: UIDragPreviewTarget(container: self, center: session.location(in: self))
        )
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: any UIDragSession) {
        guard let heldId else { return }
        cancelOneFinger()
        isDraggingHeld = true
        pushesAtEdges = false
        let location = session.location(in: self)
        heldLocations = [(location, CACurrentMediaTime())]
        actions.beginDrag(.move(heldId), landing)
        actions.drag(.move(heldId), location, .zero)
        startLink()
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionDidMove session: any UIDragSession) {
        guard isDraggingHeld, let heldId else { return }
        let now = CACurrentMediaTime()
        heldLocations = heldLocations.filter { now - $0.time < 0.1 } + [(session.location(in: self), now)]
        actions.drag(.move(heldId), session.location(in: self), heldVelocity)
    }

    func dragInteraction(
        _ interaction: UIDragInteraction, session: any UIDragSession, willEndWith operation: UIDropOperation
    ) {
        guard isDraggingHeld, let heldId else { return }
        // A finger that rested before it was lifted doesn't throw the picture.
        let rested = CACurrentMediaTime() - (heldLocations.last?.time ?? 0) > 0.06
        let velocity = rested ? .zero : heldVelocity
        isDraggingHeld = false
        self.heldId = nil
        actions.endDrag(.move(heldId), velocity)
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: any UIDragSession) -> Bool {
        true
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        isDraggingHeld && session.localDragSession != nil
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .move)
    }

    /// In points per second.
    private var heldVelocity: CGSize {
        guard let first = heldLocations.first, let last = heldLocations.last, last.time - first.time > 0.01 else { return .zero }
        let elapsed = last.time - first.time
        return CGSize(width: (last.point.x - first.point.x) / elapsed, height: (last.point.y - first.point.y) / elapsed)
    }

    // MARK: - Menu

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard drag == nil, actions.resizeHandle(location) == nil, let id = actions.picture(location) else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            self?.actions.menu(id)
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? { targetedPreview(identifier) }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? { isDraggingHeld ? nil : targetedPreview(identifier) }

    private func targetedPreview(_ identifier: any NSCopying) -> UITargetedPreview? {
        guard window != nil, let id = identifier as? String, let (preview, frame, cornerRadius) = actions.preview(id),
              let image = preview, image.size.width > 0 else { return nil }
        let view = UIView(frame: CGRect(origin: .zero, size: frame.size))
        view.clipsToBounds = true
        let picture = UIImageView(image: image)
        // Tall pictures show their top, as on the canvas.
        picture.frame = CGRect(x: 0, y: 0, width: frame.width, height: frame.width * image.size.height / image.size.width)
        view.addSubview(picture)
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: view.bounds, cornerRadius: cornerRadius)
        return UITargetedPreview(
            view: view, parameters: parameters,
            target: UIPreviewTarget(container: self, center: CGPoint(x: frame.midX, y: frame.midY))
        )
    }
}
