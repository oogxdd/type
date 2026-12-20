import Foundation
import TypeDomain
import TypeCoreAdapter
import TypeCoreBindings

/// Runs against the real Rust adapter in a fresh fixture, never a personal profile.
@main struct CoreSmoke {
    static func main() async throws {
        let files = FileManager.default
        let fixture = files.temporaryDirectory.appendingPathComponent("type-swift-smoke-\(UUID())")
        let root = fixture.appendingPathComponent("notes")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("NOTES_ROOT", root.path, 1)
        defer { try? files.removeItem(at: fixture) }
        let repository = try RustNotesRepository(appData: fixture.appendingPathComponent("app"),
                                                 documents: fixture.appendingPathComponent("Documents"))
        struct Relay: Decodable { let configured: Bool; let enabled: Bool; let revision: UInt64 }
        let status = try await mailboxSync(argsJson: #"{"action":"status"}"#)
        let relay = try JSONDecoder().decode(Relay.self, from: Data(status.utf8))
        precondition(!relay.configured && !relay.enabled && relay.revision == 0)
        do {
            _ = try await mailboxSync(argsJson: #"{"action":"background_sync"}"#)
            fatalError("An unpaired library cannot send recordings")
        } catch CoreError.Failure(let message) {
            precondition(message.contains("No sync peer configured"))
        }
        let path = try await repository.create(folder: "_system/stream", body: "Привет 👋\n日本語")
        let body = try await repository.read(path: path)
        precondition(body == "Привет 👋\n日本語")
        let file = root.appendingPathComponent(path)
        let original = try String(contentsOf: file, encoding: .utf8)
        let withUnknown = original.replacingOccurrences(of: "---\n", with: "---\ncustom_field: keep-me\n",
                                                        range: original.range(of: "---\n"))
        try withUnknown.write(to: file, atomically: true, encoding: .utf8)
        try await repository.write(path: path, body: "Changed", baseline: body!)
        let saved = try String(contentsOf: file, encoding: .utf8)
        precondition(saved.contains("custom_field: keep-me"))
        do {
            try await repository.write(path: path, body: "Overwrite", baseline: body!)
            fatalError("Stale baseline must fail")
        } catch { /* expected conflict */ }
        let afterConflict = try await repository.read(path: path)
        precondition(afterConflict == "Changed")
        let tree = try await repository.tree()
        precondition(tree.find("_system/stream")?.notes.contains { $0.path == path } == true)
        let summaries = try await repository.summaries(paths: [path])
        precondition(summaries.first?.title == "Changed")
        try await repository.delete(path: path, baseline: "Changed")
        let missing = try await repository.read(path: path)
        precondition(missing == nil)
        try await syncCycle(fixture: fixture, root: root, repository: repository)
        print("Swift → UniFFI → Rust passed: Unicode, tree, summaries, frontmatter, checked writes/deletes, missing reads, sync cycle changes")
    }

    /// A desktop commit reaches the phone through `gitSyncCycle`, and the
    /// cycle's changes patch the phone's tree into what the disk now holds.
    static func syncCycle(fixture: URL, root: URL, repository: RustNotesRepository) async throws {
        let remote = fixture.appendingPathComponent("desktop.git").path
        let desktop = fixture.appendingPathComponent("desktop").path
        func git(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "user.name=Smoke", "-c", "user.email=smoke@example.invalid",
                                 "-c", "init.defaultBranch=main"] + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            precondition(process.terminationStatus == 0, "git \(arguments.joined(separator: " "))")
        }
        func write(_ path: String, _ body: String) throws {
            let file = URL(fileURLWithPath: desktop).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: file, atomically: true, encoding: .utf8)
        }
        try git("init", "--bare", remote)
        try git("clone", remote, desktop)
        try write("first.md", "First\n")
        try git("-C", desktop, "add", "-A")
        try git("-C", desktop, "commit", "-m", "first")
        try git("-C", desktop, "push", "origin", "HEAD:main")
        let args = String(decoding: try JSONEncoder().encode(["remote_url": remote, "branch": "main"]), as: UTF8.self)
        _ = try await connectGitRepo(argsJson: args)
        let before = try await repository.tree()
        try write("Ideas/desktop.md", "From the desktop\n")
        try git("-C", desktop, "add", "-A")
        try git("-C", desktop, "commit", "-m", "second")
        try git("-C", desktop, "push", "origin", "HEAD:main")
        let json = try await gitSyncCycle(argsJson: args)
        let changes = try JSONDecoder().decode(SyncChanges.self, from: Data(json.utf8))
        precondition(changes.push_error == nil, changes.push_error ?? "")
        precondition(changes.notePaths == ["Ideas/desktop.md"], "\(changes.changed_paths)")
        precondition(changes.entries.map(\.path) == ["Ideas/desktop.md"], "\(changes.entries)")
        let after = try await repository.tree()
        let patched = before.applying(changes)
        precondition(patched.find("Ideas") == after.find("Ideas"), "\(patched) vs \(after)")
        precondition(patched.children.map(\.path) == after.children.map(\.path))
    }
}
