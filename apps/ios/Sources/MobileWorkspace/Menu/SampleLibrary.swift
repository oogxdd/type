// Made-up folders for an app that has none of its own. TypeCapture keeps a
// queue of pages and no folders, so its Folders tab shows these. Type always
// supplies its real library.

import Foundation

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
