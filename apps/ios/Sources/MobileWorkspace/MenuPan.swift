import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Decide once, in window coordinates, before the sheet starts moving.
struct MenuPan: UIGestureRecognizerRepresentable {
    var open: Bool
    var enabled: Bool
    var moved: (CGFloat) -> Void
    var released: (CGFloat, CGFloat, Bool) -> Void

    final class Pan: UIGestureRecognizer {
        var open = false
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
            tracking = true
            start = touch.location(in: nil)
            previous = start
            beganAt = touch.timestamp
            previousTime = beganAt
            distance = 0
            speed = 0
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
                if (open ? -distance : distance) >= dy * 1.6 && abs(distance) >= 12 { state = .began }
                else if dy >= abs(distance) * 1.6 || hypot(distance, dy) >= 24 { state = .failed }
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
        pan.open = open
        pan.isEnabled = enabled
    }
    func handleUIGestureRecognizerAction(_ pan: Pan, context: Context) {
        switch pan.state {
        case .began, .changed: moved(pan.distance)
        case .ended, .cancelled: released(pan.distance, pan.speed, pan.state == .ended)
        default: break
        }
    }
}
