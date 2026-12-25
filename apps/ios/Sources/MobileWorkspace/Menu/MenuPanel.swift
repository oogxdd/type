// The full-width menu under the paper: the Stream and Folders lists, the
// folder pages pushed over them, and Sync and Settings at the bottom.
// `PaperWorkspace` slides it in and owns the folder stack, because its swipe
// also goes back a folder.

import SwiftUI

/// The notes and folders an app lends the menu.
struct MenuLibrary {
    /// The notes on this device.
    let notes: () -> [NoteListItem]
    /// The library's folders; without them the Folders tab shows samples.
    let folders: (() -> FolderLibrary)?
    /// Changes whenever the owner's notes change, so an open menu relists.
    let revision: Int
    let open: (String) async -> Bool
}

private enum MenuTab: String, CaseIterable, Identifiable {
    case stream, folders
    var id: String { rawValue }
    var title: String { self == .stream ? "Stream" : "Folders" }
}

struct MenuPanel<Rows: View>: View {
    /// The app's own rows, above the tabs.
    let rows: Rows
    let library: MenuLibrary
    let sync: SyncControls
    let isOpen: Bool
    let enabled: Bool
    let paper: Color
    let insets: EdgeInsets
    let width: CGFloat
    /// Folder pages pushed from the menu; they survive closing it.
    @Binding var folderPath: [FolderRoute]
    /// How far a swipe has pulled the top folder page back.
    let folderBackDrag: CGFloat
    /// The Stream/Folders tabs, in window coordinates.
    @Binding var tabsFrame: CGRect
    let openSettings: () -> Void
    let close: () -> Void

    /// Read from `library` when the menu opens, not on every render.
    @State private var notes: [NoteListItem] = []
    @State private var folders: FolderLibrary?
    @State private var tab = MenuTab.stream
    /// The tree's open folders; like `folderPath` they survive closing.
    @State private var expandedFolders: Set<String> = ["Projects"]
    @AppStorage(NoteFilter.storageKey) private var filter = NoteFilter.active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation? { .panel(reduceMotion: reduceMotion) }
    private var shownFolders: FolderLibrary { folders ?? SampleLibrary.library }

    var body: some View {
        ZStack {
            menu
                .accessibilityHidden(!folderPath.isEmpty)
                .allowsHitTesting(folderPath.isEmpty)
            ForEach(folderPath, id: \.self) { route in
                if let folder = shownFolders.find(route.path) {
                    let top = route == folderPath.last
                    FolderPage(folder: folder, filter: $filter, expanded: $expandedFolders,
                               push: push, open: openFromFolder, back: {
                                   withAnimation(motion) { _ = folderPath.popLast() }
                               })
                        .padding(insets)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(paper)
                        .offset(x: top ? folderBackDrag : 0)
                        .transition(.offset(x: width))
                        .zIndex(Double(folderPath.firstIndex(of: route) ?? 0) + 1)
                        .allowsHitTesting(top && enabled)
                        .accessibilityHidden(!top)
                }
            }
        }
        .onChange(of: isOpen) { _, open in if open { relist() } }
        .onChange(of: library.revision) { if isOpen || !folderPath.isEmpty { relist() } }
    }

    /// The header and the bottom rows (Sync and Settings) stay put; the list
    /// between them scrolls edge to edge, so its indicator sits at the
    /// screen's right edge rather than inside the menu's margin.
    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("Menu").font(.title2.weight(.semibold))
                Spacer()
                FilterMenu(filter: $filter)
                PaperIconButton("Return to note", "xmark", action: close)
            }
            .padding(.bottom, 22)
            .padding(.horizontal, 24)
            .padding(.top, insets.top + 8)
            // The header, rows and tabs stay put; only the list scrolls.
            VStack(alignment: .leading, spacing: 0) {
                rows
                Picker("Notes", selection: $tab) {
                    ForEach(MenuTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                // Sliding between the tabs must not close the menu.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global).insetBy(dx: -4, dy: -8) } action: { tabsFrame = $0 }
                .padding(.vertical, 8)
            }
            .padding(.horizontal, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case .stream: StreamList(notes: notes, filter: filter, open: openFromStream)
                    case .folders:
                        FolderTree(root: shownFolders.root, archive: shownFolders.archive,
                                   filter: filter, expanded: $expandedFolders,
                                   push: push, open: openFromFolder)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }
            // Sync and Settings stay pinned to the bottom of the menu.
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                SyncMenuRows(sync: sync)
                Button(action: openSettings) { PanelRowLabel("Settings", icon: "gearshape") }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, max(insets.bottom, 12))
        }
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        .buttonStyle(.plain).disabled(!enabled)
    }

    private func push(_ route: FolderRoute) {
        withAnimation(motion) { folderPath.append(route) }
    }

    /// Reads the lists again and drops the pages of folders that are gone.
    private func relist() {
        notes = library.notes()
        folders = library.folders?()
        if let missing = folderPath.firstIndex(where: { shownFolders.find($0.path) == nil }) {
            folderPath.removeSubrange(missing...)
        }
    }

    /// The menu closes as the note opens beneath it, unfocused.
    private func openFromStream(_ note: NoteListItem) {
        close()
        guard !note.current else { return }
        Task { _ = await library.open(note.id) }
    }

    /// From the tree or a folder page the menu closes only once the note is open.
    private func openFromFolder(_ note: NoteListItem) {
        guard library.folders != nil else {
            // A sample note: nothing to open.
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return
        }
        if note.current { close(); return }
        Task {
            if await library.open(note.id) { close() }
        }
    }
}
