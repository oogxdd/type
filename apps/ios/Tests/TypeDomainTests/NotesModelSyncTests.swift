import Foundation
import Testing
@testable import TypeDomain

// The open note while a sync cycle runs and after it.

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
