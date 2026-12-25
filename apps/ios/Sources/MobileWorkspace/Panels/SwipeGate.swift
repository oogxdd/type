// Tells the menu's rows whether a touch was a swipe, so that swiping the menu
// closed over a note does not also open it.

import SwiftUI

/// A menu swipe and the row under the finger see the same touch; the row's
/// tap must not open a note when the touch was a swipe (React Native's
/// `pressWasSwipe`). Taps count again a moment after the swipe ends.
@MainActor final class SwipeGate {
    nonisolated init() {}
    var swiping = false
    var endedAt: TimeInterval = 0
    var allowsPress: Bool { !swiping && CACurrentMediaTime() - endedAt > 0.3 }
}

extension EnvironmentValues {
    @Entry var swipeGate = SwipeGate()
}
