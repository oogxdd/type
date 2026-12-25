import Foundation
import TypeCoreBindings

/// Device-local state for a quick recording. Audio stays in the capture journal
/// until it is filed. An imported entry survives until its relay revision does.
///
/// In `folder`, a take `<time>-<id>.m4a` has its audio (first the `.m4a.caf`
/// journal) and an `Entry` in `.m4a.json`. `delivery` is nil until the take is
/// filed into Stream, then names the note and audio the relay has to receive.
@MainActor enum RecordingOutbox {
    /// The working folder a take belongs to. `localRoot` leaves out the app
    /// container, whose path changes when the app is updated.
    struct Scope: Equatable, Sendable {
        let profileID: String
        let root: String
        var localRoot: String {
            let container = NSHomeDirectory() + "/"
            return root.hasPrefix(container) ? String(root.dropFirst(container.count)) : root
        }
    }

    struct Delivery: Codable, Sendable {
        let id: String
        let note_path: String
        let audio_path: String
    }

    struct Entry: Codable, Sendable {
        let id: String
        let profileID: String
        let localRoot: String
        let createdMS: Int64
        var delivery: Delivery?

        func matches(_ scope: Scope) -> Bool {
            profileID == scope.profileID && localRoot == scope.localRoot
        }
    }

    static var folder: URL { Library.root.appendingPathComponent("Quick recordings", isDirectory: true) }

    static func scope() async throws -> Scope {
        struct Profile: Decodable { let id: String; let notes_root: String }
        struct Profiles: Decodable { let active_profile_id: String; let profiles: [Profile] }
        let profiles = try JSONDecoder().decode(Profiles.self, from: Data(try await getProfiles().utf8))
        guard let profile = profiles.profiles.first(where: { $0.id == profiles.active_profile_id }) else {
            throw CocoaError(.fileReadUnknown)
        }
        return Scope(profileID: profile.id, root: profile.notes_root)
    }

    static func record(_ destination: URL, scope: Scope, createdMS: Int64) throws -> Entry {
        let entry = Entry(id: UUID().uuidString.lowercased(), profileID: scope.profileID,
                          localRoot: scope.localRoot, createdMS: createdMS)
        try save(entry, for: destination)
        return entry
    }

    static func save(_ entry: Entry, for destination: URL) throws {
        try JSONEncoder().encode(entry).write(
            to: destination.appendingPathExtension("json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    static func entry(for destination: URL) throws -> Entry? {
        do {
            let data = try Data(contentsOf: destination.appendingPathExtension("json"))
            return try JSONDecoder().decode(Entry.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    /// Every take in the folder, newest first, by the `.m4a` it has or will have.
    static func destinations() throws -> [URL] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        let suffixes = [".m4a.json", ".m4a.caf"]
        return Set(names.compactMap { name -> String? in
            guard !name.hasPrefix(".") else { return nil }
            if suffixes.contains(where: { name.hasSuffix($0) }) { return String(name.dropLast(4)) }
            return name.hasSuffix(".m4a") ? name : nil
        }).sorted(by: >).map { folder.appendingPathComponent($0) }
    }

    /// Something waits here besides the take now recording. An
    /// unreadable folder counts as waiting.
    static var hasPending: Bool {
        do { return try destinations().contains { $0.path != QuickRecording.activePath } }
        catch { return true }
    }

    static func hasPending(in scope: Scope) -> Bool {
        do {
            return try destinations().contains { destination in
                guard destination.path != QuickRecording.activePath else { return false }
                return try entry(for: destination)?.matches(scope) ?? true
            }
        } catch { return true }
    }

    static func deliveries(in scope: Scope) throws -> [Delivery] {
        try destinations().compactMap { destination in
            guard let entry = try entry(for: destination), entry.matches(scope) else { return nil }
            return entry.delivery
        }
    }

    static func finish(_ ids: Set<String>, in scope: Scope) throws {
        try finish(ids, profileID: scope.profileID, localRoot: scope.localRoot)
    }

    static func finish(_ ids: Set<String>, profileID: String, localRoot: String) throws {
        guard !ids.isEmpty else { return }
        for destination in try destinations() {
            if let entry = try entry(for: destination), entry.profileID == profileID,
               entry.localRoot == localRoot, ids.contains(entry.id) {
                try remove(destination)
            }
        }
    }

    static func remove(_ destination: URL) throws {
        try removeIfPresent(destination)
        try removeIfPresent(destination.appendingPathExtension("json"))
    }

    private static func removeIfPresent(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }
}
