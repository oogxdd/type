import BackgroundTasks
import TypeDomain
import UIKit

private let bundleID = Bundle.main.bundleIdentifier ?? "com.digital.type.swift.dev"

/// BackgroundTasks hands a task to a handler that runs on the main queue
/// here; the task object itself is thread-safe.
private struct Handle: @unchecked Sendable { let task: BGTask }

/// iOS wakes Type later to sync what did not reach the desktop before it was
/// suspended (`BGAppRefreshTask`). iOS picks the moment, often hours later,
/// and never after a force quit. Registered with BackgroundTasks directly
/// rather than SwiftUI's `.backgroundTask`, whose late registration crashed
/// some iOS 18 launches, so the handler also works when the wake launches
/// Type without a window.
///
/// To try it on a device, pause in the debugger after leaving Type and run:
/// `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.digital.type.swift.dev.sync"]`
@MainActor enum SyncWake {
    static let identifier = "\(bundleID).sync"

    /// At launch, before it finishes, as iOS requires.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            let handle = Handle(task: task)
            MainActor.assumeIsolated {
                let work = Task { handle.task.setTaskCompleted(success: await run()) }
                // Out of time: stop waiting; what is still owed asks again.
                handle.task.expirationHandler = { work.cancel() }
            }
        }
    }

    /// The wake: the notes sync only (recordings wait for the app), within
    /// the time iOS gives. True when nothing is owed any more.
    private static func run() async -> Bool {
        let start = ContinuousClock.now
        guard let library = try? Library.open() else { return false }
        let sync = library.sync
        if sync.pairing == nil { await sync.load() }
        guard sync.pairing != nil, !(await sync.isLocked()) else {
            cancel()
            return true
        }
        // A wake that launched Type has not suspended its timers yet.
        if UIApplication.shared.applicationState == .background { sync.auto.suspend() }
        sync.skipsRecordings = true
        // Transcripts AssemblyAI finished while Type was suspended go out
        // with this sync (does nothing unless this phone transcribes).
        let transcripts = Task { await library.transcription.resumeTranscriptions() }
        await BackgroundSave.wait(for: transcripts, within: .seconds(10))
        let work = Task { await sync.auto.syncWhenWoken() }
        await BackgroundSave.wait(for: work, within: BackgroundSave.budget - start.duration(to: .now))
        sync.skipsRecordings = false
        update(sync)
        return !sync.auto.isOwed
    }

    /// Ask for a wake while something is owed; drop the request otherwise.
    static func update(_ sync: LibrarySync) {
        switch BackgroundRefresh.request(paired: sync.pairing != nil, owed: sync.auto.isOwed) {
        case .submit:
            let request = BGAppRefreshTaskRequest(identifier: identifier)
            request.earliestBeginDate = Date(timeIntervalSinceNow: BackgroundRefresh.delay)
            // Refused on the simulator, or when Background App Refresh is off.
            try? BGTaskScheduler.shared.submit(request)
        case .cancel:
            cancel()
        }
    }

    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
}

/// Keeps a Sync now going after the user leaves, on iOS 26: a continued
/// processing task, which the system shows with its progress and the user
/// can stop. Earlier iOS has only the time each recordings pass asks for
/// (`BackgroundTime`, about 30 s); what does not finish stays on the phone
/// and goes with the next sync.
@MainActor final class ContinuedSync {
    private let title: String
    private var task: BGTask?
    private var result: Bool?
    private var subtitle = SyncStage.connecting.label
    private var done: Int64 = 0

    private init(title: String) { self.title = title }

    /// Submitted on the tap, from the foreground. Nil before iOS 26 or when
    /// iOS will not run it now; the sync goes on either way.
    static func start(desktop: String?) -> ContinuedSync? {
        guard #available(iOS 26, *), UIApplication.shared.applicationState == .active else { return nil }
        let keep = ContinuedSync(title: "Syncing with \(desktop ?? "your computer")")
        // One identifier per request (`<bundle>.sync-now.*` in Info.plist),
        // each registered once: iOS stops an app that registers one twice.
        let identifier = "\(bundleID).sync-now.\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak keep] task in
            let handle = Handle(task: task)
            MainActor.assumeIsolated {
                if let keep { keep.attach(handle.task) } else { handle.task.setTaskCompleted(success: true) }
            }
        }
        guard registered else { return nil }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: keep.title, subtitle: keep.subtitle)
        request.strategy = .fail
        do { try BGTaskScheduler.shared.submit(request) } catch { return nil }
        return keep
    }

    /// The sync's real step, for the system's progress display.
    func show(_ activity: SyncActivity?) {
        guard let activity else { return }
        subtitle = activity.current.label
        done = Int64((activity.overall * 100).rounded())
        apply()
    }

    func finish(success: Bool) {
        guard result == nil else { return }
        result = success
        guard let task else { return }
        if success { done = 100; apply() }
        task.setTaskCompleted(success: success)
        self.task = nil
    }

    private func attach(_ task: BGTask) {
        if let result { task.setTaskCompleted(success: result); return }
        self.task = task
        // Stopped by the user or by iOS: the Rust work goes on until Type is
        // suspended; unfinished recordings retry with the next sync.
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.finish(success: false) }
        }
        apply()
    }

    private func apply() {
        guard #available(iOS 26, *), let task = task as? BGContinuedProcessingTask else { return }
        if task.progress.totalUnitCount != 100 { task.progress.totalUnitCount = 100 }
        if task.progress.completedUnitCount != done { task.progress.completedUnitCount = done }
        if task.subtitle != subtitle { task.updateTitle(title, subtitle: subtitle) }
    }
}
