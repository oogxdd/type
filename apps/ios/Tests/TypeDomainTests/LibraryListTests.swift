import Foundation
import Testing
@testable import TypeDomain

/// Notes with titles and file stamps; summaries capped at 200 per request,
/// as in core.
private actor Shelf: NotesRepository {
    var titles: [String: String] = [:]
    var stamped: [String: NoteStamp] = [:]
    var read: [String] = []
    var treeReads = 0
    private var clock: Int64 = 0

    func tree() -> Folder {
        treeReads += 1
        return Folder(name: "Notes", path: "", children: [],
                      notes: titles.keys.sorted().map { NoteEntry(name: $0, path: $0) })
    }
    func summaries(paths: [String]) throws -> [NoteSummary] {
        guard paths.count <= 200 else { throw TooMany() }
        read += paths
        return paths.compactMap { path in
            titles[path].map { NoteSummary(path: path, title: $0, second_line: "", meta: nil) }
        }
    }
    func stamps(paths: [String]) -> [String: NoteStamp] { stamped.filter { paths.contains($0.key) } }
    func read(path: String) -> String? { titles[path] }
    func create(folder: String, body: String) -> String { put("new.md", body); return "new.md" }
    func write(path: String, body: String, baseline: String) { put(path, body) }
    func delete(path: String, baseline: String) { titles[path] = nil; stamped[path] = nil }

    /// A file written: a new title and a new stamp.
    func put(_ path: String, _ title: String) {
        clock += 1
        titles[path] = title
        stamped[path] = NoteStamp(seconds: clock, nanoseconds: 0, size: Int64(title.utf8.count))
    }
    func forgetReads() { read = []; treeReads = 0 }
    struct TooMany: Error {}
}

private actor Kept: LibrarySnapshotStore {
    var snapshot: LibrarySnapshot?
    init(_ snapshot: LibrarySnapshot? = nil) { self.snapshot = snapshot }
    func load() -> LibrarySnapshot? { snapshot }
    func store(_ snapshot: LibrarySnapshot) { self.snapshot = snapshot }
}

@MainActor private final class NoDraft: DraftRecovery {
    func load() -> Draft? { nil }
    func store(_ draft: Draft?) {}
}

@MainActor private func launch(_ shelf: Shelf, _ kept: Kept) -> NotesModel {
    NotesModel(repository: shelf, recovery: NoDraft(), snapshots: kept, snapshotDelay: .zero)
}

/// The store gets the list a moment after it changes.
private func stored(_ kept: Kept, where done: @Sendable (LibrarySnapshot) -> Bool) async -> LibrarySnapshot? {
    for _ in 0..<200 {
        if let snapshot = await kept.snapshot, done(snapshot) { return snapshot }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return nil
}

@MainActor @Test func moreThan200NotesChangedOutsideTheEditorAllShowInTheList() async throws {
    let shelf = Shelf()
    let paths = (0..<250).map { String(format: "%03d.md", $0) }
    for path in paths { await shelf.put(path, "old") }
    let model = NotesModel(repository: shelf, recovery: NoDraft())
    await model.start()
    for path in paths { await shelf.put(path, "new") }

    await model.reloaded(paths)

    #expect(model.error == nil)
    #expect(paths.allSatisfy { model.summaries[$0]?.title == "new" })
}

@MainActor @Test func theListAsLastReadShowsBeforeTheLibraryIsRead() async throws {
    let shelf = Shelf()
    await shelf.put("a.md", "A")
    let kept = Kept()
    let first = launch(shelf, kept)
    await first.start()
    let snapshot = try #require(await stored(kept) { $0.summaries.count == 1 })
    #expect(first.tree != nil)
    await shelf.forgetReads()

    let shown = launch(shelf, Kept(snapshot))
    await shown.restoreList()

    #expect(shown.tree?.allNotePaths == ["a.md"])
    #expect(shown.summaries["a.md"]?.title == "A")
    #expect(await shelf.treeReads == 0)
}

@MainActor @Test func theNextLaunchReadsOnlyTheNotesChangedSince() async throws {
    let shelf = Shelf()
    for path in ["a.md", "b.md", "c.md"] { await shelf.put(path, path) }
    let kept = Kept()
    let first = launch(shelf, kept)
    await first.start()
    let snapshot = try #require(await stored(kept) { $0.stamps.count == 3 })
    #expect(first.tree != nil)
    await shelf.put("b.md", "B edited elsewhere")
    await shelf.put("d.md", "D")
    await shelf.forgetReads()

    let next = launch(shelf, Kept(snapshot))
    await next.restoreList()
    await next.refresh()

    #expect(Set(await shelf.read) == ["b.md", "d.md"])
    #expect(next.summaries["a.md"]?.title == "a.md")
    #expect(next.summaries["b.md"]?.title == "B edited elsewhere")
    #expect(next.summaries["d.md"]?.title == "D")
    #expect(next.tree?.allNotePaths == ["a.md", "b.md", "c.md", "d.md"])
}

@MainActor @Test func aNoteReReadWithoutItsStampIsReadAgainNextLaunch() async throws {
    let shelf = Shelf()
    for path in ["a.md", "b.md"] { await shelf.put(path, path) }
    let kept = Kept()
    let model = launch(shelf, kept)
    await model.start()
    _ = try #require(await stored(kept) { $0.stamps.count == 2 })

    // Core rewrote it (a transcript): the list reads it without a stamp.
    await model.reloaded(["a.md"])
    let snapshot = try #require(await stored(kept) { $0.stamps["a.md"] == nil })
    await shelf.forgetReads()

    let next = launch(shelf, Kept(snapshot))
    await next.restoreList()
    await next.refresh()

    #expect(await shelf.read == ["a.md"])
}

@MainActor @Test func savesBeforeTheFirstReadWaitForIt() async throws {
    let shelf = Shelf()
    await shelf.put("a.md", "A")
    let kept = Kept()
    let first = launch(shelf, kept)
    await first.start()
    let snapshot = try #require(await stored(kept) { $0.summaries.count == 1 })
    #expect(first.tree != nil)

    // A stored list shows, but the library is not read yet: an update reads
    // it all rather than patching the stored list.
    let next = launch(shelf, Kept(snapshot))
    await next.restoreList()
    await shelf.put("b.md", "B")
    next.noteChanged("b.md")
    await next.updateTouched()

    #expect(next.summaries["b.md"]?.title == "B")
    #expect(next.tree?.allNotePaths == ["a.md", "b.md"])
}
