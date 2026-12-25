import Foundation
import Testing
@testable import TypeDomain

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
