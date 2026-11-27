import SwiftUI

/// Experiment: how the page answers a pull past either end. The editor
/// holds the text still or lets it follow the finger; the workspace picks the
/// hints. The gauge toggle is separate (Minimal always shows it).
enum PullStyle: String, CaseIterable, Identifiable {
    /// Down: the text stays and the hint takes the date's place in the
    /// header. Up as in Original. The owner's pick (2026-11-27).
    case header
    /// Up: the text stays, a gradient rises with the hint. Down: the text
    /// follows the finger, the hint sits in the gap above it.
    case original
    /// The text stays both ways; a gradient with the hint covers either end.
    case still
    /// The text follows the finger both ways; the hint sits in the gap.
    case follow
    /// The text stays both ways; no hint or gradient, only the gauge.
    case minimal
    static let storageKey = "pullStyle"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .header: "Header"
        case .original: "Original"
        case .still: "Still"
        case .follow: "Follow"
        case .minimal: "Minimal"
        }
    }
    var detail: String {
        switch self {
        case .header: "Pull down: the text stays; the hint replaces the date and the first lines fade, as the last ones do when pulling up."
        case .original: "Pull up: the text stays and a gradient rises with the hint. Pull down: the text follows your finger."
        case .still: "The text stays both ways; a gradient with the hint covers the top or bottom."
        case .follow: "The text follows your finger both ways; the hint shows in the gap."
        case .minimal: "The text stays both ways; only the gauge at the edge, and a tap at each step."
        }
    }
    var holdsUp: Bool { self != .follow }
    var holdsDown: Bool { self != .original && self != .follow }
    var gradient: Bool { self != .follow && self != .minimal }
    var hints: Bool { self != .minimal }
}

/// Experiment: the menu button scrolls up and fades with the first line,
/// like the date; the swipe still opens the menu. The owner may later let an
/// extra tap bring it back on a scrolled note (undecided, 2026-11-27).
enum MenuButtonAtTop {
    static let storageKey = "menuButtonAtTop"
}

/// Experiment: the size of the date at the top of a saved note.
enum DateSize: String, CaseIterable, Identifiable {
    /// Subheadline, about 15 pt.
    case standard
    /// Footnote, about 13 pt.
    case small
    /// 12 pt, the pull hints' size.
    case hint
    static let storageKey = "dateSize"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .small: "Small"
        case .hint: "Hint"
        }
    }
    var font: Font {
        switch self {
        case .standard: .subheadline
        case .small: .footnote
        case .hint: .system(size: 12)
        }
    }
}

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
