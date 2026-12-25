// The sideways swipe that opens and closes the panels (`PaperWorkspace`).
// A UIKit recognizer, so that it can decide against vertical scrolling once
// and stop the scroll view under the finger.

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
    /// The distance so far and the direction the swipe was recognized in.
    var moved: (CGFloat, CGFloat) -> Void
    /// The speed at the end; false when the system cancelled the swipe.
    var released: (CGFloat, Bool) -> Void

    final class Pan: UIGestureRecognizer {
        var allowsRight = true
        var allowsLeft = false
        var excluded: [CGRect] = []
        private(set) var direction: CGFloat = 0
        private var tracking = false
        private var start = CGPoint.zero
        private var beganAt: TimeInterval = 0
        /// Recent (time, x) samples: the release speed is taken over the
        /// last ~80 ms, like a velocity tracker, not from one noisy step.
        private var samples: [(time: TimeInterval, x: CGFloat)] = []
        /// Scroll views under the finger and where they stood at touch-down.
        private var scrolls: [(view: UIScrollView, offset: CGPoint)] = []
        private(set) var distance: CGFloat = 0
        private(set) var speed: CGFloat = 0

        override func reset() { super.reset(); tracking = false; samples = []; scrolls = [] }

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
            beganAt = touch.timestamp
            samples = [(beganAt, point.x)]
            scrolls = Self.scrollViews(above: touch.view).map { ($0, $0.contentOffset) }
            distance = 0
            speed = 0
            direction = 0
        }
        private static func scrollViews(above view: UIView?) -> [UIScrollView] {
            var found: [UIScrollView] = []
            var view = view
            while let current = view {
                if let scroll = current as? UIScrollView { found.append(scroll) }
                view = current.superview
            }
            return found
        }

        /// A horizontal swipe owns the touch: the note (or list) under it
        /// stops scrolling and goes back to where it stood, so nothing that
        /// follows the scroll (the menu button, the date) moves with the swipe.
        private func holdScrolls() {
            for (scroll, offset) in scrolls {
                let pan = scroll.panGestureRecognizer
                if pan.isEnabled { pan.isEnabled = false; pan.isEnabled = true }
                if scroll.contentOffset != offset { scroll.setContentOffset(offset, animated: false) }
            }
            scrolls = []
        }

        private func velocity() -> CGFloat {
            guard let last = samples.last,
                  let first = samples.first(where: { last.time - $0.time <= 0.08 }),
                  last.time > first.time else { return 0 }
            return (last.x - first.x) / CGFloat(last.time - first.time)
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
            samples.append((touch.timestamp, point.x))
            if samples.count > 12 { samples.removeFirst(samples.count - 12) }
            if state == .possible {
                guard touch.timestamp - beganAt < 0.35 else { state = .failed; return }
                guard max(abs(distance), dy) >= 12 else { return }
                let horizontal = abs(distance) >= dy * 1.6 && abs(distance) >= 12
                if horizontal && (distance > 0 ? allowsRight : allowsLeft) {
                    direction = distance > 0 ? 1 : -1
                    holdScrolls()
                    state = .began
                } else if horizontal || dy >= abs(distance) * 1.6 || hypot(distance, dy) >= 24 { state = .failed }
            } else if state == .began || state == .changed { state = .changed }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first {
                let point = touch.location(in: nil)
                distance = point.x - start.x
                // A finger that stopped before lifting throws nothing.
                let held = touch.timestamp - (samples.last?.time ?? 0) > 0.1
                samples.append((touch.timestamp, point.x))
                speed = held ? 0 : velocity()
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
        case .ended, .cancelled: released(pan.speed, pan.state == .ended)
        default: break
        }
    }
}
