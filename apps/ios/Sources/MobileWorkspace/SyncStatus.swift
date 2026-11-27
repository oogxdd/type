import SwiftUI

/// Where sync stands, as the owner reports it (the full app's auto-sync).
/// Without it the paper keeps its own "Syncing…"/"Synced" for Sync now.
public struct SyncInfo: Equatable, Sendable {
    public var paired: Bool
    public var desktop: String?
    /// "Saved on phone", "Syncing…", "Waiting for computer", "Synced".
    public var state: String?
    /// Git transfer progress while syncing ("Receiving 3 of 9").
    public var progress: String?
    public var lastSynced: Date?
    /// Why the last sync failed and what to do, while waiting.
    public var problem: String?
    public var hint: String?
    /// The recordings line ("Recordings transferred").
    public var recordings: String?

    public init(paired: Bool, desktop: String? = nil, state: String? = nil, progress: String? = nil,
                lastSynced: Date? = nil, problem: String? = nil, hint: String? = nil, recordings: String? = nil) {
        self.paired = paired; self.desktop = desktop; self.state = state; self.progress = progress
        self.lastSynced = lastSynced; self.problem = problem; self.hint = hint; self.recordings = recordings
    }
}

/// The quiet status under the Sync rows: state (with progress or when it
/// last synced), what to do when waiting, and the recordings line.
struct SyncStatusLines: View {
    let info: SyncInfo
    var font: Font = .footnote

    var body: some View {
        // Relative times refresh on their own, a minute at a time.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 3) {
                if let headline = headline(context.date) { Text(headline) }
                if let problem = info.problem {
                    Text(info.hint ?? problem).foregroundStyle(.tertiary)
                        .accessibilityHint(problem)
                }
                if let recordings = info.recordings { Text(recordings) }
            }
            .font(font).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func headline(_ now: Date) -> String? {
        guard info.paired else { return nil }
        var parts: [String] = []
        if let state = info.state { parts.append(info.progress.map { "\(state) \($0)" } ?? state) }
        if info.state != "Syncing…", let last = info.lastSynced {
            let ago = now.timeIntervalSince(last) < 60 ? "just now"
                : last.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
            parts.append(info.state == "Synced" ? ago : "last synced \(ago)")
        }
        if parts.isEmpty { return info.desktop }
        return parts.joined(separator: " · ")
    }
}
