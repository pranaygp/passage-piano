import SwiftUI
import UIKit

/// One-finger gestures belong to the chart. A pinch can start with a finger on the floating controls.
struct RangeTimelineGestures: UIViewRepresentable {
    enum Phase { case began, changed, ended, cancelled }
    let allowsPinch: Bool
    let tap: (CGPoint) -> Void
    let doubleTap: () -> Void
    let pan: (Phase, CGPoint, CGPoint) -> Void
    let canHold: (CGPoint) -> Bool
    let hold: (Phase, CGPoint, CGPoint) -> Void
    let pinch: (Phase, CGPoint, CGPoint, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> GestureSurface {
        let view = GestureSurface()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        let owner = context.coordinator
        let tapping = UITapGestureRecognizer(target: owner, action: #selector(Coordinator.tapped(_:)))
        let fitting = UITapGestureRecognizer(target: owner, action: #selector(Coordinator.fitted(_:)))
        fitting.numberOfTapsRequired = 2
        let dragging = UIPanGestureRecognizer(target: owner, action: #selector(Coordinator.dragged(_:)))
        dragging.maximumNumberOfTouches = 1
        let holding = UILongPressGestureRecognizer(target: owner, action: #selector(Coordinator.held(_:)))
        holding.minimumPressDuration = 0.38
        holding.allowableMovement = 8
        let pinching = UIPinchGestureRecognizer(target: owner, action: #selector(Coordinator.pinched(_:)))
        pinching.delegate = owner
        view.pinch = pinching
        owner.surface = view
        dragging.require(toFail: holding)
        tapping.require(toFail: holding)
        tapping.require(toFail: dragging)
        tapping.require(toFail: fitting)
        for gesture in [tapping, fitting, dragging, holding] {
            gesture.delegate = owner
            view.addGestureRecognizer(gesture)
        }
        return view
    }

    func updateUIView(_ view: GestureSurface, context: Context) { context.coordinator.owner = self }

    final class GestureSurface: UIView {
        var pinch: UIPinchGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let pinch else { return }
            pinch.view?.removeGestureRecognizer(pinch)
            window?.addGestureRecognizer(pinch)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var owner: RangeTimelineGestures
        weak var surface: GestureSurface?
        private var dragStart = CGPoint.zero
        private var holdStart = CGPoint.zero
        private var pinchStart = CGPoint.zero
        init(_ owner: RangeTimelineGestures) { self.owner = owner }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gesture is UIPinchGestureRecognizer {
                guard owner.allowsPinch, let surface, surface.window === touch.window else { return false }
                return surface.bounds.contains(touch.location(in: surface))
            }
            guard gesture is UILongPressGestureRecognizer else { return true }
            return owner.canHold(touch.location(in: gesture.view))
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) >= abs(velocity.y)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            gesture === surface?.pinch || other === surface?.pinch
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended { owner.tap(gesture.location(in: gesture.view)) }
        }

        @objc func fitted(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended { owner.doubleTap() }
        }

        @objc func dragged(_ gesture: UIPanGestureRecognizer) {
            guard let phase = phase(gesture.state) else { return }
            let point = gesture.location(in: gesture.view)
            if phase == .began {
                let delta = gesture.translation(in: gesture.view)
                dragStart = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
            }
            owner.pan(phase, dragStart, point)
        }

        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            guard let phase = phase(gesture.state) else { return }
            let point = gesture.location(in: gesture.view)
            if phase == .began { holdStart = point }
            owner.hold(phase, holdStart, point)
        }

        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            guard let surface, let phase = phase(gesture.state) else { return }
            let point = gesture.location(in: surface)
            if phase == .began {
                pinchStart = point
                for other in surface.gestureRecognizers ?? [] { other.isEnabled = false }
            }
            owner.pinch(phase, pinchStart, point, gesture.scale)
            if phase == .ended || phase == .cancelled {
                for other in surface.gestureRecognizers ?? [] { other.isEnabled = true }
            }
        }

        private func phase(_ state: UIGestureRecognizer.State) -> Phase? {
            switch state {
            case .began: .began
            case .changed: .changed
            case .ended: .ended
            case .failed, .cancelled: .cancelled
            default: nil
            }
        }
    }
}
