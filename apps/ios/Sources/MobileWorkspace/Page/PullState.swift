// How far the page is pulled right now, and the small views that read it, so
// that a frame of a pull re-renders only them.

import SwiftUI

/// How far the page is pulled past its last line (`up`) or first line, and
/// the levels reached. Setters skip equal values: `@Observable` notifies on
/// every assignment.
@Observable @MainActor final class PullState {
    private(set) var upDistance: CGFloat = 0
    /// 1: ready to release; 2: far enough for a new note while browsing.
    private(set) var level = 0
    private(set) var downDistance: CGFloat = 0
    private(set) var readyDown = false

    func up(_ distance: CGFloat, level: Int) {
        if upDistance != distance { upDistance = distance }
        if self.level != level { self.level = level }
    }

    func down(_ distance: CGFloat, ready: Bool) {
        if downDistance != distance { downDistance = distance }
        if readyDown != ready { readyDown = ready }
    }

    func reset() {
        up(0, level: 0)
        down(0, ready: false)
    }

    /// The hints fade in between 52 and 72 pt of pull.
    nonisolated static func reveal(_ distance: CGFloat) -> CGFloat { min(1, max(0, (distance - 52) / 20)) }
}

/// Opacity from the live pull distance; only this modifier re-renders per frame.
struct PullFade: ViewModifier {
    let pulls: PullState
    let up: Bool
    let opacity: (CGFloat) -> CGFloat

    func body(content: Content) -> some View {
        content.opacity(opacity(up ? pulls.upDistance : pulls.downDistance))
    }
}

/// The pull gauge, reading the live distance itself.
struct LivePullGauge: View {
    let pulls: PullState
    let up: Bool
    let thresholds: [CGFloat]

    var body: some View {
        if up {
            PullGauge(distance: pulls.upDistance, thresholds: thresholds, level: pulls.level)
        } else {
            PullGauge(distance: pulls.downDistance, thresholds: thresholds, level: pulls.readyDown ? 1 : 0, fromTop: true)
        }
    }
}
