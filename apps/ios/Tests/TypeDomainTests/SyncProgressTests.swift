import Foundation
import Testing
@testable import TypeDomain

private let t0 = Date(timeIntervalSinceReferenceDate: 2_000_000)
private let hold = SyncProgress.hold

private func receiving(_ done: Int, of total: Int) -> TransferProgress {
    TransferProgress(phase: "receiving", objects_done: done, objects_total: total)
}

@Test func aFastSyncStillShowsEachStepForAMoment() {
    var progress = SyncProgress(at: t0, recordings: false)
    progress.observe(receiving(1, of: 4), at: t0 + 0.05)
    progress.observe(TransferProgress(phase: "pushing"), at: t0 + 0.1)
    progress.notesSynced(at: t0 + 0.15)
    #expect(progress.activity(at: t0 + 0.1)?.current == .connecting)
    #expect(progress.activity(at: t0 + hold + 0.01) == SyncActivity(
        stages: [.connecting, .gettingChanges, .sendingChanges], current: .gettingChanges, fraction: 1))
    #expect(progress.activity(at: t0 + 2 * hold + 0.01)?.current == .sendingChanges)
    #expect(progress.activity(at: t0 + 3 * hold + 0.01) == nil)
}

@Test func stepsSeenTooFastAreStillShownAsDone() {
    // Nothing to fetch or send: only the connection was ever seen.
    var progress = SyncProgress(at: t0, recordings: false)
    progress.notesSynced(at: t0 + 2)
    #expect(progress.activity(at: t0 + 1.9)?.current == .connecting)
    #expect(progress.activity(at: t0 + 2.1)?.current == .gettingChanges)
    #expect(progress.activity(at: t0 + 2 + hold + 0.1)?.current == .sendingChanges)
    #expect(progress.activity(at: t0 + 2 + 2 * hold + 0.1) == nil)
}

@Test func aFetchIsConnectingUntilTheDesktopAnswers() {
    var progress = SyncProgress(at: t0, recordings: true)
    // Core says "receiving" before the tunnel and SSH are up.
    progress.observe(receiving(0, of: 0), at: t0 + 1)
    #expect(progress.activity(at: t0 + 3)?.current == .connecting)
    #expect(progress.activity(at: t0 + 3)?.fraction == nil)
    progress.observe(TransferProgress(phase: "receiving", remote_text: "Counting objects"), at: t0 + 4)
    #expect(progress.activity(at: t0 + 4)?.current == .gettingChanges)
    #expect(progress.activity(at: t0 + 4)?.fraction == nil)
}

@Test func barsFollowObjectCountsAndOnlyMoveForward() {
    var progress = SyncProgress(at: t0, recordings: true)
    progress.observe(receiving(3, of: 9), at: t0 + 5)
    let shown = progress.activity(at: t0 + 5)
    #expect(shown?.current == .gettingChanges)
    #expect(shown?.fraction == 3.0 / 9)
    #expect(shown?.stages == SyncStage.allCases)
    progress.observe(receiving(9, of: 9), at: t0 + 6)
    // Indexing counts again from zero; the bar stays full.
    progress.observe(TransferProgress(phase: "indexing", objects_done: 2, objects_total: 9), at: t0 + 6.1)
    #expect(progress.activity(at: t0 + 6.2)?.fraction == 1)
    progress.observe(TransferProgress(phase: "pushing", objects_done: 0, objects_total: 0), at: t0 + 7)
    #expect(progress.activity(at: t0 + 7)?.current == .sendingChanges)
    #expect(progress.activity(at: t0 + 7)?.fraction == nil)
    progress.observe(TransferProgress(phase: "pushing", objects_done: 1, objects_total: 2), at: t0 + 7.5)
    #expect(progress.activity(at: t0 + 7.5)?.fraction == 0.5)
    // Idle between fetch and push changes nothing.
    progress.observe(TransferProgress(phase: "idle"), at: t0 + 7.6)
    #expect(progress.activity(at: t0 + 7.6)?.current == .sendingChanges)
}

@Test func recordingsFollowTheNotesThenTheStepsEnd() {
    var progress = SyncProgress(at: t0, recordings: true)
    progress.observe(TransferProgress(phase: "pushing"), at: t0 + 3)
    // An older pass ending before this sync reached its recordings is not this one.
    progress.recordingsEnded(at: t0 + 3.5)
    progress.notesSynced(at: t0 + 4)
    #expect(progress.activity(at: t0 + 10)?.current == .sendingChanges)
    #expect(progress.activity(at: t0 + 10)?.fraction == 1)
    progress.recordingsBegan(at: t0 + 10)
    #expect(progress.activity(at: t0 + 10) == SyncActivity(stages: SyncStage.allCases, current: .recordings, fraction: nil))
    #expect(progress.latest?.current == .recordings)
    #expect(progress.latest?.overall == 0.75)
    progress.recordingsEnded(at: t0 + 10.1)
    #expect(progress.latest == nil)
    // A quick pass still gets its moment, shown as done.
    #expect(progress.activity(at: t0 + 10.2)?.fraction == 1)
    #expect(progress.activity(at: t0 + 10 + hold) == nil)
}

@Test func transferProgressDecodesFromCoreJSON() throws {
    let json = #"{"phase":"receiving","objects_done":3,"objects_total":9,"bytes":1200,"remote_text":""}"#
    let transfer = try JSONDecoder().decode(TransferProgress.self, from: Data(json.utf8))
    #expect(transfer == receiving(3, of: 9).with(bytes: 1200))
    #expect(try JSONDecoder().decode(TransferProgress.self, from: Data(#"{"phase":"idle"}"#.utf8)).stage == nil)
}

private extension TransferProgress {
    func with(bytes: Int) -> TransferProgress { var copy = self; copy.bytes = bytes; return copy }
}
