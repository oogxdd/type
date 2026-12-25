import SwiftUI

/// Settings → AI call: which call "Call Now" starts, and for a conversation
/// an opening for the next one, if he wants one.
struct AICallTalkSection: View {
    @AppStorage(AICallMode.key) private var mode = AICallMode.assistant
    @AppStorage(AICallMode.openingKey) private var opening = ""
    @State private var openings: [AICallOpening] = []

    var body: some View {
        Section {
            Picker("Kind", selection: $mode) {
                ForEach(AICallMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if mode == .conversation, !openings.isEmpty {
                Picker("Begin with", selection: $opening) {
                    Text("Whatever comes up").tag("")
                    ForEach(openings) { Text($0.name).tag($0.name) }
                }
            }
        } footer: {
            Text(mode == .assistant ? "Answers from your notes."
                 : "For thinking aloud: come when you feel like it, stop when you like. It remembers what you talked "
                 + "about; say \u{201C}не записывай\u{201D} and that part is kept nowhere.")
        }
        .task { openings = await Self.load() }
        .onChange(of: openings) { _, openings in
            if !openings.contains(where: { $0.name == opening }) { opening = "" }
        }
    }

    @concurrent private static func load() async -> [AICallOpening] {
        guard let notes = try? await AICallNotes.open() else { return [] }
        return AICallInterview.load(notes).openings
    }
}
