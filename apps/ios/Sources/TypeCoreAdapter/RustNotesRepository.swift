import Foundation
import TypeDomain
import TypeCoreBindings

/// `NotesRepository` over the Rust core: encodes arguments, decodes its JSON.
/// UniFFI async exports schedule filesystem work on Rust's blocking pool.
/// No Markdown/frontmatter parsing is duplicated in Swift.
public struct RustNotesRepository: NotesRepository {
    /// Starts the core; once per process.
    public init(appData: URL, documents: URL) throws {
        try FileManager.default.createDirectory(at: appData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try initCore(appDataDir: appData.path, documentsDir: documents.path)
    }

    public func tree() async throws -> Folder {
        try decode(Folder.self, await getTree())
    }

    public func summaries(paths: [String]) async throws -> [NoteSummary] {
        try decode([NoteSummary].self, await listNoteSummaries(paths: paths))
    }

    public func read(path: String) async throws -> String? {
        try await readNoteForEditing(path: path)
    }

    public func create(folder: String, body: String) async throws -> String {
        struct Args: Encodable { let folder_path: String; let content: String }
        struct Created: Decodable { let path: String }
        let args = try JSONEncoder().encode(Args(folder_path: folder, content: body))
        return try decode(Created.self, await createNote(argsJson: String(decoding: args, as: UTF8.self))).path
    }

    public func write(path: String, body: String, baseline: String) async throws {
        try await writeNoteChecked(path: path, content: body, baseline: baseline)
    }

    public func delete(path: String, baseline: String) async throws {
        try await deleteNoteChecked(path: path, baseline: baseline)
    }

    /// `stat` of each note under the active profile's root: thousands take
    /// a fraction of a second, against seconds to read their summaries.
    public func stamps(paths: [String]) async throws -> [String: NoteStamp] {
        struct Profile: Decodable { let id: String; let notes_root: String }
        struct Profiles: Decodable { let active_profile_id: String; let profiles: [Profile] }
        let profiles = try decode(Profiles.self, await getProfiles())
        guard let root = profiles.profiles.first(where: { $0.id == profiles.active_profile_id })?.notes_root
        else { return [:] }
        let base = URL(fileURLWithPath: root, isDirectory: true)
        var stamps: [String: NoteStamp] = [:]
        stamps.reserveCapacity(paths.count)
        var info = stat()
        for path in paths where stat(base.appendingPathComponent(path).path, &info) == 0 {
            stamps[path] = NoteStamp(seconds: Int64(info.st_mtimespec.tv_sec),
                                     nanoseconds: Int64(info.st_mtimespec.tv_nsec), size: Int64(info.st_size))
        }
        return stamps
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
