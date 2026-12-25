import Foundation
import MobileWorkspace
import TypeDomain

/// Leaving the foreground: save the open note and, on the way to the
/// background, sync what is owed inside the time iOS grants (about 30 s; we
/// stop waiting at 25 s). Ending the OS assertion does not cancel the Rust
/// operation. The recovery file is brought up to date first, inside this
/// extra time, before a save that may wait for a running sync.
/// What is still owed after that asks iOS for a later wake (`SyncWake`).
@MainActor final class BackgroundSave {
    private var time: BackgroundGrace?
    private var running = false
    static let budget: Duration = .seconds(25)

    /// The owed sync, once the scene reaches the background.
    private var pendingSync: LibrarySync?

    /// `sync` when going to the background: no timers while suspended, and
    /// the owed sync runs here instead.
    func flush(_ model: NotesModel, sync: LibrarySync? = nil) {
        if let sync {
            sync.auto.suspend()
            pendingSync = sync
        }
        guard !running else { return }
        running = true
        time = BackgroundGrace("Save and sync")
        Task {
            await model.preserveDraft()
            await model.flush()
            // Going inactive first and then to the background: the request
            // may arrive while the save runs.
            if let sync = pendingSync {
                pendingSync = nil
                // Asked for first, in case iOS suspends Type before the sync ends.
                SyncWake.update(sync)
                let work = Task { await sync.auto.syncBeforeSuspend() }
                await Self.wait(for: work, within: Self.budget)
                SyncWake.update(sync)
            }
            time?.end()
            time = nil
            running = false
        }
    }

    /// Wait for `work`, but not longer than `budget` nor past this task's
    /// cancellation; the work goes on.
    static func wait(for work: Task<Void, Never>, within budget: Duration) async {
        let done = Once()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
                done.arm(finished)
                Task { await work.value; done.fire() }
                Task { try? await Task.sleep(for: budget); done.fire() }
            }
        } onCancel: {
            done.fire()
        }
    }
}

/// Resumes one waiter once, from whichever thread comes first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, Never>?
    private var fired = false

    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if fired { lock.unlock(); continuation.resume(); return }
        waiter = continuation
        lock.unlock()
    }

    func fire() {
        lock.lock()
        fired = true
        let waiter = waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume()
    }
}
