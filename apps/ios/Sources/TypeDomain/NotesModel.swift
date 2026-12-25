import Foundation
import Observation

/// The library list and the one open note, from the first keystroke to disk.
///
/// The note: `edit` changes the draft in memory, writes the recovery file
/// within 300 ms and saves 400 ms after the last keystroke. `flush` is the
/// single writer; `close` leaves the note, and only there an emptied note is
/// deleted. Core refuses a write when the file is no longer the `baseline`;
/// the other version is then offered as `incoming` and saves stop until the
/// user chooses. While a sync cycle runs (`syncing`), saves wait.
///
/// The list: `restoreList` shows the last one read, `refresh` reads the
/// library, `updateTouched` and `apply` re-read only what changed.
///
/// Main actor only: file work happens behind the repository and recovery
/// protocols, so state can change at every `await`, and each method checks
/// it again after one.
@MainActor @Observable public final class NotesModel {
    public private(set) var tree: Folder?
    public private(set) var summaries: [String: NoteSummary] = [:]
    public private(set) var draft: Draft? {
        didSet {
            if openPath != draft?.path { openPath = draft?.path }
            if openFolder != draft?.folder { openFolder = draft?.folder }
        }
    }
    /// The open note's path and folder: they change when the note does, not
    /// on every keystroke, so views that only need them stay put while typing.
    public private(set) var openPath: String?
    public private(set) var openFolder: String?
    public private(set) var isBusy = false
    public private(set) var isSaving = false
    public private(set) var error: String?
    public private(set) var started = false
    /// Bumped after each change to the tree or summaries.
    public private(set) var revision = 0
    /// The open note as another device left it, when that differs from the
    /// draft: the user keeps theirs, takes this, or exports.
    public private(set) var incoming: String?
    /// Called after each write, creation or deletion on disk.
    public var onSave: (@MainActor () -> Void)?

    private let repository: any NotesRepository
    private let recovery: any DraftRecovery
    private var debounce: Task<Void, Never>?
    private var saving: Task<Bool, Never>?
    /// Notes written or deleted since the list last read them.
    private var touched: Set<String> = []
    /// Saves wait while a sync cycle owns the working folder.
    private var holds = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Full library reads in flight.
    private var reads = 0
    /// The last full read started: an earlier one landing after it is dropped.
    private var readGeneration = 0
    /// The library has been read in this run. A stored list may show before.
    private var loaded = false
    /// The stamp each summary was read under. A summary re-read without one
    /// loses it, so the next full read reads it again.
    private var stamps: [String: NoteStamp] = [:]
    private let snapshots: (any LibrarySnapshotStore)?
    private let snapshotDelay: Duration
    private var snapshotWrite: Task<Void, Never>?
    /// The recovery file follows the draft: typing writes it at most every
    /// `recoveryInterval`, one write at a time and in order, so a late write
    /// never replaces a newer state. `preserveDraft` waits for it.
    private var recoveryTarget: Draft?
    private var recoveryPending = false
    private var recoveryFailed = false
    private var recoveryDelay: Task<Void, Never>?
    private var recoveryWriter: Task<Bool, Never>?
    static let recoveryInterval: Duration = .milliseconds(300)

    public init(repository: any NotesRepository, recovery: any DraftRecovery,
                snapshots: (any LibrarySnapshotStore)? = nil, snapshotDelay: Duration = .seconds(1)) {
        self.repository = repository
        self.recovery = recovery
        self.snapshots = snapshots
        self.snapshotDelay = snapshotDelay
    }

    public func start() async {
        guard !started else { return }
        restore()
        await refresh()
    }

    /// The draft left from the last run, without reading the library: the
    /// page is usable at once and `refresh` fills the list after.
    public func restore() {
        guard !started else { return }
        started = true
        do { draft = try recovery.load() }
        catch { self.error = "Could not restore draft: \(error.localizedDescription)" }
    }

    /// The list as this device last read it, until `refresh` reads the
    /// library: a big one takes seconds, this takes a moment.
    public func restoreList() async {
        guard tree == nil, let snapshot = await snapshots?.load(), tree == nil else { return }
        tree = snapshot.tree
        summaries = Dictionary(snapshot.summaries.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        stamps = snapshot.stamps
        revision += 1
    }

    /// Read the library. Only notes whose file changed since their summary
    /// was read (or that have no summary) are read again.
    public func refresh() async {
        reads += 1
        defer { reads -= 1 }
        readGeneration += 1
        let generation = readGeneration
        touched = []
        do {
            let next = try await repository.tree()
            guard generation == readGeneration else { return }
            tree = next
            let all = next.allNotePaths
            // Taken before the summaries are read: a note written meanwhile
            // has a newer stamp next time and is read again then.
            let current = try await repository.stamps(paths: all)
            var nextSummaries: [String: NoteSummary] = [:]
            var unread: [String] = []
            for path in all {
                if let stamp = current[path], stamps[path] == stamp, let kept = summaries[path] {
                    nextSummaries[path] = kept
                } else {
                    unread.append(path)
                }
            }
            for summary in try await readSummaries(unread) { nextSummaries[summary.path] = summary }
            guard generation == readGeneration else { return }
            tree = next
            summaries = nextSummaries
            stamps = current
            loaded = true
            revision += 1
            keepSnapshot()
        } catch { if generation == readGeneration { self.error = error.localizedDescription } }
    }

    /// Core caps summaries at 200 per request. Keep full bodies out of list state.
    private func readSummaries(_ paths: [String]) async throws -> [NoteSummary] {
        var read: [NoteSummary] = []
        for offset in stride(from: 0, to: paths.count, by: 200) {
            read += try await repository.summaries(paths: Array(paths[offset..<min(offset + 200, paths.count)]))
        }
        return read
    }

    /// Store the list a moment after it changes, once for a burst of changes.
    private func keepSnapshot() {
        guard let snapshots else { return }
        snapshotWrite?.cancel()
        snapshotWrite = Task { [weak self, snapshotDelay] in
            try? await Task.sleep(for: snapshotDelay)
            guard !Task.isCancelled, let self, self.loaded, let tree = self.tree else { return }
            // Encoded and written off the main thread by the store.
            await snapshots.store(LibrarySnapshot(tree: tree, summaries: Array(self.summaries.values),
                                                  stamps: self.stamps))
        }
    }

    /// A note written outside the editor (a recording's note) for the list.
    public func noteChanged(_ path: String) {
        touched.insert(path)
    }

    /// Notes core rewrote on its own (a recording's status or transcript):
    /// the list reads them again, and the open note follows as after a sync
    /// (a clean draft takes the new text, an edited one is offered the choice).
    public func reloaded(_ paths: [String]) async {
        guard !paths.isEmpty else { return }
        touched.formUnion(paths)
        await updateTouched()
        await reconcile(SyncChanges(changed_paths: paths))
    }

    /// Bring the list up to date with this phone's own saves: the tree and
    /// only the summaries of the notes written or deleted since.
    public func updateTouched() async {
        guard !touched.isEmpty else { return }
        // The first read is still going (a stored list may show meanwhile):
        // saves since then stay touched, for the next update. A second full
        // read could land first and lose them.
        guard loaded else { if reads == 0 { await refresh() }; return }
        let paths = touched
        touched = []
        do {
            let next = try await repository.tree()
            let present = paths.filter { path in
                next.find((path as NSString).deletingLastPathComponent)?.notes.contains { $0.path == path } == true
            }
            let fresh = try await readSummaries(present.sorted())
            tree = next
            for path in paths {
                stamps[path] = nil
                if !present.contains(path) { summaries[path] = nil }
            }
            for summary in fresh { summaries[summary.path] = summary }
            revision += 1
            keepSnapshot()
        } catch {
            touched.formUnion(paths)
            self.error = error.localizedDescription
        }
    }

    public func open(_ note: NoteEntry) async {
        guard draft == nil, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            guard let body = try await repository.read(path: note.path) else {
                error = "This note no longer exists."
                await refresh()
                return
            }
            draft = Draft(path: note.path, folder: (note.path as NSString).deletingLastPathComponent,
                          body: body, baseline: body)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    /// Run a sync cycle around the open note: save it first, hold later
    /// saves while the cycle owns the folder (typing goes on in the draft),
    /// then apply what changed and check the open note against it.
    public func syncing(_ cycle: () async throws -> SyncChanges) async throws {
        debounce?.cancel()
        _ = await flush()
        // Saves wait during the cycle: what is typed meanwhile lives in the
        // recovery file, which starts from what is on disk now.
        await preserveDraft()
        holds += 1
        defer {
            holds -= 1
            if holds == 0 {
                waiters.forEach { $0.resume() }
                waiters = []
                if draft?.isDirty == true { Task { await self.flush() } }
            }
        }
        let changes = try await cycle()
        await apply(changes)
        await reconcile(changes)
    }

    /// The library after a sync: patch the tree and re-read only the changed
    /// notes' summaries; a reset (or no tree yet) reads everything again.
    /// Not started yet (launched in the background to sync): `start` reads
    /// everything when the window opens.
    public func apply(_ changes: SyncChanges) async {
        guard started else { return }
        // A stored list is not the one these changes follow: read it all.
        guard loaded, !changes.reset_required else { await refresh(); return }
        guard !changes.isEmpty else { return }
        let existing = Set(changes.entries.map(\.path))
        let paths = changes.notePaths.filter(existing.contains)
        let fresh: [NoteSummary]
        do { fresh = try await readSummaries(paths) } catch { await refresh(); return }
        guard let current = tree else { await refresh(); return }
        tree = current.applying(changes)
        for path in changes.notePaths + changes.removed_paths { stamps[path] = nil }
        for path in changes.removed_paths where !existing.contains(path) { summaries[path] = nil }
        for summary in fresh { summaries[summary.path] = summary }
        revision += 1
        keepSnapshot()
    }

    /// The open note after a sync touched it. A clean draft takes the new
    /// text; a draft equal to it just moves its baseline; a different one
    /// keeps the user's text and offers the choice (`incoming`).
    func reconcile(_ changes: SyncChanges) async {
        guard let path = draft?.path,
              changes.reset_required || changes.changed_paths.contains(path) || changes.removed_paths.contains(path)
        else { return }
        let disk: String?
        do { disk = try await repository.read(path: path) }
        catch { self.error = error.localizedDescription; return }
        guard var current = draft, current.path == path else { return }
        if disk == current.baseline { return }
        if let disk, disk == current.body {
            current.baseline = disk
        } else if !current.isDirty {
            current = disk.map { Draft(path: path, folder: current.folder, body: $0, baseline: $0) }
                ?? Draft(folder: "_system/stream")
        } else if disk == nil {
            // Deleted elsewhere while being edited: keep the text as a new note.
            current.path = nil
            current.baseline = ""
        } else {
            incoming = disk
            error = "This note changed on another device."
        }
        draft = current
        persistRecovery()
    }

    /// Keep the draft over the other device's version.
    public func keepMine() async {
        guard let incoming, draft != nil else { return }
        draft?.baseline = incoming
        self.incoming = nil
        error = nil
        persistRecovery()
        await flush()
    }

    /// Take the other device's version; the draft is dropped.
    public func takeTheirs() {
        guard let incoming, let current = draft else { return }
        draft = Draft(path: current.path, folder: current.folder, body: incoming, baseline: incoming)
        self.incoming = nil
        error = nil
        persistRecovery()
    }

    public func newNote(folder: String) {
        guard draft == nil, !isBusy else { return }
        draft = Draft(folder: folder)
        error = nil
    }

    public func edit(_ body: String) {
        guard draft != nil, !isBusy else { return }
        draft?.body = body
        persistRecovery(throttled: true)
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) }
            catch { return }
            _ = await self?.flush()
        }
    }

    /// A single writer drains edits that arrive while the previous save awaits Rust.
    /// Failed writes keep both the draft and the original comparison baseline.
    @discardableResult public func flush() async -> Bool {
        if let saving { return await saving.value }
        let task = Task { [self] in
            // Only a write waits for a running sync. With nothing to save,
            // leaving a note or opening another one goes on at once.
            while holds > 0, draft?.isDirty == true { await withCheckedContinuation { waiters.append($0) } }
            // The user decides between the two versions first; the draft
            // stays in the recovery file until then.
            if incoming != nil { await preserveDraft(); return false }
            isSaving = true
            defer { isSaving = false }
            while let snapshot = draft, snapshot.isDirty {
                // Empty content is removed only by explicit navigation away.
                if snapshot.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
                do {
                    let path: String
                    if let existing = snapshot.path {
                        try await repository.write(path: existing, body: snapshot.body, baseline: snapshot.baseline)
                        path = existing
                    } else {
                        path = try await repository.create(folder: snapshot.folder, body: snapshot.body)
                    }
                    draft?.path = path
                    draft?.baseline = snapshot.body
                    error = nil
                    touched.insert(path)
                    persistRecovery()
                    onSave?()
                } catch {
                    self.error = error.localizedDescription
                    // Changed on disk since it was opened: offer the choice.
                    if let path = snapshot.path, let disk = try? await repository.read(path: path),
                       disk != snapshot.baseline, draft?.path == path {
                        incoming = disk
                        self.error = "This note changed on another device."
                    }
                    // Unsaved: the recovery file holds the draft from now on.
                    await preserveDraft()
                    return false
                }
            }
            return true
        }
        saving = task
        let success = await task.value
        saving = nil
        return success
    }

    /// UI dismissal is conditional: a conflict must not strand an invisible draft.
    @discardableResult public func close(refreshLibrary: Bool = true) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        debounce?.cancel()
        guard await flush() else { return false }
        do {
            if let draft, draft.isDirty,
               draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let path = draft.path {
                try await repository.delete(path: path, baseline: draft.baseline)
                touched.insert(path)
                onSave?()
            }
        } catch {
            self.error = error.localizedDescription
            return false
        }
        guard await removeRecovery() else { return false }
        draft = nil
        recoveryFollowsDroppedDraft()
        error = nil
        incoming = nil
        if refreshLibrary { await updateTouched() }
        return true
    }

    /// Wait until the recovery file holds the current draft (or none): before
    /// going to the background, and before a sync cycle holds saves.
    /// False when the last write failed.
    @discardableResult public func preserveDraft() async -> Bool {
        recoveryDelay?.cancel()
        recoveryDelay = nil
        startRecoveryWriter()
        // A running writer drains every state recorded before it stops.
        guard let recoveryWriter else { return !recoveryFailed }
        return await recoveryWriter.value
    }

    /// Record the draft for the recovery file. Typing is `throttled`; other
    /// changes (a save, a sync's decision) are written at once, off the main
    /// thread either way.
    private func persistRecovery(throttled: Bool = false) {
        recoveryTarget = draft?.isDirty == true ? draft : nil
        recoveryPending = true
        if throttled {
            // The first unwritten keystroke starts the clock; later ones do
            // not push it back, so steady typing is still preserved.
            guard recoveryDelay == nil, recoveryWriter == nil else { return }
            recoveryDelay = Task { [weak self] in
                try? await Task.sleep(for: Self.recoveryInterval)
                guard !Task.isCancelled, let self else { return }
                self.recoveryDelay = nil
                self.startRecoveryWriter()
            }
        } else {
            recoveryDelay?.cancel()
            recoveryDelay = nil
            startRecoveryWriter()
        }
    }

    /// One writer: states recorded while a write runs are written after it,
    /// only the latest of them.
    private func startRecoveryWriter() {
        guard recoveryWriter == nil, recoveryPending else { return }
        recoveryWriter = Task { [self] in
            var stored = true
            while recoveryPending {
                recoveryPending = false
                do {
                    try await recovery.store(recoveryTarget)
                    stored = true
                } catch {
                    stored = false
                    self.error = "Could not preserve draft: \(error.localizedDescription)"
                }
            }
            recoveryFailed = !stored
            recoveryWriter = nil
            return stored
        }
    }

    /// Remove the recovery file before the draft is dropped. Leaves the
    /// draft in place (the writer reports the error) when that fails.
    private func removeRecovery() async -> Bool {
        recoveryTarget = nil
        recoveryPending = true
        return await preserveDraft()
    }

    /// After the draft is dropped: a sync's decision made during the wait may
    /// have recorded it again; this removal is written after that.
    private func recoveryFollowsDroppedDraft() {
        if recoveryPending || recoveryWriter != nil { persistRecovery() }
    }

    /// Explicit user decision after exporting or inspecting a conflicting draft.
    /// This never changes the note on disk.
    public func discardDraft() async {
        guard !isBusy, saving == nil else { return }
        debounce?.cancel()
        guard await removeRecovery() else { return }
        draft = nil
        recoveryFollowsDroppedDraft()
        error = nil
        incoming = nil
        await refresh()
    }
}
