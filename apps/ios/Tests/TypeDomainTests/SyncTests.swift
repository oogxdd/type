import Foundation
import Testing
@testable import TypeDomain

// MARK: Schedule

private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

@Test func editsDebounceAndAreCappedByTheFirstEdit() {
    let policy = SyncPolicy()
    var pending = policy.next(nil, .edit, at: t0)
    #expect(pending == PendingSync(due: t0 + 45, firstEdit: t0, urgent: false))
    pending = policy.next(pending, .edit, at: t0 + 30)
    #expect(pending.due == t0 + 75)
    pending = policy.next(pending, .edit, at: t0 + 170)
    #expect(pending.due == t0 + 180)
    #expect(pending.firstEdit == t0)
}

@Test func editsNeverPostponeAnUrgentSync() {
    let policy = SyncPolicy()
    var pending = policy.next(nil, .action, at: t0)
    #expect(pending == PendingSync(due: t0 + 1.5, firstEdit: nil, urgent: true))
    pending = policy.next(pending, .edit, at: t0 + 1)
    #expect(pending.due == t0 + 1.5)
    #expect(pending.urgent)
    pending = policy.next(pending, .now, at: t0 + 1.2)
    #expect(pending.due == t0 + 1.2)
    // A later action does not move an earlier deadline either.
    pending = policy.next(pending, .action, at: t0 + 1.3)
    #expect(pending.due == t0 + 1.2)
}

@Test func retriesBackOffThenSettle() {
    let policy = SyncPolicy()
    #expect((1...8).map(policy.retryDelay) == [2, 5, 10, 30, 60, 300, 300, 300])
    #expect(policy.retryDelay(after: 0) == 2)
}

// MARK: Auto-sync

private final class Clock: @unchecked Sendable {
    var now = t0
}

private struct Offline: Error {}

@MainActor private func makeSync(_ clock: Clock, paired: Bool = true) -> AutoSync {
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

// MARK: Applying changes

private func folder(_ path: String, _ notes: [String] = [], _ children: [Folder] = []) -> Folder {
    Folder(name: path.split(separator: "/").last.map(String.init) ?? "", path: path, children: children,
           notes: notes.map { NoteEntry(name: $0, path: path.isEmpty ? $0 : "\(path)/\($0)") })
}

private func entry(_ path: String) -> NoteEntry {
    NoteEntry(name: String(path.split(separator: "/").last!), path: path)
}

@Test func treePatchAddsRemovesAndOrders() {
    let tree = folder("", [], [
        folder("Ideas", ["b.md", "c.md"]),
        folder("Old", ["x.md"]),
        folder("_system", [], [folder("_system/stream", ["2026-01-01.md", "2026-01-03.md"])]),
    ])
    let changes = SyncChanges(
        changed_paths: ["Ideas/a.md", "Ideas/c.md", "Old/x.md", "Trips/Rome/plan.md", "_system/stream/2026-01-02.md"],
        tree_patch: [
            .init(path: "", exists: true, folder_order: ["Trips", "Ideas"]),
            .init(path: "Ideas", exists: true, note_order: ["c.md", "a.md"]),
            .init(path: "Old", exists: false),
            .init(path: "Trips", exists: true),
            .init(path: "Trips/Rome", exists: true),
            .init(path: "_system", exists: true),
            .init(path: "_system/stream", exists: true),
        ],
        entries: [entry("Ideas/a.md"), entry("Ideas/c.md"), entry("Trips/Rome/plan.md"), entry("_system/stream/2026-01-02.md")],
        removed_paths: ["Old/x.md"])
    let next = tree.applying(changes)
    #expect(next.children.map(\.path) == ["Trips", "Ideas", "_system"])
    #expect(next.find("Ideas")?.notes.map(\.name) == ["c.md", "a.md", "b.md"])
    #expect(next.find("Trips/Rome")?.notes.map(\.path) == ["Trips/Rome/plan.md"])
    #expect(next.find("Old") == nil)
    #expect(next.find("_system/stream")?.notes.map(\.name) == ["2026-01-03.md", "2026-01-02.md", "2026-01-01.md"])
}

@Test func untouchedTreeStaysTheSameAndHiddenPathsDoNotCount() {
    let tree = folder("", ["a.md"])
    let changes = SyncChanges(changed_paths: ["_system/agent/memory.md", ".type/settings.json"],
                              tree_patch: [.init(path: "_system/agent", exists: true)])
    #expect(changes.isEmpty)
    #expect(tree.applying(changes) == tree)
    #expect(!SyncChanges(changed_paths: ["a.md"]).isEmpty)
    #expect(!SyncChanges(reset_required: true).isEmpty)
}

@Test func cycleResultDecodesFromCoreJSON() throws {
    let json = #"{"status":{"git_available":true},"changed_paths":["a.md"],"reset_required":false,"tree_patch":[{"path":"","exists":true,"folder_order":[],"note_order":["a.md"]}],"entries":[{"name":"a.md","path":"a.md","version":"1"}],"removed_paths":[],"push_error":"rejected"}"#
    let changes = try JSONDecoder().decode(SyncChanges.self, from: Data(json.utf8))
    #expect(changes.notePaths == ["a.md"])
    #expect(changes.push_error == "rejected")
}

// MARK: The open note during a sync

private actor Disk: NotesRepository {
    var bodies: [String: String] = [:]
    var summaryReads: [[String]] = []
    var treeReads = 0
    func tree() -> Folder { treeReads += 1; return folder("", bodies.keys.sorted()) }
    func summaries(paths: [String]) -> [NoteSummary] {
        summaryReads.append(paths)
        return paths.map { NoteSummary(path: $0, title: bodies[$0] ?? "", second_line: "", meta: nil) }
    }
    func read(path: String) -> String? { bodies[path] }
    func create(folder: String, body: String) -> String { bodies["new.md"] = body; return "new.md" }
    func write(path: String, body: String, baseline: String) throws {
        guard bodies[path] == baseline else { throw Conflict() }
        bodies[path] = body
    }
    func delete(path: String, baseline: String) { bodies[path] = nil }
    func set(_ path: String, _ body: String?) { bodies[path] = body }
    func resetReads() { summaryReads = []; treeReads = 0 }
    struct Conflict: Error {}
}

@MainActor private final class Memory: DraftRecovery {
    var draft: Draft?
    func load() -> Draft? { draft }
    func store(_ draft: Draft?) { self.draft = draft }
}

private let touched = SyncChanges(changed_paths: ["note.md"], entries: [entry("note.md")])

@MainActor private func opened(_ body: String) async -> (NotesModel, Disk) {
    let disk = Disk()
    await disk.set("note.md", body)
    let model = NotesModel(repository: disk, recovery: Memory())
    await model.start()
    await model.open(entry("note.md"))
    return (model, disk)
}

@MainActor @Test func applyRereadsOnlyChangedSummaries() async throws {
    let (model, disk) = await opened("One")
    await disk.set("other.md", "Other")
    await disk.resetReads()
    let revision = model.revision
    try await model.syncing {
        SyncChanges(changed_paths: ["other.md"], tree_patch: [.init(path: "", exists: true)], entries: [entry("other.md")])
    }
    #expect(await disk.treeReads == 0)
    #expect(await disk.summaryReads == [["other.md"]])
    #expect(model.tree?.notes.map(\.path) == ["note.md", "other.md"])
    #expect(model.summaries["other.md"]?.title == "Other")
    #expect(model.revision == revision + 1)
    // Nothing changed: no reads, no new revision.
    try await model.syncing { SyncChanges() }
    #expect(await disk.summaryReads.count == 1)
    #expect(model.revision == revision + 1)
    // A reset reads everything again.
    try await model.syncing { SyncChanges(reset_required: true) }
    #expect(await disk.treeReads == 1)
}

@MainActor @Test func editsTypedDuringTheCycleWaitAndAreSavedAfter() async throws {
    let (model, disk) = await opened("One")
    var during: String?
    try await model.syncing {
        model.edit("One two")
        // The debounced save would land now; it waits for the cycle.
        try await Task.sleep(for: .milliseconds(600))
        during = await disk.read(path: "note.md")
        return SyncChanges()
    }
    #expect(during == "One")
    _ = await model.flush()
    #expect(await disk.read(path: "note.md") == "One two")
    #expect(model.draft?.isDirty == false)
}

@MainActor @Test func theDraftIsBackBeforeTheLibraryIsRead() async throws {
    let disk = Disk()
    await disk.set("note.md", "One")
    let recovery = Memory()
    recovery.draft = Draft(folder: "_system/stream", body: "Unsaved", baseline: "")
    let model = NotesModel(repository: disk, recovery: recovery)
    model.restore()
    #expect(model.draft?.body == "Unsaved")
    #expect(model.tree == nil)
    #expect(await disk.treeReads == 0)
    await model.refresh()
    #expect(model.tree?.notes.map(\.path) == ["note.md"])
}

@MainActor @Test func aCleanNoteIsLeftWithoutWaitingForTheCycle() async throws {
    let (model, _) = await opened("One")
    var leave: Task<Bool, Never>?
    var leftDuring = false
    try await model.syncing {
        leave = Task { await model.close() }
        for _ in 0..<200 where model.draft != nil { try await Task.sleep(for: .milliseconds(5)) }
        leftDuring = model.draft == nil
        return SyncChanges()
    }
    #expect(leftDuring)
    #expect(await leave?.value == true)
}

@MainActor @Test func incomingEqualToTheDraftOnlyMovesTheBaseline() async throws {
    let (model, disk) = await opened("One")
    model.edit("Same")
    try await model.syncing {
        await disk.set("note.md", "Same")
        return touched
    }
    #expect(model.incoming == nil)
    #expect(model.draft == Draft(path: "note.md", folder: "", body: "Same", baseline: "Same"))
}

@MainActor @Test func conflictOffersKeepMineOrTakeTheirs() async throws {
    let (model, disk) = await opened("One")
    try await model.syncing {
        model.edit("Mine")
        await disk.set("note.md", "Theirs")
        return touched
    }
    #expect(model.incoming == "Theirs")
    #expect(model.draft?.body == "Mine")
    #expect(model.error != nil)
    // Saves wait for the choice instead of failing on the disk.
    #expect(await model.flush() == false)
    #expect(await disk.read(path: "note.md") == "Theirs")
    await model.keepMine()
    #expect(model.incoming == nil)
    #expect(await disk.read(path: "note.md") == "Mine")

    model.edit("Mine again")
    await disk.set("note.md", "Theirs again")
    // A plain save that meets a changed disk offers the same choice.
    #expect(await model.flush() == false)
    #expect(model.incoming == "Theirs again")
    model.takeTheirs()
    #expect(model.draft == Draft(path: "note.md", folder: "", body: "Theirs again", baseline: "Theirs again"))
    #expect(model.error == nil)
}

@MainActor @Test func aNoteDeletedElsewhereWhileEditedIsKeptAsANewNote() async throws {
    let (model, disk) = await opened("One")
    try await model.syncing {
        model.edit("Still writing")
        await disk.set("note.md", nil)
        return SyncChanges(changed_paths: ["note.md"], removed_paths: ["note.md"])
    }
    #expect(model.draft?.path == nil)
    _ = await model.flush()
    #expect(await disk.read(path: "new.md") == "Still writing")
}
