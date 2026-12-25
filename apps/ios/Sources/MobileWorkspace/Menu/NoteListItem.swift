// One note as the menu lists it. Each app maps its own notes to this type:
// Type from the library's summaries, TypeCapture from its queued pages.

import Foundation

/// A note on this device, as the menu lists it. The app supplies these.
public struct NoteListItem: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let detail: String?
    public let date: Date?
    public let audio: Bool
    /// The page open in the editor.
    public let current: Bool
    /// Frontmatter markers the menu filter reads (`archived_ms`,
    /// `reviewed_ms`, `reflection: true`). Capture pages have none.
    public let archived: Bool
    public let reviewed: Bool
    public let reflection: Bool
    public init(id: String, title: String, detail: String?, date: Date?, audio: Bool, current: Bool,
                archived: Bool = false, reviewed: Bool = false, reflection: Bool = false) {
        self.id = id; self.title = title; self.detail = detail
        self.date = date; self.audio = audio; self.current = current
        self.archived = archived; self.reviewed = reviewed; self.reflection = reflection
    }

    /// Title and second line from a note's first non-empty lines.
    public static func lines(of body: String) -> (title: String?, detail: String?) {
        let lines = body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { String($0.prefix(120)) }
        return (lines.first, lines.dropFirst().first)
    }
}
