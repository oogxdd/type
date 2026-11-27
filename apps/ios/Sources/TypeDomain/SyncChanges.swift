import Foundation

/// What a sync cycle changed on disk, from core's `GitSyncCycleResult`.
public struct SyncChanges: Decodable, Sendable, Equatable {
    public struct FolderPatch: Decodable, Sendable, Equatable {
        public let path: String
        public let exists: Bool
        public let folder_order: [String]
        public let note_order: [String]
        public init(path: String, exists: Bool, folder_order: [String] = [], note_order: [String] = []) {
            self.path = path; self.exists = exists; self.folder_order = folder_order; self.note_order = note_order
        }
    }

    public let changed_paths: [String]
    /// Too much changed to patch: read the whole library again.
    public let reset_required: Bool
    public let tree_patch: [FolderPatch]
    /// Notes that exist after the cycle among the changed paths.
    public let entries: [NoteEntry]
    public let removed_paths: [String]
    /// The pull landed but sending failed; the changes above still apply.
    public let push_error: String?

    public init(changed_paths: [String] = [], reset_required: Bool = false, tree_patch: [FolderPatch] = [],
                entries: [NoteEntry] = [], removed_paths: [String] = [], push_error: String? = nil) {
        self.changed_paths = changed_paths; self.reset_required = reset_required; self.tree_patch = tree_patch
        self.entries = entries; self.removed_paths = removed_paths; self.push_error = push_error
    }

    /// Changed notes the library shows (no dot entries or internal folders).
    public var notePaths: [String] {
        changed_paths.filter { $0.hasSuffix(".md") && Self.visible($0) }
    }

    public var isEmpty: Bool {
        !reset_required && notePaths.isEmpty && removed_paths.isEmpty && !tree_patch.contains { Self.visible($0.path) }
    }

    static let hidden: Set<String> = ["_system/agent", "_system/me", "_system/reviews", "_system/_attachments",
                                      "_system/_handwriting", "_system/_recordings"]

    static func visible(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains(where: { $0.hasPrefix(".") }) { return false }
        return !parts.indices.contains { hidden.contains(parts[0...$0].joined(separator: "/")) }
    }
}

private func parent(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    return String(path[..<slash])
}

private func lastComponent(_ path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? path
}

extension Folder {
    /// The tree after a sync, from the changed entries and their folders'
    /// order files, without reading the disk (React Native's
    /// `applySyncTreePatch`). Stream stays newest first.
    public func applying(_ changes: SyncChanges) -> Folder {
        var patches = Dictionary(changes.tree_patch.filter { SyncChanges.visible($0.path) }.map { ($0.path, $0) },
                                 uniquingKeysWith: { $1 })
        let entries = changes.entries.filter { SyncChanges.visible($0.path) }
        // A note that exists is newer evidence than an absent ancestor.
        for entry in entries {
            var dir = parent(entry.path)
            while !dir.isEmpty {
                if let patch = patches[dir], !patch.exists {
                    patches[dir] = .init(path: dir, exists: true, folder_order: patch.folder_order, note_order: patch.note_order)
                }
                dir = parent(dir)
            }
        }
        let additions = Dictionary(grouping: entries, by: { parent($0.path) })
        let removed = Set(changes.removed_paths)

        func visit(_ node: Folder) -> Folder {
            let patch = patches[node.path]
            var notes = node.notes.filter { !removed.contains($0.path) }
            let known = Set(notes.map(\.path))
            let added = (additions[node.path] ?? []).filter { !known.contains($0.path) }
            notes += added
            var children = node.children.filter { patches[$0.path]?.exists != false }.map(visit)
            let present = Set(children.map(\.path))
            for candidate in patches.values.sorted(by: { $0.path < $1.path })
            where !candidate.path.isEmpty && candidate.exists && parent(candidate.path) == node.path && !present.contains(candidate.path) {
                children.append(visit(Folder(name: lastComponent(candidate.path), path: candidate.path, children: [], notes: [])))
            }
            if patch != nil || additions[node.path] != nil {
                let stream = node.path == "_system/stream"
                if !stream || !added.isEmpty { notes = ordered(notes, patch?.note_order ?? [], newestFirst: stream) }
                children = ordered(children, patch?.folder_order ?? [])
            }
            return notes == node.notes && children == node.children ? node
                : Folder(name: node.name, path: node.path, children: children, notes: notes)
        }
        return visit(self)
    }
}

/// Core's order: listed names first in the order file's order, the rest by
/// name; Stream by name, newest first.
private func ordered<T: Named>(_ items: [T], _ order: [String], newestFirst: Bool = false) -> [T] {
    let positions = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    return items.enumerated().sorted { a, b in
        if !newestFirst {
            let left = positions[a.element.name] ?? .max, right = positions[b.element.name] ?? .max
            if left != right { return left < right }
        }
        let left = a.element.name.lowercased(), right = b.element.name.lowercased()
        if left != right { return newestFirst ? left > right : left < right }
        return a.offset < b.offset
    }.map(\.element)
}

private protocol Named { var name: String { get } }
extension NoteEntry: Named {}
extension Folder: Named {}
