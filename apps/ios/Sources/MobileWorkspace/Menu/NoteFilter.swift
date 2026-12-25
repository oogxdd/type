// The menu's note filter (Active, All, Reviewed...) and the button that picks
// it. The menu header and every folder page show the same choice.

import SwiftUI

/// The desktop's note filter (`navigation::Filter`), with the same meanings.
/// It narrows Stream and the notes inside folders; folders always show.
enum NoteFilter: String, CaseIterable, Identifiable {
    case active, all, reviewed, unreviewed, archived, reflections
    static let storageKey = "menuFilter"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .active: "Active"
        case .all: "All"
        case .reviewed: "Reviewed"
        case .unreviewed: "Unreviewed"
        case .archived: "Archived"
        case .reflections: "Reflections"
        }
    }
    var icon: String {
        switch self {
        case .active: "circle"
        case .all: "tray.full"
        case .reviewed: "checkmark.circle"
        case .unreviewed: "circle.dashed"
        case .archived: "archivebox"
        case .reflections: "sparkles"
        }
    }
    func matches(_ note: NoteListItem) -> Bool {
        switch self {
        case .all: true
        case .active: !note.archived && !note.reflection
        case .reviewed: note.reviewed
        case .unreviewed: !note.reviewed && !note.archived
        case .archived: note.archived
        case .reflections: note.reflection
        }
    }
    /// What an empty list says under this filter.
    var empty: String {
        switch self {
        case .active, .all: "No notes"
        case .reviewed: "No reviewed notes"
        case .unreviewed: "No unreviewed notes"
        case .archived: "No archived notes"
        case .reflections: "No reflections"
        }
    }
}

/// The filter button: a native menu of the filters. The button names the
/// filter in use, so it is always clear what the lists show.
struct FilterMenu: View {
    @Binding var filter: NoteFilter
    /// The menu header's capsule; plain in a navigation bar.
    var capsule = true

    var body: some View {
        if capsule {
            // UIKit, not a SwiftUI Menu: a Menu's label was laid out again
            // only well after its menu closed, so a longer filter's title was
            // cut off for a second or two. This button retitles at once.
            FilterButton(filter: $filter)
                .fixedSize()
                .frame(height: 44)
        } else {
            Menu {
                Picker("Show", selection: $filter) {
                    ForEach(NoteFilter.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                }
            } label: {
                Label(filter.title, systemImage: "line.3.horizontal.decrease").labelStyle(.titleAndIcon)
            }
            .accessibilityLabel("Filter")
            .accessibilityValue(filter.title)
        }
    }
}

/// The menu header's filter capsule: icon and the filter in use, opening the
/// filters as a native menu from the button.
private struct FilterButton: UIViewRepresentable {
    @Binding var filter: NoteFilter

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(configuration: .plain())
        button.showsMenuAsPrimaryAction = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.accessibilityLabel = "Filter"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        var config = UIButton.Configuration.plain()
        config.title = filter.title
        config.image = UIImage(systemName: "line.3.horizontal.decrease",
                               withConfiguration: UIImage.SymbolConfiguration(scale: .small))
        config.imagePadding = 6
        config.baseForegroundColor = .label
        config.titleTextAttributesTransformer = .init { attributes in
            var attributes = attributes
            attributes.font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .medium)
            return attributes
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)
        config.background.backgroundColor = .secondarySystemBackground
        config.background.strokeColor = UIColor.label.withAlphaComponent(0.12)
        config.background.strokeWidth = 0.5
        config.cornerStyle = .capsule
        button.configuration = config
        button.accessibilityValue = filter.title
        let current = filter
        let choose = $filter
        button.menu = UIMenu(options: .singleSelection, children: NoteFilter.allCases.map { option in
            UIAction(title: option.title, image: UIImage(systemName: option.icon),
                     state: option == current ? .on : .off) { _ in choose.wrappedValue = option }
        })
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView button: UIButton, context: Context) -> CGSize? {
        CGSize(width: button.intrinsicContentSize.width, height: 38)
    }
}
