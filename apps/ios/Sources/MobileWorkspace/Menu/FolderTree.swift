// The Folders tab: a tree of folders, and the page a folder opens on. Both use
// the same rows, so a folder page looks like the menu it was pushed from.

import SwiftUI

/// One folder: icon, name and how many notes the filter keeps inside it.
struct FolderLabel: View {
    let folder: LibraryFolder
    let filter: NoteFilter
    var icon = "folder"

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).imageScale(.small).foregroundStyle(.secondary)
            Text(folder.name).lineLimit(1)
            Spacer(minLength: 8)
            let count = folder.count(filter)
            if count > 0 {
                Text("\(count)").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The menu's Folders tab: the folder tree. The row opens a folder on its own
/// page; the chevron at the right edge expands it in place. Notes at the root
/// follow the folders, and Archive is pinned at the bottom, as on the desktop.
struct FolderTree: View {
    let root: LibraryFolder
    let archive: LibraryFolder?
    let filter: NoteFilter
    @Binding var expanded: Set<String>
    let push: (FolderRoute) -> Void
    let open: (NoteListItem) -> Void
    @Environment(\.swipeGate) private var gate

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(root.folders) { rows($0, depth: 0) }
            ForEach(root.notes.filter(filter.matches)) { note in
                Button { if gate.allowsPress { open(note) } } label: { NoteRow(note: note) }.buttonStyle(.plain)
                Divider()
            }
            if let archive {
                Button { if gate.allowsPress { push(FolderRoute(path: archive.path)) } } label: {
                    FolderLabel(folder: archive, filter: filter, icon: "archivebox")
                        .padding(.trailing, 44)
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
            }
        }
    }

    private func rows(_ folder: LibraryFolder, depth: Int) -> AnyView {
        let open = expanded.contains(folder.path)
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            // Open on the left, where the name is; expand on the far right,
            // its own 44 pt target, so the two never share a thumb.
            HStack(spacing: 0) {
                Button { if gate.allowsPress { push(FolderRoute(path: folder.path)) } } label: {
                    FolderLabel(folder: folder, filter: filter, icon: open && !folder.folders.isEmpty ? "folder.fill" : "folder")
                }
                .buttonStyle(.plain)
                if folder.folders.isEmpty {
                    Color.clear.frame(width: 44, height: 44)
                } else {
                    Button {
                        guard gate.allowsPress else { return }
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if open { expanded.remove(folder.path) } else { expanded.insert(folder.path) }
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(open ? "Collapse \(folder.name)" : "Expand \(folder.name)")
                }
            }
            .padding(.leading, CGFloat(depth) * 18)
            if open {
                ForEach(folder.folders) { rows($0, depth: depth + 1) }
            }
        })
    }
}

/// One folder on its own page, pushed from the right. It looks like the
/// menu's lists: the same paper, margins and rows, and its subfolders form
/// the same tree (row opens, right chevron expands). Swipe back to go up.
struct FolderPage: View {
    let folder: LibraryFolder
    @Binding var filter: NoteFilter
    @Binding var expanded: Set<String>
    let push: (FolderRoute) -> Void
    let open: (NoteListItem) -> Void

    let back: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Back")
                Text(folder.name).font(.headline).lineLimit(1)
                Spacer()
                FilterMenu(filter: $filter, capsule: false)
            }
            .padding(.horizontal, 16)
            entries
        }
        .tint(.primary)
    }

    private var entries: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if folder.folders.isEmpty && !folder.notes.contains(where: filter.matches) {
                    Text(folder.notes.isEmpty ? "Empty folder." : "\(filter.empty) here.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 96)
                } else {
                    FolderTree(root: folder, archive: nil, filter: filter, expanded: $expanded, push: push, open: open)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
    }
}
