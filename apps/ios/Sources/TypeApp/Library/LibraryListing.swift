import Foundation
import MobileWorkspace
import TypeDomain

/// The library as the menu and the paper's gestures see it: Stream, the
/// folders, a note's neighbors and its date. Computed from `NotesModel` on
/// each read and never stored, so views follow the model.
@MainActor struct LibraryListing {
    let model: NotesModel
    let transcription: LibraryTranscription

    /// The open note's creation time: core's `created_ms`, else its name.
    /// Reads `openPath`, not `draft`: the view must not depend on the text.
    var openNoteDate: Date? {
        guard let path = model.openPath else { return nil }
        return model.summaries[path]?.meta?.created_ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            ?? Self.date(of: path)
    }

    /// Core names new notes with the time first: a UTC slug
    /// (`2026-11-27T07-08-45Z-title.md`, the default) or a UUIDv7.
    static func date(of path: String) -> Date? {
        let name = (path as NSString).lastPathComponent
        if let slug = slugTime.date(from: String(name.prefix(20))) { return slug }
        let hex = name.replacingOccurrences(of: "-", with: "").prefix(12)
        guard hex.count == 12, let ms = UInt64(hex, radix: 16) else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    private static let slugTime: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        return format
    }()

    /// Stream for the menu, newest first by creation time, as on the desktop.
    func stream() -> [NoteListItem] {
        (model.tree?.find("_system/stream")?.notes ?? []).map(item)
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// The menu's Folders: the user's folders in core's order (`_system`
    /// stays out of navigation) and the Archive pinned below them.
    func folders() -> FolderLibrary {
        guard let tree = model.tree else {
            return FolderLibrary(root: LibraryFolder(path: "", name: "Notes"), archive: nil)
        }
        func folder(_ node: Folder, name: String? = nil) -> LibraryFolder {
            LibraryFolder(path: node.path, name: name ?? node.name,
                          folders: node.children.map { folder($0) }, notes: node.notes.map(item))
        }
        let root = LibraryFolder(path: tree.path, name: "Notes",
                                 folders: tree.children.filter { !Self.isSystem($0.path) }.map { folder($0) },
                                 notes: tree.notes.map(item))
        return FolderLibrary(root: root, archive: tree.find("_system/archive").map { folder($0, name: "Archive") })
    }

    private static func isSystem(_ path: String) -> Bool { path == "_system" || path.hasPrefix("_system/") }

    /// A note as the menu lists it, with core's markers for the filter.
    private func item(_ note: NoteEntry) -> NoteListItem {
        let summary = model.summaries[note.path]
        let meta = summary?.meta
        // A recording without its transcript says where it stands instead.
        let transcribing = meta?.recording_audio_path == nil ? nil
            : transcription.setup.statusLine(status: meta?.transcription_status, error: meta?.transcription_error)
        return NoteListItem(id: note.path, title: summary?.title.isEmpty == false ? summary!.title : "Untitled",
                            detail: summary?.second_line.isEmpty == false ? summary?.second_line : transcribing,
                            date: meta?.created_ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
                                ?? Self.date(of: note.path),
                            audio: meta?.recording_audio_path != nil,
                            current: note.path == model.draft?.path,
                            archived: meta?.archived_ms != nil, reviewed: meta?.reviewed_ms != nil,
                            reflection: meta?.reflection == true)
    }

    /// Any listed note, by path.
    func entry(_ path: String) -> NoteEntry? {
        model.tree?.find((path as NSString).deletingLastPathComponent)?.notes.first { $0.path == path }
    }

    /// The previous note is listed after this one in its folder (Stream is
    /// newest first), the next one before it. A page that is not listed yet
    /// (new) goes back to the top of the list and has no next note.
    func neighbor(forward: Bool) -> NoteEntry? {
        guard let folder = model.openFolder, let notes = model.tree?.find(folder)?.notes else { return nil }
        let open = model.openPath
        guard let path = open, let index = notes.firstIndex(where: { $0.path == path }) else {
            return forward ? nil : notes.first { $0.path != open }
        }
        let target = forward ? index - 1 : index + 1
        return notes.indices.contains(target) ? notes[target] : nil
    }
}
