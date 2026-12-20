import Foundation
import Observation

/// Where the notes stand with the desktop.
public enum SyncState: Equatable, Sendable {
    /// Changes are saved on this phone and wait for the next sync.
    case savedOnPhone
    case syncing
    /// The last sync failed; it retries on its own.
    case waiting
    case synced

    public var label: String {
        switch self {
        case .savedOnPhone: "Saved on phone"
        case .syncing: "Syncing…"
        case .waiting: "Waiting for computer"
        case .synced: "Synced"
        }
    }
}

/// A failed sync in the user's words, with what to do about it.
public struct SyncFailure: LocalizedError, Equatable {
    public let message: String
    public let hint: String?
    public var errorDescription: String? {
        guard let hint, hint != message else { return message }
        return "\(message)\n\n\(hint)"
    }
}

/// Runs the sync on its own: after edits, finished changes and wakeups, with
/// retries while the computer is away (React Native's auto-sync policy).
/// One sync at a time; whoever asks while it runs joins it, and changes made
/// meanwhile schedule the next one. The app supplies the work.
@MainActor @Observable public final class AutoSync {
    public private(set) var state: SyncState?
    public private(set) var lastSynced: Date?
    /// Why the last sync failed, readable, and what to do about it.
    public private(set) var problem: String?
    public private(set) var hint: String?
    public private(set) var pending: PendingSync?
    public var isRunning: Bool { current != nil }
    /// Something has not reached the desktop yet: a sync is due, running,
    /// or the last one failed.
    public var isOwed: Bool { pending != nil || (state != nil && state != .synced) }
    /// In the background: no timers until `resume`.
    public private(set) var isSuspended = false

    /// Flush, cycle, apply. Set once by the app.
    public var perform: (@MainActor () async throws -> Void)?
    /// Whether a desktop is paired; nothing is scheduled otherwise.
    public var enabled: @MainActor () -> Bool = { false }
    /// A failure in words the user can act on.
    public var explain: @MainActor (Error) async -> String = { $0.localizedDescription }
    /// After each sync, once its state is set.
    public var onFinish: (@MainActor () -> Void)?

    private let policy: SyncPolicy
    private let clock: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var current: Task<Result<Void, Error>, Never>?
    private var failures = 0

    public init(policy: SyncPolicy = SyncPolicy(), clock: @escaping @Sendable () -> Date = Date.init,
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.policy = policy
        self.clock = clock
        self.sleep = sleep
    }

    /// Something changed (or the app woke): sync when the policy says.
    public func schedule(_ timing: SyncTiming) {
        guard enabled() else { return }
        // A finished change or a wakeup starts the retries over.
        if timing != .edit { failures = 0 }
        pending = policy.next(pending, timing, at: clock())
        if timing != .now && current == nil && state != .waiting { state = .savedOnPhone }
        arm()
    }

    /// A shortcut may have only a few seconds before suspension.
    public func scheduleQuickRecording(relay: Bool) {
        schedule(relay ? .now : .action)
    }

    /// The page was left or filed: edits waiting for their pause go soon.
    public func finishEdits() {
        if pending != nil { schedule(.action) }
    }

    /// The running sync is about to send: everything saved so far goes with
    /// it, so what was scheduled for those saves is no longer owed.
    public func cycleBegins() {
        guard current != nil else { return }
        pending = nil
    }

    /// The Sync button: join a running sync, run again if that one failed or
    /// something changed meanwhile, and throw so the caller can say why.
    public func syncNow() async throws {
        if let current, case .success = await current.value, pending == nil { return }
        if case .failure = await start().value {
            throw SyncFailure(message: problem ?? "Sync failed.", hint: hint)
        }
    }

    /// The app is going to the background: no timers while suspended.
    public func suspend() {
        isSuspended = true
        timer?.cancel()
        timer = nil
    }

    /// Before suspension: sync what is owed (after any sync in flight).
    public func syncBeforeSuspend() async {
        if let current { _ = await current.value }
        guard enabled(), isOwed else { return }
        _ = await start().value
    }

    /// Woken in the background (`BGAppRefreshTask`): sync what is owed,
    /// after any sync in flight. A process that has not synced yet was
    /// launched for this wake, which was asked for because a sync was owed.
    public func syncWhenWoken() async {
        if let current { _ = await current.value }
        guard enabled(), isOwed || (state == nil && lastSynced == nil) else { return }
        _ = await start().value
    }

    public func resume() {
        isSuspended = false
        schedule(.now)
    }

    /// The timer's job: run what is due. Tests call it to stand in for time.
    func fire() async {
        timer = nil
        guard pending != nil, !isSuspended else { return }
        _ = await start().value
    }

    private func arm() {
        timer?.cancel()
        timer = nil
        guard let pending, current == nil, !isSuspended else { return }
        let delay = max(0, pending.due.timeIntervalSince(clock()))
        let sleep = sleep
        timer = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            await self?.fire()
        }
    }

    private func start() -> Task<Result<Void, Error>, Never> {
        if let current { return current }
        timer?.cancel()
        timer = nil
        pending = nil
        state = .syncing
        let task = Task { [self] in
            let result: Result<Void, Error>
            do {
                try await perform?()
                result = .success(())
                failures = 0
                lastSynced = clock()
                problem = nil
                hint = nil
                state = pending == nil ? .synced : .savedOnPhone
            } catch {
                result = .failure(error)
                failures += 1
                let message = await explain(error)
                problem = message
                hint = SyncHint.hint(for: message)
                state = .waiting
                let retry = clock().addingTimeInterval(policy.retryDelay(after: failures))
                pending = PendingSync(due: min(pending?.due ?? retry, retry), firstEdit: pending?.firstEdit, urgent: true)
            }
            current = nil
            arm()
            onFinish?()
            return result
        }
        current = task
        return task
    }
}
