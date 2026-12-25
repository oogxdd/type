import Foundation

// What the app knows of the library: folders and note summaries as core
// returns them (JSON field names kept), the open note's draft, and the three
// stores `NotesModel` works with: the notes themselves (`NotesRepository`,
// implemented in TypeCoreAdapter), the last list shown
// (`LibrarySnapshotStore`) and the unsaved draft (`DraftRecovery`).

public struct NoteEntry: Codable, Sendable, Identifiable, Equatable {
    public let name: String
    public let path: String
    public var id: String { path }
}

public struct Folder: Codable, Sendable, Identifiable, Equatable {
    public let name: String
    public let path: String
    public let children: [Folder]
    public let notes: [NoteEntry]
    public var id: String { path }

    public func find(_ path: String) -> Folder? {
        if self.path == path { return self }
        return children.lazy.compactMap { $0.find(path) }.first
    }

    /// Every note in this folder and below it.
    public var allNotePaths: [String] { notes.map(\.path) + children.flatMap(\.allNotePaths) }
}

public struct NoteSummary: Codable, Sendable {
    public let path: String
    public let title: String
    public let second_line: String
    /// Core's `NoteMeta`; absent in older payloads.
    public let meta: NoteMeta?
}

/// The frontmatter fields the lists read. Core parses them; Swift never does.
public struct NoteMeta: Codable, Sendable {
    public let created_ms: Int64?
    public let archived_ms: Int64?
    public let reviewed_ms: Int64?
    public let recording_audio_path: String?
    /// A recording's transcription: `pending`, `queued`, `processing`,
    /// `completed` or `failed`, and the last error.
    public let transcription_status: String?
    public let transcription_error: String?
    /// User flags such as `reflection: true`.
    public let properties: [String: String]?

    /// The desktop's `REFLECTION_FLAG` with core's `FLAG_VALUE`.
    public var reflection: Bool { properties?["reflection"] == "true" }
}

/// Only the operations this shell owns. JSON and UniFFI stay in the adapter.
public protocol NotesRepository: Sendable {
    func tree() async throws -> Folder
    func summaries(paths: [String]) async throws -> [NoteSummary]
    func read(path: String) async throws -> String?
    func create(folder: String, body: String) async throws -> String
    func write(path: String, body: String, baseline: String) async throws
    func delete(path: String, baseline: String) async throws
    /// Each note file's stamp, to tell which summaries the list can keep.
    /// A note left out is read again.
    func stamps(paths: [String]) async throws -> [String: NoteStamp]
}

public extension NotesRepository {
    /// No stamps: every summary is read again.
    func stamps(paths: [String]) async throws -> [String: NoteStamp] { [:] }
}

/// A note file's modification time and size. A summary read after its
/// stamp was taken still holds while the stamp is the same.
public struct NoteStamp: Codable, Sendable, Equatable {
    public let seconds: Int64
    public let nanoseconds: Int64
    public let size: Int64

    public init(seconds: Int64, nanoseconds: Int64, size: Int64) {
        self.seconds = seconds
        self.nanoseconds = nanoseconds
        self.size = size
    }
}

/// The list as this device last read it: shown at launch, until the library
/// is read, and the summaries whose stamps still hold are not read again.
public struct LibrarySnapshot: Codable, Sendable {
    public static let format = 1
    public var format = Self.format
    public var tree: Folder
    public var summaries: [NoteSummary]
    /// Taken before the summaries were read.
    public var stamps: [String: NoteStamp]

    public init(tree: Folder, summaries: [NoteSummary], stamps: [String: NoteStamp]) {
        self.tree = tree
        self.summaries = summaries
        self.stamps = stamps
    }
}

/// Device-local, never a source of truth for notes. An implementation may
/// decline to keep titles (an encrypted library) and then loads nothing.
public protocol LibrarySnapshotStore: Sendable {
    func load() async -> LibrarySnapshot?
    func store(_ snapshot: LibrarySnapshot) async
}

/// The open note: its text and the text on disk it started from (`baseline`),
/// which core checks before each write. `path` is nil until it is created.
public struct Draft: Codable, Sendable, Equatable {
    public var path: String?
    public var folder: String
    public var body: String
    public var baseline: String

    public init(path: String? = nil, folder: String, body: String = "", baseline: String = "") {
        self.path = path
        self.folder = folder
        self.body = body
        self.baseline = baseline
    }

    public var isDirty: Bool { body != baseline }
}

/// Device-local recovery, never a second source of truth for saved notes.
/// `NotesModel` sends one `store` at a time, in order, and coalesces typing,
/// so an implementation may do its file work off the main thread.
@MainActor public protocol DraftRecovery {
    func load() throws -> Draft?
    func store(_ draft: Draft?) async throws
}
