import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Decide once, in window coordinates, before the sheet starts moving.
/// The direction is fixed when the swipe is recognized: +1 rightward (menu),
/// -1 leftward (sync).
struct MenuPan: UIGestureRecognizerRepresentable {
    var right: Bool
    var left: Bool
    var enabled: Bool
    /// Window rects where a touch belongs to a control that slides itself
    /// (the menu's Stream/Folders tabs): the swipe never starts there.
    var excluded: [CGRect] = []
    var moved: (CGFloat, CGFloat) -> Void
    var released: (CGFloat, CGFloat, Bool) -> Void

    final class Pan: UIGestureRecognizer {
        var allowsRight = true
        var allowsLeft = false
        var excluded: [CGRect] = []
        private(set) var direction: CGFloat = 0
        private var tracking = false
        private var start = CGPoint.zero
        private var previous = CGPoint.zero
        private var beganAt: TimeInterval = 0
        private var previousTime: TimeInterval = 0
        private(set) var distance: CGFloat = 0
        private(set) var speed: CGFloat = 0

        override func reset() { super.reset(); tracking = false }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard !tracking, touches.count == 1, let touch = touches.first else {
                state = state == .possible ? .failed : .cancelled
                return
            }
            let point = touch.location(in: nil)
            guard !excluded.contains(where: { $0.contains(point) }), !Self.onSegments(touch.view) else {
                state = .failed
                return
            }
            tracking = true
            start = point
            previous = start
            beganAt = touch.timestamp
            previousTime = beganAt
            distance = 0
            speed = 0
            direction = 0
        }
        /// A segmented control slides its own selection.
        private static func onSegments(_ view: UIView?) -> Bool {
            var view = view
            while let current = view {
                if current is UISegmentedControl { return true }
                view = current.superview
            }
            return false
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let touch = touches.first else { return }
            let point = touch.location(in: nil)
            distance = point.x - start.x
            let dy = abs(point.y - start.y)
            let elapsed = touch.timestamp - previousTime
            if elapsed > 0 { speed = (point.x - previous.x) / elapsed }
            previous = point
            previousTime = touch.timestamp
            if state == .possible {
                guard touch.timestamp - beganAt < 0.35 else { state = .failed; return }
                guard max(abs(distance), dy) >= 12 else { return }
                let horizontal = abs(distance) >= dy * 1.6 && abs(distance) >= 12
                if horizontal && (distance > 0 ? allowsRight : allowsLeft) {
                    direction = distance > 0 ? 1 : -1
                    state = .began
                } else if horizontal || dy >= abs(distance) * 1.6 || hypot(distance, dy) >= 24 { state = .failed }
            } else if state == .began || state == .changed { state = .changed }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first {
                distance = touch.location(in: nil).x - start.x
                if touch.timestamp - previousTime > 0.1 { speed = 0 }
            }
            state = state == .possible ? .failed : .ended
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            state = state == .possible ? .failed : .cancelled
        }
    }

    final class Delegate: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Delegate { Delegate() }
    func makeUIGestureRecognizer(context: Context) -> Pan {
        let pan = Pan()
        pan.delegate = context.coordinator
        return pan
    }
    func updateUIGestureRecognizer(_ pan: Pan, context: Context) {
        pan.allowsRight = right
        pan.allowsLeft = left
        pan.isEnabled = enabled
        pan.excluded = excluded
    }
    func handleUIGestureRecognizerAction(_ pan: Pan, context: Context) {
        switch pan.state {
        case .began, .changed: moved(pan.distance, pan.direction)
        case .ended, .cancelled: released(pan.distance, pan.speed, pan.state == .ended)
        default: break
        }
    }
}
