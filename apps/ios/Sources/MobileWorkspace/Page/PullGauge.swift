// The thin gauge at the page's right edge that shows how far to pull.

import SwiftUI

/// Experiment: a thin track at the right edge that fills as the page is
/// pulled, with a tick at each threshold (next note, new note). A tick turns
/// solid once releasing there would act on it.
struct PullGauge: View {
    static let storageKey = "pullGauge"
    var distance: CGFloat
    /// Pull distances (rubber-banded content points) of each level.
    var thresholds: [CGFloat]
    /// How many thresholds are reached (keeps the editor's hysteresis).
    var level: Int
    var fromTop = false
    /// Track points per pulled point, so the gauge runs a little ahead of the text.
    private let scale: CGFloat = 1.5

    var body: some View {
        let length = ((thresholds.max() ?? 100) + 24) * scale
        let edge: Alignment = fromTop ? .top : .bottom
        ZStack(alignment: edge) {
            Capsule().fill(Color(uiColor: .tertiaryLabel).opacity(0.35))
                .frame(width: 3, height: length)
            Capsule().fill(Color(uiColor: .secondaryLabel))
                .frame(width: 3, height: min(length, max(0, distance) * scale))
            ForEach(Array(thresholds.enumerated()), id: \.offset) { index, threshold in
                Capsule()
                    .fill(level > index ? Color(uiColor: .label) : Color(uiColor: .tertiaryLabel))
                    .frame(width: level > index ? 14 : 10, height: 2)
                    .offset(y: (fromTop ? 1 : -1) * (threshold * scale - 1))
            }
        }
        .frame(width: 14, height: length, alignment: edge)
        .animation(.easeOut(duration: 0.12), value: level)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
