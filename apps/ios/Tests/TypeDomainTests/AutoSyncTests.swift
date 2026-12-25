import Foundation
import Testing
@testable import TypeDomain

private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

private final class Clock: @unchecked Sendable {
    var now = t0
}

private struct Offline: Error {}

@MainActor private func makeSync(_ clock: Clock = Clock(), paired: Bool = true) -> AutoSync {
    let sync = AutoSync(clock: { clock.now }, sleep: { _ in try await Task.sleep(for: .seconds(100_000)) })
    sync.enabled = { paired }
    return sync
}

@MainActor @Test func editWaitsThenSyncs() async {
    let clock = Clock()
    let sync = makeSync(clock)
    var runs = 0
    sync.perform = { runs += 1 }
    sync.schedule(.edit)
    #expect(sync.state == .savedOnPhone)
    #expect(sync.pending?.due == t0 + 45)
    clock.now = t0 + 45
    await sync.fire()
    #expect(runs == 1)
    #expect(sync.state == .synced)
    #expect(sync.lastSynced == t0 + 45)
    #expect(sync.pending == nil)
}

@MainActor @Test func nothingIsScheduledWithoutAPairedDesktop() {
    let sync = makeSync(Clock(), paired: false)
    sync.schedule(.action)
    #expect(sync.pending == nil)
    #expect(sync.state == nil)
}

@MainActor @Test func failuresWaitAndRetryWithBackoff() async {
    let clock = Clock()
    let sync = makeSync(clock)
    var fail = true
    sync.perform = { if fail { throw Offline() } }
    sync.explain = { _ in "Connection timed out" }
    sync.schedule(.now)
    await sync.fire()
    #expect(sync.state == .waiting)
    #expect(sync.problem == "Connection timed out")
    #expect(sync.hint == "The remote was not reachable. Check the network connection and remote URL.")
    #expect(sync.pending?.due == t0 + 2)
    clock.now = t0 + 2
    await sync.fire()
    #expect(sync.pending?.due == t0 + 7)
    // Typing while waiting neither resets nor postpones the retry.
    sync.schedule(.edit)
    #expect(sync.pending?.due == t0 + 7)
    #expect(sync.state == .waiting)
    // A finished change starts the retries over.
    sync.schedule(.action)
    clock.now = t0 + 3
    await sync.fire()
    #expect(sync.pending?.due == t0 + 5)
    fail = false
    clock.now = t0 + 5
    await sync.fire()
    #expect(sync.state == .synced)
    #expect(sync.problem == nil)
    #expect(sync.pending == nil)
}

@MainActor @Test func callersJoinTheRunningSyncAndLaterChangesScheduleAnother() async throws {
    let clock = Clock()
    let sync = makeSync(clock)
    var runs = 0
    var gate: CheckedContinuation<Void, Never>?
    sync.perform = {
        runs += 1
        if runs == 1 { await withCheckedContinuation { gate = $0 } }
    }
    sync.schedule(.now)
    let first = Task { await sync.fire() }
    while gate == nil { await Task.yield() }
    #expect(sync.state == .syncing)
    // Sync now joins; a change made meanwhile is owed afterwards.
    let manual = Task { try await sync.syncNow() }
    sync.schedule(.edit)
    #expect(sync.state == .syncing)
    gate?.resume()
    await first.value
    try await manual.value
    // The join ran once more because an edit arrived during the first sync.
    #expect(runs == 2)
    #expect(sync.state == .synced)
}

@MainActor @Test func savesMadeBeforeTheCycleSendsAreNotOwedAgain() async {
    let sync = makeSync(Clock())
    sync.perform = {
        sync.schedule(.edit) // the cycle's own flush saved the note
        sync.cycleBegins()
    }
    sync.schedule(.now)
    await sync.fire()
    #expect(sync.pending == nil)
    #expect(sync.state == .synced)
}

@MainActor @Test func syncNowJoinsWithoutRepeatingWhenNothingChanged() async throws {
    let sync = makeSync(Clock())
    var runs = 0
    var gate: CheckedContinuation<Void, Never>?
    sync.perform = { runs += 1; await withCheckedContinuation { gate = $0 } }
    sync.schedule(.now)
    let first = Task { await sync.fire() }
    while gate == nil { await Task.yield() }
    let manual = Task { try await sync.syncNow() }
    await Task.yield()
    gate?.resume()
    await first.value
    try await manual.value
    #expect(runs == 1)
}

@MainActor @Test func manualSyncThrowsSoTheCallerCanSayWhy() async {
    let sync = makeSync(Clock())
    sync.perform = { throw Offline() }
    sync.explain = { _ in "Rejected this device's key" }
    await #expect(throws: SyncFailure(message: "Rejected this device's key",
                                      hint: "Pairing needed. Scan the QR code in desktop Settings → Sync.")) {
        try await sync.syncNow()
    }
    #expect(sync.state == .waiting)
}

@MainActor @Test func suspendedSyncsOnlyWhatIsOwed() async {
    let clock = Clock()
    let sync = makeSync(clock)
    var runs = 0
    sync.perform = { runs += 1 }
    sync.suspend()
    await sync.syncBeforeSuspend()
    #expect(runs == 0)
    sync.schedule(.edit)
    await sync.fire()
    #expect(runs == 0)
    await sync.syncBeforeSuspend()
    #expect(runs == 1)
    #expect(sync.state == .synced)
    // No timer is armed while suspended; resuming asks for a sync now.
    sync.resume()
    #expect(sync.pending?.due == t0)
}

@MainActor @Test func shortcutRequestsRelayImmediatelyAndRetriesAfterSuspension() async {
    let clock = Clock()
    let sync = makeSync(clock)
    sync.suspend()
    sync.scheduleQuickRecording(relay: false)
    #expect(sync.pending?.due == t0 + 1.5)
    sync.scheduleQuickRecording(relay: true)
    #expect(sync.pending?.due == t0)
    sync.perform = { throw Offline() }
    await sync.syncBeforeSuspend()
    #expect(sync.isOwed)
    #expect(BackgroundRefresh.request(paired: true, owed: sync.isOwed) == .submit)
    sync.perform = {}
    await sync.syncWhenWoken()
    #expect(!sync.isOwed)
    #expect(BackgroundRefresh.request(paired: true, owed: sync.isOwed) == .cancel)
    sync.resume()
    #expect(sync.pending?.due == t0)
}

// MARK: Waking in the background

@Test func aWakeIsAskedForOnlyWhileSomethingIsOwed() {
    #expect(BackgroundRefresh.request(paired: true, owed: true) == .submit)
    #expect(BackgroundRefresh.request(paired: true, owed: false) == .cancel)
    #expect(BackgroundRefresh.request(paired: false, owed: true) == .cancel)
    #expect(BackgroundRefresh.request(paired: true, locked: true, owed: true) == .cancel)
    #expect(BackgroundRefresh.delay == 15 * 60)
}

@MainActor @Test func owedCoversDueRunningAndFailedSyncs() async {
    let sync = makeSync()
    #expect(!sync.isOwed)
    sync.schedule(.edit)
    #expect(sync.isOwed)
    var gate: CheckedContinuation<Void, Never>?
    var fail = false
    sync.perform = {
        if fail { throw Offline() }
        await withCheckedContinuation { gate = $0 }
    }
    let run = Task { await sync.fire() }
    while gate == nil { await Task.yield() }
    #expect(sync.isOwed) // running
    gate?.resume()
    await run.value
    #expect(!sync.isOwed)
    fail = true
    sync.schedule(.now)
    await sync.fire()
    #expect(sync.isOwed) // waiting to retry
}

@MainActor @Test func aColdWakeSyncsOnceAndAWarmOneOnlyWhatIsOwed() async {
    let sync = makeSync()
    var runs = 0
    var finished = 0
    sync.perform = { runs += 1 }
    sync.onFinish = { finished += 1 }
    sync.suspend()
    // Launched for the wake: nothing known yet, so the request is trusted.
    await sync.syncWhenWoken()
    #expect(runs == 1)
    #expect(finished == 1)
    #expect(sync.state == .synced)
    // Woken again with nothing owed: nothing to do.
    await sync.syncWhenWoken()
    #expect(runs == 1)
    sync.schedule(.edit)
    await sync.syncWhenWoken()
    #expect(runs == 2)
    #expect(!sync.isOwed)
}

@MainActor @Test func aFailedWakeStaysOwedAndArmsNoTimerWhileSuspended() async {
    let sync = makeSync()
    sync.perform = { throw Offline() }
    sync.suspend()
    await sync.syncWhenWoken()
    #expect(sync.state == .waiting)
    #expect(sync.isOwed)
    #expect(sync.isSuspended)
    // The retry is noted but waits for the app to come back.
    #expect(sync.pending != nil)
    sync.resume()
    #expect(!sync.isSuspended)
}

@MainActor @Test func aWakeWithoutAPairedDesktopDoesNothing() async {
    let sync = makeSync(paired: false)
    var runs = 0
    sync.perform = { runs += 1 }
    await sync.syncWhenWoken()
    #expect(runs == 0)
    #expect(sync.state == nil)
}
