import SwiftUI
import UIKit

/// Transparent overlay occupying only the outer 16 pt on the left and right screen
/// edges (below the status bar, above every page and route). Touches that start in
/// that gutter land on this view instead of the page underneath, so an edge drag can
/// never also trigger a Settings row / Results card button on touch-up. All other
/// points hit-test to nil and pass straight through to the app.
struct EdgeSwipeNavigation: UIViewRepresentable {
    let onBack: () -> Void
    let onForward: () -> Void

    func makeUIView(context: Context) -> EdgeSwipeCaptureView {
        let view = EdgeSwipeCaptureView()
        view.onBack = onBack
        view.onForward = onForward
        return view
    }

    func updateUIView(_ uiView: EdgeSwipeCaptureView, context: Context) {
        uiView.onBack = onBack
        uiView.onForward = onForward
    }
}

final class EdgeSwipeCaptureView: UIView, UIGestureRecognizerDelegate {
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    private var panRecognizer: EdgePanGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
        let pan = EdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        addGestureRecognizer(pan)
        panRecognizer = pan
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handle(_ recognizer: EdgePanGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let t = recognizer.translation(in: self)
        guard abs(t.x) >= 56, abs(t.x) > abs(t.y) * 1.25 else { return }
        let startX = recognizer.startX ?? -1
        if t.x > 0, startX >= 0, startX <= Self.edgeLimit {
            onBack?()
        } else if t.x < 0, startX >= bounds.width - Self.edgeLimit {
            onForward?()
        }
    }

    private static let edgeLimit: CGFloat = 16

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return nil }
        let edge = Self.edgeLimit
        return (point.x <= edge || point.x >= bounds.width - edge) ? self : nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    /// Only begin for a horizontal drag; vertical swipes beginning at the very edge
    /// fail immediately so they don't navigate.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? EdgePanGestureRecognizer, let view = pan.view else { return false }
        let velocity = pan.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y) * 1.2
    }
}

/// Tracks where the finger first touched so the pan can tell an edge swipe from a
/// horizontal drag in the middle of the page.
final class EdgePanGestureRecognizer: UIPanGestureRecognizer {
    private(set) var startX: CGFloat?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if startX == nil, let touch = touches.first, let view {
            startX = touch.location(in: view).x
        }
        super.touchesBegan(touches, with: event)
    }

    override func reset() {
        super.reset()
        startX = nil
    }
}
