import SwiftUI

/// Own horizontal navigation only. A held touch stays with text selection;
/// vertical drags stay with the editor or the menu's native scroll view.
struct MenuPan: UIGestureRecognizerRepresentable {
    var open: Bool
    var enabled: Bool
    var moved: (CGFloat) -> Void
    var released: (CGFloat, CGFloat, Bool) -> Void

    final class Pan: UIPanGestureRecognizer {
        var started: TimeInterval = 0
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            started = event.timestamp
            super.touchesBegan(touches, with: event)
        }
    }

    final class Delegate: NSObject, UIGestureRecognizerDelegate {
        var open = false
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? Pan,
                  ProcessInfo.processInfo.systemUptime - pan.started < 0.35 else { return false }
            let delta = pan.translation(in: pan.view)
            return (open ? -delta.x : delta.x) > abs(delta.y) * 1.6
        }
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Delegate { Delegate() }
    func makeUIGestureRecognizer(context: Context) -> Pan {
        let pan = Pan()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }
    func updateUIGestureRecognizer(_ pan: Pan, context: Context) {
        context.coordinator.open = open
        pan.isEnabled = enabled
    }
    func handleUIGestureRecognizerAction(_ pan: Pan, context: Context) {
        let dx = pan.translation(in: pan.view).x
        switch pan.state {
        case .began:
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            moved(dx)
        case .changed: moved(dx)
        case .ended, .cancelled, .failed: released(dx, pan.velocity(in: pan.view).x, pan.state == .ended)
        default: break
        }
    }
}
