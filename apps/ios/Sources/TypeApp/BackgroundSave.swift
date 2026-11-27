import UIKit
import TypeDomain

/// Leaving the foreground: save the open note and, on the way to the
/// background, sync what is owed inside the time iOS grants (about 30 s; we
/// stop waiting at 25 s). Ending the OS assertion does not cancel the Rust
/// operation, and the durable draft is written before this extra time.
@MainActor final class BackgroundSave {
    private var token: UIBackgroundTaskIdentifier = .invalid
    private var running = false
    private static let budget: Duration = .seconds(25)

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
        token = UIApplication.shared.beginBackgroundTask(withName: "Save and sync") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        Task {
            await model.flush()
            // Going inactive first and then to the background: the request
            // may arrive while the save runs.
            if let sync = pendingSync {
                pendingSync = nil
                let work = Task { await sync.auto.syncBeforeSuspend() }
                await Self.first(of: work, within: Self.budget)
            }
            end()
            running = false
        }
    }

    /// Wait for `work`, but not longer than `budget`; the work goes on.
    private static func first(of work: Task<Void, Never>, within budget: Duration) async {
        let done = Once()
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            Task { await work.value; done.run { finished.resume() } }
            Task { try? await Task.sleep(for: budget); done.run { finished.resume() } }
        }
    }

    private func end() {
        guard token != .invalid else { return }
        UIApplication.shared.endBackgroundTask(token)
        token = .invalid
    }
}

@MainActor private final class Once {
    private var used = false
    func run(_ action: () -> Void) {
        guard !used else { return }
        used = true
        action()
    }
}
