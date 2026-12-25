// What shows while the page is pulled past its first or last line: a gradient
// over the text, an arrow with what releasing does, and the gauge. Which of
// them appear depends on the pull style (Settings → Additional appearance).

import SwiftUI

/// Pulling up. React Native capture feedback: the text stays put while a
/// background gradient rises over its last lines with the hint.
struct PullUpHint: View {
    let pulls: PullState
    let turn: PageTurn
    let hasNext: Bool
    let paper: Color
    let insets: EdgeInsets
    let keyboardUp: Bool
    @AppStorage(PullStyle.storageKey) private var style = PullStyle.header

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(stops: [.init(color: paper.opacity(0), location: 0),
                                   .init(color: paper.opacity(0.88), location: 0.37),
                                   .init(color: paper, location: 0.65)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 164)
                .modifier(PullFade(pulls: pulls, up: true) { style.gradient ? PullState.reveal($0) * turn.stripOpacity : 0 })
            VStack(spacing: 7) {
                Text("↑").font(.system(size: 26, weight: .light))
                Text(title)
                    .font(.system(size: 12))
                    .padding(.horizontal, 16)
                    .multilineTextAlignment(.center)
                // Browsing: say what pulling farther does.
                if hasNext && pulls.level == 1 && !turn.active {
                    Text("Keep pulling for a new note")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(pulls.level > 0 || turn.filing || turn.steppingForward ? .primary : .secondary)
            .frame(maxWidth: .infinity, minHeight: 68)
            .padding(.bottom, 20 + (keyboardUp ? 0 : insets.bottom))
            .modifier(PullFade(pulls: pulls, up: true) { style.hints ? PullState.reveal($0) * turn.hintOpacity : 0 })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, keyboardUp ? insets.bottom : 0)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var title: String {
        if turn.filing || pulls.level == 2 || (!hasNext && pulls.level == 1) { return "Release to start a new note" }
        if !hasNext { return "Pull to start a new note" }
        return pulls.level == 1 || turn.steppingForward ? "Release to open next note" : "Pull up to open next note"
    }
}

/// Pulling down from the top: the hint shows in the gap above the text (React
/// Native's browsing), or over a gradient when the text stays put (Still). In
/// the Header style only the gradient is here; `HeaderPullHint` has the text.
struct PullDownHint: View {
    let pulls: PullState
    let turn: PageTurn
    let hasPrevious: Bool
    let viewing: Bool
    let paper: Color
    let insets: EdgeInsets
    let headerDrop: CGFloat
    @AppStorage(PullStyle.storageKey) private var style = PullStyle.header

    var body: some View {
        if style == .header {
            // The bottom strip mirrored: the first lines fade the same way
            // the last ones do when pulling up.
            gradient([.init(color: paper, location: 0),
                      .init(color: paper, location: 0.35),
                      .init(color: paper.opacity(0.88), location: 0.63),
                      .init(color: paper.opacity(0), location: 1)], height: insets.top + 130)
        }
        if style == .still {
            gradient([.init(color: paper, location: 0),
                      .init(color: paper, location: 0.55),
                      .init(color: paper.opacity(0.88), location: 0.7),
                      .init(color: paper.opacity(0), location: 1)], height: insets.top + 48 + headerDrop + 120)
        }
        PullDownMessage(pulls: pulls, turn: turn, hasPrevious: hasPrevious, viewing: viewing)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, insets.top + 48 + headerDrop)
            .modifier(PullFade(pulls: pulls, up: false) {
                style.hints && style != .header ? PullState.reveal($0) * turn.topHintOpacity : 0
            })
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func gradient(_ stops: [Gradient.Stop], height: CGFloat) -> some View {
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .modifier(PullFade(pulls: pulls, up: false) { PullState.reveal($0) * turn.topHintOpacity })
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Pulling down in the Header style: the hint sits where the date is, on a
/// blank page too. The bottom hint mirrored: same type, arrow and colors,
/// starting at the header's row and reaching a little below it.
struct HeaderPullHint: View {
    let pulls: PullState
    let turn: PageTurn
    let hasPrevious: Bool
    let viewing: Bool
    let insets: EdgeInsets

    var body: some View {
        PullDownMessage(pulls: pulls, turn: turn, hasPrevious: hasPrevious, viewing: viewing)
            .frame(maxWidth: .infinity, minHeight: 68)
            .padding(.top, insets.top + 8)
            .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
            .modifier(PullFade(pulls: pulls, up: false) { PullState.reveal($0) * turn.topHintOpacity })
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// What releasing does, or that there is nothing before this page.
private struct PullDownMessage: View {
    let pulls: PullState
    let turn: PageTurn
    let hasPrevious: Bool
    let viewing: Bool

    var body: some View {
        let ready = pulls.readyDown || turn.browsing
        VStack(spacing: 7) {
            Text(title(ready: ready))
                .font(.system(size: 12))
                .padding(.horizontal, 16)
                .multilineTextAlignment(.center)
            Text("↓").font(.system(size: 26, weight: .light))
        }
        .foregroundStyle(ready ? .primary : .secondary)
    }

    private func title(ready: Bool) -> String {
        guard hasPrevious || turn.browsing else { return viewing ? "This is the first note" : "No earlier notes" }
        return ready ? "Release to open previous note" : "Pull down to open previous note"
    }
}

/// Experiment: how far to pull, at the right edge. The Minimal style always
/// shows it; the other styles follow the Pull gauge toggle.
struct PullGauges: View {
    let pulls: PullState
    let turn: PageTurn
    let hasPrevious: Bool
    let hasNext: Bool
    let insets: EdgeInsets
    let headerDrop: CGFloat
    @AppStorage(PullGauge.storageKey) private var enabled = true
    @AppStorage(PullStyle.storageKey) private var style = PullStyle.header

    var body: some View {
        if enabled || style == .minimal {
            LivePullGauge(pulls: pulls, up: true, thresholds: hasNext ? [100, 150] : [100])
                .padding(.trailing, insets.trailing + 6)
                .padding(.bottom, insets.bottom + 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .modifier(PullFade(pulls: pulls, up: true) { min(1, $0 / 24) * turn.hintOpacity })
            LivePullGauge(pulls: pulls, up: false, thresholds: [100])
                .padding(.trailing, insets.trailing + 6)
                .padding(.top, insets.top + 60 + headerDrop)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .modifier(PullFade(pulls: pulls, up: false) { hasPrevious ? min(1, $0 / 24) * turn.topHintOpacity : 0 })
        }
    }
}
