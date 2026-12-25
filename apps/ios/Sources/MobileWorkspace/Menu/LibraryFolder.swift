// The folders the menu shows, as plain values. The app builds them from its
// library (`LibraryHome` in Type); the menu only reads them.

import Foundation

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
