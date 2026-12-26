import SwiftUI
import UIKit

/// What the fingers on a canvas do. Points are in the view's coordinates.
@MainActor
struct CanvasTouchActions {
    enum Drag: Equatable {
        case move(String), resize(String)
    }

    var picture: @MainActor (CGPoint) -> String?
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

/// Reads touches for the whole canvas. One finger moves the picture under it, or the canvas where
/// there is none. Two fingers always move and zoom the canvas, also over a picture. SwiftUI
/// gestures can't tell those apart.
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

final class CanvasTouchView: UIView, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    var actions: CanvasTouchActions

    private enum OneFinger: Equatable {
        case pan
        case picture(CanvasTouchActions.Drag)
    }

    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
    private lazy var oneFinger = UIPanGestureRecognizer(target: self, action: #selector(handleOneFinger))
    private lazy var twoFingers = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingers))
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))

    private var drag: OneFinger?
    private var dragBegan: CFTimeInterval = 0
    private var lastTranslation: CGPoint = .zero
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isUserInteractionEnabled else { return }
        isUserInteractionEnabled = enabled
        if !enabled { stopMotion() }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        // A finger catches a canvas that is still gliding.
        glide = .zero
        hadTwoFingers = (event?.touches(for: self)?.count ?? 1) > 1
    }

    // MARK: - Recognizers

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === oneFinger {
            // The finger that stays down after a pinch must not take a picture along.
            return !hadTwoFingers
        }
        if recognizer === twoFingers || recognizer === pinch {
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

    /// Swiping from the edge goes back, as on every other screen.
    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer
    ) -> Bool {
        recognizer === oneFinger && other is UIScreenEdgePanGestureRecognizer
    }

    /// Since iOS 26 a swipe anywhere goes back, unless something under the finger can be dragged.
    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        [oneFinger, twoFingers, pinch].contains { $0 === recognizer } && other.view !== self
            && other is UIPanGestureRecognizer
            && !(other is UIScreenEdgePanGestureRecognizer)
    }

    @objc private func handleTap() { actions.tap(tap.location(in: self)) }

    @objc private func handleOneFinger() {
        let location = oneFinger.location(in: self), translation = oneFinger.translation(in: self)
        let velocity = oneFinger.velocity(in: self)
        switch oneFinger.state {
        case .began:
            // Where the finger landed, not where the drag was recognized.
            let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            dragBegan = CACurrentMediaTime()
            pushesAtEdges = false
            lastTranslation = .zero
            if let id = actions.resizeHandle(start) {
                drag = .picture(.resize(id))
            } else if let id = actions.picture(start) {
                drag = .picture(.move(id))
            } else {
                drag = .pan
            }
            if case .picture(let picture) = drag {
                actions.beginDrag(picture, start)
                if case .move = picture { startLink() }
            }
            continueDrag(to: location, translation: translation, velocity: velocity)
        case .changed:
            continueDrag(to: location, translation: translation, velocity: velocity)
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

    private func continueDrag(to location: CGPoint, translation: CGPoint, velocity: CGPoint) {
        switch drag {
        case .pan:
            actions.pan(CGSize(width: translation.x - lastTranslation.x, height: translation.y - lastTranslation.y))
            lastTranslation = translation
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
        if case .picture(let picture) = drag, case .move = picture {
            let push = edgePush(oneFinger.location(in: self))
            guard push != .zero else {
                pushesAtEdges = true
                return
            }
            guard pushesAtEdges else { return }
            actions.pan(CGSize(width: push.x * elapsed, height: push.y * elapsed))
            actions.drag(picture, oneFinger.location(in: self), .zero)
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
    ) -> UITargetedPreview? { targetedPreview(identifier) }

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
