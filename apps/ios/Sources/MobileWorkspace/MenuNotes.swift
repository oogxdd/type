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
    public init(id: String, title: String, detail: String?, date: Date?, audio: Bool, current: Bool) {
        self.id = id; self.title = title; self.detail = detail
        self.date = date; self.audio = audio; self.current = current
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

/// The notes on this device, newest first. Tapping one opens it.
struct StreamList: View {
    let notes: [NoteListItem]
    let open: (NoteListItem) -> Void

    var body: some View {
        if notes.isEmpty {
            Text("No notes on this phone yet.")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 96)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(notes) { note in
                    Button { open(note) } label: { row(note) }
                        .buttonStyle(.plain)
                    Divider()
                }
            }
        }
    }

    private func row(_ note: NoteListItem) -> some View {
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

/// Placeholder: sample nested folders, only to see how a tree feels here.
struct DemoFolders: View {
    struct Node: Identifiable {
        let name: String
        var notes = 0
        var children: [Node] = []
        var id: String { name }
    }

    private static let sample: [Node] = [
        Node(name: "Projects", notes: 3, children: [
            Node(name: "Type", notes: 12, children: [
                Node(name: "iOS", notes: 7), Node(name: "Desktop", notes: 9),
                Node(name: "Sync", notes: 4, children: [Node(name: "Pairing", notes: 2)]),
            ]),
            Node(name: "House", notes: 5),
        ]),
        Node(name: "Reading", notes: 2, children: [
            Node(name: "Books", notes: 14), Node(name: "Articles", notes: 31),
        ]),
        Node(name: "Journal", children: [
            Node(name: "2026", children: [Node(name: "November", notes: 18), Node(name: "October", notes: 22)]),
            Node(name: "2025", notes: 140),
        ]),
        Node(name: "Ideas", notes: 27),
        Node(name: "Inbox", notes: 6),
    ]

    @State private var expanded: Set<String> = ["Projects"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Self.sample) { rows($0, depth: 0) }
        }
    }

    private func rows(_ node: Node, depth: Int) -> AnyView {
        let open = expanded.contains(node.name)
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if open { expanded.remove(node.name) } else { expanded.insert(node.name) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .opacity(node.children.isEmpty ? 0 : 1)
                        .frame(width: 12)
                    Image(systemName: open && !node.children.isEmpty ? "folder.fill" : "folder")
                        .foregroundStyle(.secondary)
                    Text(node.name)
                    Spacer()
                    if node.notes > 0 {
                        Text("\(node.notes)").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .padding(.leading, CGFloat(depth) * 20)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(node.children.isEmpty ? "" : open ? "Expanded" : "Collapsed")
            if open {
                ForEach(node.children) { rows($0, depth: depth + 1) }
            }
        })
    }
}
