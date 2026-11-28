import SwiftUI

/// A folder as the menu browses it, shaped like the core's `FolderNode`: a
/// folder holds subfolders and notes. Subfolders come first, then the notes in
/// the folder's own order (its `.notes-order.json`), as on the desktop.
public struct LibraryFolder: Identifiable, Sendable {
    public let path: String
    public let name: String
    public var folders: [LibraryFolder] = []
    public var notes: [NoteListItem] = []
    public var id: String { path }

    public init(path: String, name: String, folders: [LibraryFolder] = [], notes: [NoteListItem] = []) {
        self.path = path; self.name = name; self.folders = folders; self.notes = notes
    }

    /// Notes here and in every folder below that the filter keeps.
    func count(_ filter: NoteFilter) -> Int {
        notes.filter(filter.matches).count + folders.reduce(0) { $0 + $1.count(filter) }
    }

    func find(_ target: String) -> LibraryFolder? {
        path == target ? self : folders.lazy.compactMap { $0.find(target) }.first
    }
}

/// What the menu's Folders tab browses: the user's folders (no `_system`)
/// and the pinned Archive.
public struct FolderLibrary: Sendable {
    public let root: LibraryFolder
    public let archive: LibraryFolder?
    public init(root: LibraryFolder, archive: LibraryFolder?) {
        self.root = root; self.archive = archive
    }

    func find(_ path: String) -> LibraryFolder? {
        root.find(path) ?? archive?.find(path)
    }
}

/// A folder page on the navigation stack, by path.
struct FolderRoute: Hashable {
    let path: String
}

/// Placeholder library: synthetic folders and notes, only to try browsing on
/// the phone. Nothing here is read from or written to disk.
enum SampleLibrary {
    private struct Spec {
        let name: String
        let notes: Int
        var children: [Spec] = []
        init(_ name: String, _ notes: Int, _ children: [Spec] = []) {
            self.name = name; self.notes = notes; self.children = children
        }
    }

    static let root = LibraryFolder(path: "", name: "Notes", folders: [
        Spec("Projects", 3, [
            Spec("Type", 6, [
                Spec("iOS", 7), Spec("Desktop", 5),
                Spec("Sync", 4, [Spec("Pairing", 2)]),
            ]),
            Spec("House", 5),
        ]),
        Spec("Reading", 2, [Spec("Books", 9), Spec("Articles", 12)]),
        Spec("Journal", 0, [
            Spec("2026", 0, [Spec("November", 11), Spec("October", 8)]),
            Spec("2025", 14),
        ]),
        Spec("Ideas", 10),
        Spec("Inbox", 6),
    ].map { build($0, parent: "") }, notes: notes(in: "", count: 2))

    /// `_system/archive`: pinned below the tree, never browsed into from it.
    static let archive = LibraryFolder(path: "_system/archive", name: "Archive",
                                       notes: notes(in: "_system/archive", count: 7))

    static let library = FolderLibrary(root: root, archive: archive)

    private static func build(_ spec: Spec, parent: String) -> LibraryFolder {
        let path = parent.isEmpty ? spec.name : "\(parent)/\(spec.name)"
        return LibraryFolder(path: path, name: spec.name,
                             folders: spec.children.map { build($0, parent: path) },
                             notes: notes(in: path, count: spec.notes))
    }

    private static let titles = [
        "Call about the lease", "Ideas for the weekend", "Questions for Monday", "Draft reply",
        "What went well", "Plan for the trip", "Pull gauge flickers", "Quotes", "Sketch of the menu",
        "Things to try", "Shopping", "Notes from the call", "Why sync waits", "Morning pages",
    ]
    private static let details = [
        "Check the dates first", "Two options, both fine", "Ask about the second draft", nil,
        "Keep it short", "Train or night bus?", "Only on the first pull", nil, "Tabs stay put",
    ]

    /// Stable synthetic notes for a folder: titles, dates and markers vary by
    /// path so folders look different, and stay the same between launches.
    private static func notes(in path: String, count: Int) -> [NoteListItem] {
        let seed = path.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 9973 }
        return (0..<count).map { index in
            let n = seed + index * 5
            return NoteListItem(
                id: "sample:\(path)/\(index)",
                title: titles[n % titles.count],
                detail: details[n % details.count],
                date: Date(timeIntervalSinceNow: -Double((seed % 40 + index * 3) * 86_400 + n % 20 * 3_600)),
                audio: n % 5 == 2, current: false,
                archived: path.hasPrefix("_system/archive") || n % 6 == 0,
                reviewed: n % 3 == 0, reflection: n % 9 == 4)
        }
    }
}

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
