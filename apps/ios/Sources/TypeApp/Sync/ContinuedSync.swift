import BackgroundTasks
import TypeDomain
import UIKit

/// Keeps a Sync now going after the user leaves, on iOS 26: a continued
/// processing task, which the system shows with its progress and the user
/// can stop. Earlier iOS has only the time each recordings pass asks for
/// (`BackgroundGrace`, about 30 s); what does not finish stays on the phone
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
        let identifier = "\(backgroundTaskPrefix).sync-now.\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak keep] task in
            let handle = BackgroundTaskHandle(task: task)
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
