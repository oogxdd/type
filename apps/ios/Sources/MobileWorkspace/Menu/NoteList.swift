// The Stream tab's list and the note row it shares with the folder tree.

import SwiftUI

extension EnvironmentValues {
    /// The library is still being read at launch (the lists fill after).
    @Entry public var libraryLoading = false
}

/// The notes on this device, newest first. Tapping one opens it.
struct StreamList: View {
    let notes: [NoteListItem]
    let filter: NoteFilter
    let open: (NoteListItem) -> Void
    @Environment(\.swipeGate) private var gate
    @Environment(\.libraryLoading) private var loading

    var body: some View {
        let shown = notes.filter(filter.matches)
        if shown.isEmpty {
            Text(loading ? "Loading notes…" : notes.isEmpty ? "No notes on this phone yet." : "\(filter.empty).")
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

enum MenuTab: String, CaseIterable, Identifiable {
    case stream, folders
    var id: String { rawValue }
    var title: String { self == .stream ? "Stream" : "Folders" }
}
