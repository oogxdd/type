import BackgroundTasks
import TypeDomain
import UIKit

/// The prefix of every task identifier, as Info.plist lists them.
let backgroundTaskPrefix = Bundle.main.bundleIdentifier ?? "com.digital.type.swift.dev"

/// BackgroundTasks hands a task to a handler that runs on the main queue
/// here; the task object itself is thread-safe.
struct BackgroundTaskHandle: @unchecked Sendable { let task: BGTask }

/// iOS wakes Type later to sync what did not reach the desktop before it was
/// suspended (`BGAppRefreshTask`). iOS picks the moment, often hours later,
/// and never after a force quit. Registered with BackgroundTasks directly
/// rather than SwiftUI's `.backgroundTask`, whose late registration crashed
/// some iOS 18 launches, so the handler also works when the wake launches
/// Type without a window.
///
/// There are two wakes: `.sync` (an app refresh, about 25 s) for anything the
/// desktop has not got, and `.recordings` (a processing task with network, two
/// minutes) while a quick recording waits in `RecordingOutbox`.
///
/// To try it on a device, pause in the debugger after leaving Type and run:
/// `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.digital.type.swift.dev.sync"]`
@MainActor enum SyncWake {
    static let identifier = "\(backgroundTaskPrefix).sync"
    static let recordingIdentifier = "\(backgroundTaskPrefix).recordings"
    private static var wakeCheck: Task<Void, Never>?

    static func register() {
        register(identifier, budget: BackgroundSave.budget)
        register(recordingIdentifier, budget: .seconds(120))
    }

    private static func register(_ identifier: String, budget: Duration) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            let handle = BackgroundTaskHandle(task: task)
            MainActor.assumeIsolated {
                let work = Task { handle.task.setTaskCompleted(success: await run(budget: budget)) }
                handle.task.expirationHandler = { work.cancel() }
            }
        }
    }

    private static func run(budget: Duration) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: budget)
        defer { ensureRecordingWake() }
        guard let library = try? Library.open() else { return false }
        let sync = library.sync
        if UIApplication.shared.applicationState != .active { sync.auto.suspend() }
        if RecordingOutbox.hasPending {
            let imports = QuickRecording.filePending()
            let local = Task { _ = await imports.value }
            await BackgroundSave.wait(for: local, within: ContinuousClock.now.duration(to: deadline))
        }
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
        if !sync.connected { await sync.load() }
        sync.discardLocalRecordingDeliveries()
        guard sync.connected, !(await sync.isLocked()), !Task.isCancelled else { return false }
        if RecordingOutbox.hasPending { sync.auto.scheduleQuickRecording(relay: sync.relay) }
        sync.skipsRecordings = true
        sync.recordingDeadline = deadline
        defer {
            sync.skipsRecordings = false
            sync.recordingDeadline = nil
            update(sync)
        }
        if !sync.relay {
            let transcripts = Task { await library.transcription.resumeTranscriptions() }
            await BackgroundSave.wait(for: transcripts, within: min(.seconds(10), ContinuousClock.now.duration(to: deadline)))
        }
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
        let work = Task { await sync.auto.syncWhenWoken() }
        await BackgroundSave.wait(for: work, within: ContinuousClock.now.duration(to: deadline))
        if Task.isCancelled || ContinuousClock.now >= deadline { sync.cancelDelivery() }
        return !Task.isCancelled && !sync.auto.isOwed && !RecordingOutbox.hasPending
    }

    static func update(_ sync: LibrarySync) {
        ensureRecordingWake()
        switch BackgroundRefresh.request(paired: sync.connected, owed: sync.auto.isOwed) {
        case .submit:
            let request = BGAppRefreshTaskRequest(identifier: identifier)
            request.earliestBeginDate = Date(timeIntervalSinceNow: BackgroundRefresh.delay)
            submit(request)
        case .cancel:
            cancel()
        }
    }

    static func ensureRecordingWake() {
        guard RecordingOutbox.hasPending else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: recordingIdentifier)
            return
        }
        guard wakeCheck == nil else { return }
        wakeCheck = Task {
            defer { wakeCheck = nil }
            let pending = await BGTaskScheduler.shared.pendingTaskRequests()
            if let scope = try? await RecordingOutbox.scope(),
               !RecordingOutbox.hasPending(in: scope) { return }
            guard RecordingOutbox.hasPending,
                  !pending.contains(where: { $0.identifier == recordingIdentifier }) else { return }
            let request = BGProcessingTaskRequest(identifier: recordingIdentifier)
            request.requiresNetworkConnectivity = true
            request.earliestBeginDate = Date(timeIntervalSinceNow: BackgroundRefresh.delay)
            submit(request)
        }
    }

    private static func submit(_ request: BGTaskRequest) {
        do { try BGTaskScheduler.shared.submit(request) }
        catch {
            let error = error as NSError
            QuickRecordingLog.add("Background wake scheduling failed [\(error.domain) \(error.code)]")
        }
    }

    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
}
