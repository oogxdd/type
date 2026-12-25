// The app's sync state, as the menu and the Sync panel show it. Type fills it
// in (`LibrarySync`); TypeCapture has none and keeps only a one-line status.

import Foundation

/// Where sync stands, as the owner reports it (the full app's auto-sync).
/// Without it the paper keeps its own "Syncing…"/"Synced" for Sync now.
public struct SyncInfo: Equatable, Sendable {
    /// A running sync's steps: which one it is on and how far.
    public struct Steps: Equatable, Sendable {
        /// "Connecting", "Getting changes", "Sending changes", "Recordings".
        public var titles: [String]
        public var current: Int
        /// The current step's share done, 0…1; nil when it cannot be told.
        public var fraction: Double?

        public init(titles: [String], current: Int, fraction: Double?) {
            self.titles = titles; self.current = current; self.fraction = fraction
        }
    }

    public var paired: Bool
    public var relay: Bool
    public var relayConfigured: Bool
    public var desktopConfigured: Bool
    public var desktop: String?
    /// How the phone reached the desktop last: "direct" or "via relay".
    public var route: String?
    /// "Saved on phone", "Syncing…", "Waiting for computer", "Synced".
    public var state: String?
    /// While a sync runs (held a moment each, so a quick one does not flash).
    public var steps: Steps?
    /// While pairing runs: the first one brings the desktop's notes.
    public var pairing: Steps?
    /// Notes the last sync brought or removed.
    public var updated: Int
    public var lastSynced: Date?
    /// Why the last sync failed and what to do, while waiting.
    public var problem: String?
    public var hint: String?
    /// The recordings line ("Recordings transferred").
    public var recordings: String?

    public init(paired: Bool, relay: Bool = false, relayConfigured: Bool = false,
                desktopConfigured: Bool = false, desktop: String? = nil, route: String? = nil, state: String? = nil,
                steps: Steps? = nil, pairing: Steps? = nil, updated: Int = 0, lastSynced: Date? = nil,
                problem: String? = nil, hint: String? = nil, recordings: String? = nil) {
        self.relay = relay
        self.relayConfigured = relayConfigured
        self.desktopConfigured = desktopConfigured
        self.paired = paired; self.desktop = desktop; self.route = route; self.state = state
        self.steps = steps; self.pairing = pairing; self.updated = updated; self.lastSynced = lastSynced
        self.problem = problem; self.hint = hint; self.recordings = recordings
    }

    /// Anything to say under the Sync rows: paired, pairing, or why
    /// pairing did not finish.
    public var hasStatus: Bool { paired || pairing != nil || problem != nil }
}
