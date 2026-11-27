import AVFoundation
import MobileWorkspace
import SwiftUI
import TypeCoreBindings
import TypeDomain

struct LibraryHome: View {
    @Bindable var model: NotesModel
    let root: URL
    @Binding var invitation: URL?
    @Environment(\.scenePhase) private var phase
    @State private var menu = false
    @State private var pageID = UUID()
    @State private var busy = false
    @State private var loaded = false
    @State private var microphone = CaptureMicrophone()
    @State private var hasAudio = false
    /// A saved note opened from the list or by browsing.
    @State private var browsed = false
    @State private var importing: Task<Void, Error>?
    @State private var message: String?
    @State private var discard = false
    private var sync: LibrarySync { LibrarySync(connection: DesktopConnection(root: root)) }
    private var recordingURL: URL { root.appendingPathComponent("pending-recording.m4a") }

    var body: some View {
        PaperWorkspace(text: Binding(get: { model.draft?.body ?? "" }, set: { model.edit($0) }),
                       menuOpen: $menu, invitation: $invitation, pageID: pageID, editable: loaded && !busy && !model.isBusy,
                       microphone: microphone, attached: hasAudio, connection: sync.connection,
                       newPage: {
                           guard !busy else { return false }
                           busy = true
                           defer { busy = false }
                           do { try await leavePage(refreshLibrary: false); startPage(); return true }
                           catch { message = error.localizedDescription; return false }
                       },
                       mic: microphoneTapped,
                       sync: { try await syncAction { try await sync.sync() } },
                       pair: { link in try await syncAction { try await sync.pair(link) } },
                       previousPage: { await browse(forward: false) },
                       hasPrevious: loaded && neighbor(forward: false) != nil,
                       nextPage: { await browse(forward: true) },
                       hasNext: loaded && neighbor(forward: true) != nil,
                       audio: hasAudio ? recordingURL : nil,
                       viewing: browsed, date: noteDate,
                       notes: streamNotes, openNote: openListed,
                       folders: folderLibrary, libraryRevision: model.revision) {
            if let error = model.error {
                Text(error).font(.footnote).foregroundStyle(.red)
                if let draft = model.draft {
                    HStack {
                        Button("Retry save") { perform { _ = await model.flush() } }
                        ShareLink("Export", item: draft.body)
                        Button("Discard", role: .destructive) { discard = true }
                    }.padding(.vertical, 8)
                }
            }
        }
        .task {
            await model.start()
            if model.draft == nil { startPage() }
            hasAudio = FileManager.default.fileExists(atPath: recordingURL.path)
            loaded = true
        }
        // Filing a page skips the refresh to stay quick; the menu relists
        // when the refresh lands.
        .onChange(of: menu) { _, open in if open && loaded { Task { await model.refresh() } } }
        .onChange(of: phase) { _, next in if next == .background { microphone.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if CaptureMicrophone.interruptionBegan(notification) { microphone.stop() }
        }
        .onChange(of: model.error) { _, error in if error != nil { menu = true } }
        .alert("Type", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: { Text(message ?? "") }
        .confirmationDialog("Discard unsaved changes?", isPresented: $discard) {
            Button("Discard", role: .destructive) { perform { await model.discardDraft(); if model.draft == nil { startPage() } } }
        }
    }

    private func startPage(folder: String = "_system/stream") {
        model.newNote(folder: folder)
        pageID = UUID()
        browsed = false
    }

    /// The open note's creation time: core's `created_ms`, else its name.
    private var noteDate: Date? {
        guard let path = model.draft?.path else { return nil }
        return model.summaries[path]?.meta?.created_ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            ?? Self.date(of: path)
    }

    /// Core names new notes with the time first: a UTC slug
    /// (`2026-11-27T07-08-45Z-title.md`, the default) or a UUIDv7.
    static func date(of path: String) -> Date? {
        let name = (path as NSString).lastPathComponent
        if let slug = slugTime.date(from: String(name.prefix(20))) { return slug }
        let hex = name.replacingOccurrences(of: "-", with: "").prefix(12)
        guard hex.count == 12, let ms = UInt64(hex, radix: 16) else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    private static let slugTime: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        return format
    }()

    /// Stream for the menu, newest first by creation time, as on the desktop.
    private func streamNotes() -> [NoteListItem] {
        (model.tree?.find("_system/stream")?.notes ?? []).map(item)
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// The menu's Folders: the user's folders in core's order (`_system`
    /// stays out of navigation) and the Archive pinned below them.
    private func folderLibrary() -> FolderLibrary {
        guard let tree = model.tree else {
            return FolderLibrary(root: LibraryFolder(path: "", name: "Notes"), archive: nil)
        }
        func folder(_ node: Folder, name: String? = nil) -> LibraryFolder {
            LibraryFolder(path: node.path, name: name ?? node.name,
                          folders: node.children.map { folder($0) }, notes: node.notes.map(item))
        }
        let root = LibraryFolder(path: tree.path, name: "Notes",
                                 folders: tree.children.filter { !Self.isSystem($0.path) }.map { folder($0) },
                                 notes: tree.notes.map(item))
        return FolderLibrary(root: root, archive: tree.find("_system/archive").map { folder($0, name: "Archive") })
    }

    private static func isSystem(_ path: String) -> Bool { path == "_system" || path.hasPrefix("_system/") }

    /// A note as the menu lists it, with core's markers for the filter.
    private func item(_ note: NoteEntry) -> NoteListItem {
        let summary = model.summaries[note.path]
        let meta = summary?.meta
        return NoteListItem(id: note.path, title: summary?.title.isEmpty == false ? summary!.title : "Untitled",
                            detail: summary?.second_line.isEmpty == false ? summary?.second_line : nil,
                            date: meta?.created_ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
                                ?? Self.date(of: note.path),
                            audio: meta?.recording_audio_path != nil,
                            current: note.path == model.draft?.path,
                            archived: meta?.archived_ms != nil, reviewed: meta?.reviewed_ms != nil,
                            reflection: meta?.reflection == true)
    }

    /// Any listed note, by path.
    private func entry(_ path: String) -> NoteEntry? {
        model.tree?.find((path as NSString).deletingLastPathComponent)?.notes.first { $0.path == path }
    }

    /// The previous note is listed after this one in its folder (Stream is
    /// newest first), the next one before it. A page that is not listed yet
    /// (new) goes back to the top of the list and has no next note.
    private func neighbor(forward: Bool) -> NoteEntry? {
        guard let draft = model.draft, let notes = model.tree?.find(draft.folder)?.notes else { return nil }
        guard let path = draft.path, let index = notes.firstIndex(where: { $0.path == path }) else {
            return forward ? nil : notes.first { $0.path != draft.path }
        }
        let target = forward ? index - 1 : index + 1
        return notes.indices.contains(target) ? notes[target] : nil
    }

    /// Pull down, or a short pull up while browsing: save and leave this
    /// page, then open its neighbor.
    private func browse(forward: Bool) async -> Bool {
        // Chosen before leaving: an emptied note is deleted on the way out.
        await open { neighbor(forward: forward) }
    }

    /// From the menu's Stream, Folders or a folder page.
    private func openListed(_ path: String) async -> Bool {
        await open { entry(path) }
    }

    /// Save and leave this page, then open `target` (chosen after the save).
    private func open(_ target: () -> NoteEntry?) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            try await finishAudio().value
            guard await model.flush() else { throw CaptureFailure.message(model.error ?? "Could not save the current note.") }
            guard let target = target() else { return false }
            try await leavePage()
            await model.open(target)
            guard model.draft != nil else { startPage(); return false }
            pageID = UUID()
            browsed = true
            return true
        } catch { message = error.localizedDescription; return false }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, loaded else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await action() } catch { message = error.localizedDescription }
        }
    }

    private func leavePage(refreshLibrary: Bool = true) async throws {
        try await finishAudio().value
        guard await model.close(refreshLibrary: refreshLibrary) else { throw CaptureFailure.message(model.error ?? "Could not save the current note.") }
    }

    private func syncAction(_ action: () async throws -> Void) async throws {
        try await finishAudio().value
        guard await model.flush() else { throw CaptureFailure.message(model.error ?? "Could not save the current note.") }
        do { try await action() }
        catch { await model.refreshAfterSync(); throw error }
        await model.refreshAfterSync()
    }

    private func microphoneTapped() {
        if microphone.recording {
            // The page is about to be filed: no player while the take closes.
            hasAudio = false
            let completion = finishAudio()
            Task {
                do { try await completion.value } catch {
                    hasAudio = FileManager.default.fileExists(atPath: recordingURL.path)
                    message = error.localizedDescription
                    return
                }
                fileStoppedPage()
            }
        } else {
            perform {
                try await finishAudio().value
                guard phase == .active else { return }
                try await microphone.start { recordingURL }
                hasAudio = FileManager.default.fileExists(atPath: recordingURL.path)
            }
        }
    }

    /// Stop files the page, as in TypeCapture: the take is in its recording
    /// note, the text is saved (an empty page is dropped), and a blank page
    /// replaces it at once, without the page transition.
    private func fileStoppedPage() {
        perform {
            let folder = model.draft?.folder ?? "_system/stream"
            try await leavePage(refreshLibrary: false)
            startPage(folder: folder)
            await model.refresh()
        }
    }

    /// Repeated Record, navigation and sync all await the same pending import.
    private func finishAudio() -> Task<Void, Error> {
        if let importing { return importing }
        let closed = microphone.stop()
        let url = recordingURL
        let folder = model.draft?.folder ?? "_system/stream"
        let task = Task {
            defer { importing = nil }
            await closed?.value
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let options = ["mime_type": "audio/mp4", "folder_path": folder]
            let json = try JSONEncoder().encode(options)
            _ = try await saveAudioRecordingFromFile(sourcePath: url.path, argsJson: String(decoding: json, as: UTF8.self))
            try FileManager.default.removeItem(at: url)
            hasAudio = false
        }
        importing = task
        return task
    }
}
