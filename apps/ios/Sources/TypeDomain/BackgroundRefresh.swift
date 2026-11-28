import Foundation

/// When to ask iOS to wake Type later to sync (`BGAppRefreshTask`): a
/// safety net for changes that did not reach the desktop before the app was
/// suspended. iOS picks the moment; this only says whether one is wanted.
public enum BackgroundRefresh {
    /// The earliest a wake is asked for, after leaving.
    public static let delay: TimeInterval = 15 * 60

    public enum Request: Equatable, Sendable { case submit, cancel }

    /// After leaving, after a sync, after a wake: keep a wake asked for only
    /// while something is owed. A locked library cannot sync in the
    /// background; opening Type unlocks and syncs it.
    public static func request(paired: Bool, locked: Bool = false, owed: Bool) -> Request {
        paired && !locked && owed ? .submit : .cancel
    }
}
