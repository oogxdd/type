@testable import TypeDomain

// Short ways to write a library tree in the tests.

func folder(_ path: String, _ notes: [String] = [], _ children: [Folder] = []) -> Folder {
    Folder(name: path.split(separator: "/").last.map(String.init) ?? "", path: path, children: children,
           notes: notes.map { NoteEntry(name: $0, path: path.isEmpty ? $0 : "\(path)/\($0)") })
}

func entry(_ path: String) -> NoteEntry {
    NoteEntry(name: String(path.split(separator: "/").last!), path: path)
}
