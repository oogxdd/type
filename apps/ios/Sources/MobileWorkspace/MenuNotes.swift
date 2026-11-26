import SwiftUI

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

enum MenuTab: String, CaseIterable, Identifiable {
    case stream, folders
    var id: String { rawValue }
    var title: String { self == .stream ? "Stream" : "Folders" }
}

/// A menu swipe and the row under the finger see the same touch; the row's
/// tap must not open a note when the touch was a swipe (React Native's
/// `pressWasSwipe`). Taps count again a moment after the swipe ends.
@MainActor final class SwipeGate {
    nonisolated init() {}
    var swiping = false
    var endedAt: TimeInterval = 0
    var allowsPress: Bool { !swiping && CACurrentMediaTime() - endedAt > 0.3 }
}

extension EnvironmentValues {
    @Entry var swipeGate = SwipeGate()
}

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
        Menu {
            Picker("Show", selection: $filter) {
                ForEach(NoteFilter.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
        } label: {
            if capsule {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease").imageScale(.small)
                    Text(filter.title)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(height: 38)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                .frame(height: 44)
                .contentShape(Rectangle())
                // Only the new title swaps in place, without morphing; the
                // button still slides with the menu.
                .animation(nil, value: filter)
            } else {
                Label(filter.title, systemImage: "line.3.horizontal.decrease").labelStyle(.titleAndIcon)
            }
        }
        .accessibilityLabel("Filter")
        .accessibilityValue(filter.title)
    }
}

/// The notes on this device, newest first. Tapping one opens it.
struct StreamList: View {
    let notes: [NoteListItem]
    let filter: NoteFilter
    let open: (NoteListItem) -> Void
    @Environment(\.swipeGate) private var gate

    var body: some View {
        let shown = notes.filter(filter.matches)
        if shown.isEmpty {
            Text(notes.isEmpty ? "No notes on this phone yet." : "\(filter.empty).")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 96)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { note in
                    Button { if gate.allowsPress { open(note) } } label: { NoteRow(note: note) }
                        .buttonStyle(.plain)
                    Divider()
                }
            }
        }
    }
}

/// One note: title, second line, date, and a dot on the open page.
struct NoteRow: View {
    let note: NoteListItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if note.audio {
                        Image(systemName: "waveform").font(.footnote).foregroundStyle(.secondary)
                            .accessibilityLabel("Audio")
                    }
                    Text(note.title).font(.body.weight(.medium)).lineLimit(1)
                }
                if let detail = note.detail {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                if let date = note.date {
                    Text(Self.short(date)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                if note.current {
                    Circle().fill(.tint).frame(width: 6, height: 6).accessibilityLabel("Open")
                }
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Time today, otherwise the day.
    static func short(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
                ? date.formatted(.dateTime.day().month(.abbreviated))
                : date.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits))
    }
}
