import Foundation

/// When an automatic sync runs after a change, as in React Native's
/// `sync-schedule.ts` (see docs/SYNC_TIMING.md).
public enum SyncTiming: Sendable {
    /// Typing in a note that stays open.
    case edit
    /// A finished change: a page filed, a note deleted, a recording saved.
    case action
    /// App launch, return to the foreground, a retry.
    case now
}

/// The delays the scheduler uses. Tests shorten nothing: they drive the clock.
public struct SyncPolicy: Sendable {
    /// Pause after the last keystroke before typing is synced.
    public var editPause: TimeInterval = 45
    /// Continuous typing still syncs at least this often.
    public var editMaxWait: TimeInterval = 180
    /// Short grace so a burst (page filed, then a blank page) is one sync.
    public var actionDelay: TimeInterval = 1.5
    /// Quick retries while a nearby Mac wakes, then a battery-safe poll.
    public var retryDelays: [TimeInterval] = [2, 5, 10, 30, 60, 300]

    public init() {}

    /// The delay before retry number `failures` (1 for the first failure).
    public func retryDelay(after failures: Int) -> TimeInterval {
        retryDelays[max(0, min(retryDelays.count - 1, failures - 1))]
    }

    /// The next deadline after a change of `timing` at `now`, given what is
    /// already due. Edits debounce each other; nothing ever moves an urgent
    /// deadline later.
    public func next(_ pending: PendingSync?, _ timing: SyncTiming, at now: Date) -> PendingSync {
        let firstEdit = pending?.firstEdit
        switch timing {
        case .edit:
            if let pending, pending.urgent {
                return PendingSync(due: pending.due, firstEdit: firstEdit ?? now, urgent: true)
            }
            let start = firstEdit ?? now
            return PendingSync(due: min(now.addingTimeInterval(editPause), start.addingTimeInterval(editMaxWait)),
                               firstEdit: start, urgent: false)
        case .action, .now:
            let soon = now.addingTimeInterval(timing == .now ? 0 : actionDelay)
            let due = pending?.urgent == true ? min(pending!.due, soon) : soon
            return PendingSync(due: due, firstEdit: firstEdit, urgent: true)
        }
    }
}

public struct PendingSync: Equatable, Sendable {
    public var due: Date
    /// When the first unsynced edit of this batch came; caps the debounce.
    public var firstEdit: Date?
    /// An action, wakeup or retry is waiting: later edits must not postpone it.
    public var urgent: Bool
}
