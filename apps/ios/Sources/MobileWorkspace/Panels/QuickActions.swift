// The strip of actions a left swipe uncovers on a saved note. The buttons are
// placeholders for now: each only gives a light tap.

import SwiftUI

/// The actions share the strip's height on its own background, split by
/// dividers, Publish on top and Delete at the bottom.
struct QuickActions: View {
    let insets: EdgeInsets
    let width: CGFloat
    /// Experiment: the actions share the whole screen height, safe areas included.
    @AppStorage(NoteActionsStyle.fullHeightKey) private var fullHeight = false

    private struct Action {
        let title: String
        let symbol: String
        var destructive = false
    }
    private static let actions = [
        Action(title: "Publish", symbol: "globe"),
        Action(title: "Share", symbol: "square.and.arrow.up"),
        Action(title: "Move", symbol: "folder"),
        Action(title: "Archive", symbol: "archivebox"),
        Action(title: "Delete", symbol: "trash", destructive: true),
    ]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Self.actions, id: \.title) { action in
                if action.title != Self.actions[0].title { Divider() }
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: action.symbol).font(.system(size: 22))
                        Text(action.title).font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(action.destructive ? Color(uiColor: .systemRed) : .primary)
                    // Full height: every action sits the same distance below
                    // its divider, so Publish lines up with the top of the
                    // menu button (8 pt padding + 3 pt inside its 44 pt frame).
                    .padding(.top, fullHeight ? insets.top + 11 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: fullHeight ? .top : .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action.title)
                .accessibilityHint("Not available yet")
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .padding(.top, fullHeight ? 0 : insets.top)
        .padding(.bottom, fullHeight ? 0 : insets.bottom)
        .padding(.trailing, insets.trailing)
    }
}

/// The strip on a background of its own, for the styles where it slides over
/// the note (`NoteActionsStyle.overlay`, `.overlayFlat`).
struct QuickActionsOverlay: View {
    let insets: EdgeInsets
    let width: CGFloat
    /// The whole screen's width.
    let screen: CGFloat
    let flat: Bool
    let paper: Color

    var body: some View {
        QuickActions(insets: insets, width: width)
            // The background runs on past the right edge, so a
            // pull beyond the strip never shows where it ends.
            .background(alignment: .leading) {
                ZStack {
                    paper
                    // Flat: the same tint as the panels under the paper.
                    if flat { Color.black.opacity(0.08 * (1 - width / screen)) }
                }
                .frame(width: width + screen)
            }
            .overlay(alignment: .leading) {
                Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5)
            }
    }
}
