// The two controls the page and the panels share: the round icon button and
// the labelled row of the menu and the Sync panel.

import SwiftUI

/// A 38 pt circle with a hairline border inside a 44 pt target: the menu
/// button on the page and Close on the panels.
struct PaperIconButton: View {
    let label: String
    let symbol: String
    let action: () -> Void

    init(_ label: String, _ symbol: String, action: @escaping () -> Void) {
        self.label = label; self.symbol = symbol; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17))
                .frame(width: 38, height: 38)
                .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// The label of a full-width row such as Sync now or Settings.
struct PanelRowLabel: View {
    let title: String
    let icon: String

    init(_ title: String, icon: String) {
        self.title = title; self.icon = icon
    }

    var body: some View {
        Label(title, systemImage: icon)
            .imageScale(.small) // Icons a step under the title, not level with it.
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
    }
}
